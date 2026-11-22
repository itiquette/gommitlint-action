#!/usr/bin/env bash
# SPDX-FileCopyrightText: The Gommitlint Action Authors
#
# SPDX-License-Identifier: CC0-1.0

# Install the pinned gommitlint release into $RUNNER_TEMP/gommitlint.
#
# Forge CI signs the release checksum manifest with an OpenPGP key.
# Authenticate the manifest with an independently provisioned public keyring
# before trusting its digest for the selected archive.
#
# Environment:
#   GOMMITLINT_VERSION            release tag (vX.Y.Z), required
#   RUNNER_TEMP                   writable job directory, required
#   GOMMITLINT_RELEASE_KEYRING    absolute path to a trusted binary OpenPGP
#                                 public keyring, required for verification
#   SKIP_VERIFICATION             "true" disables signature and digest checks
#                                 (diagnostics only; prints a warning)
#
# One gommitlint binary validates both SHA-1 and SHA-256 repositories, so the
# installer selects the archive by platform only.

set -euo pipefail

: "${GOMMITLINT_VERSION:?GOMMITLINT_VERSION must be set}"
: "${RUNNER_TEMP:?RUNNER_TEMP must be set by the action runner}"
readonly SKIP_VERIFICATION=${SKIP_VERIFICATION:-false}
readonly RELEASE_KEYRING=${GOMMITLINT_RELEASE_KEYRING:-}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

require_bounded_curl() {
  local version_output first_line major minor
  version_output=$(curl --version) || fail 'could not determine curl version; curl 8.4 or newer is required'
  first_line=${version_output%%$'\n'*}
  if [[ ! "$first_line" =~ ^curl[[:space:]]+([0-9]+)\.([0-9]+)(\.[0-9]+)?([[:space:]]|$) ]]; then
    fail 'could not determine curl version; curl 8.4 or newer is required'
  fi
  major=${BASH_REMATCH[1]}
  minor=${BASH_REMATCH[2]}
  if ((10#$major < 8 || (10#$major == 8 && 10#$minor < 4))); then
    fail "curl 8.4 or newer is required for bounded downloads (found $major.$minor)"
  fi
}

if [[ ! -d "$RUNNER_TEMP" || -L "$RUNNER_TEMP" || ! -w "$RUNNER_TEMP" ]]; then
  fail 'RUNNER_TEMP must be a writable, non-symlink directory'
fi
output_path="${RUNNER_TEMP%/}/gommitlint"
if [[ -e "$output_path" || -L "$output_path" ]]; then
  fail "refusing to replace existing $output_path"
fi
for tool in curl tar; do
  command -v "$tool" >/dev/null 2>&1 || fail "required command is unavailable: $tool"
done
require_bounded_curl

install_dir=''
output_created=false
installed=false
cleanup() {
  local status=$?
  exec 9>&- 2>/dev/null || true
  if [[ "$output_created" == true && "$installed" != true && -f "$output_path" && ! -L "$output_path" ]]; then
    rm -f -- "$output_path"
  fi
  if [[ -n "$install_dir" && -d "$install_dir" && ! -L "$install_dir" ]]; then
    rm -rf -- "$install_dir"
  fi
  return "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

umask 077
install_dir=$(mktemp -d "${RUNNER_TEMP%/}/gommitlint-action.XXXXXXXX")

# --- Select the release asset --------------------------------------------------

OS=$(uname -s | tr '[:upper:]' '[:lower:]')
ARCH=$(uname -m)
case "$ARCH" in
aarch64 | arm64) ARCH=arm64 ;;
amd64 | x86_64) ARCH=x86_64 ;;
esac
case "$OS:$ARCH" in
linux:x86_64 | linux:arm64 | linux:riscv64 | darwin:arm64 | freebsd:x86_64 | freebsd:arm64 | netbsd:x86_64 | netbsd:arm64 | openbsd:x86_64 | openbsd:arm64) ;;
*) fail "unsupported gommitlint release platform: $OS/$ARCH" ;;
esac

VERSION_NUM=${GOMMITLINT_VERSION#v}
CHECKSUMS_NAME=checksums.sha256
SIGNATURE_NAME="${CHECKSUMS_NAME}.asc"
BASE_URL="https://codefloe.com/itiquette/gommitlint/releases/download/${GOMMITLINT_VERSION}"

BINARY_INSIDE=gommitlint
EXTRACT_DIR="gommitlint-${VERSION_NUM}-${OS}-${ARCH}"
ARCHIVE_NAME="${EXTRACT_DIR}.tar.gz"

if [[ "$SKIP_VERIFICATION" != true ]]; then
  [[ "$RELEASE_KEYRING" == /* && -f "$RELEASE_KEYRING" && ! -L "$RELEASE_KEYRING" && -r "$RELEASE_KEYRING" && -s "$RELEASE_KEYRING" ]] ||
    fail 'GOMMITLINT_RELEASE_KEYRING must point to a readable, non-empty, non-symlink OpenPGP public keyring (absolute path)'
  for tool in gpgv openssl; do
    command -v "$tool" >/dev/null 2>&1 || fail "required command is unavailable: $tool"
  done
fi

# --- Download ------------------------------------------------------------------

readonly MAX_ARCHIVE_BYTES=$((128 * 1024 * 1024))
readonly MAX_TEXT_BYTES=$((2 * 1024 * 1024))

download_file() {
  local url=$1 output=$2 max_bytes=$3
  if ! curl --silent --show-error --fail --location \
    --connect-timeout 10 --max-time 120 --retry 3 --retry-delay 1 --retry-connrefused \
    --proto '=https' --tlsv1.2 --max-filesize "$max_bytes" "$url" -o "$output"; then
    fail "download failed or exceeded $max_bytes bytes: $url"
  fi
  [[ -f "$output" && ! -L "$output" && -s "$output" ]] || fail "download did not produce a regular, non-empty file: $url"
  # Curl 8.4+ enforces --max-filesize during transfer even without a declared
  # length. Retain a post-download count as a second check on the saved file.
  local actual_bytes
  actual_bytes=$(wc -c <"$output")
  ((actual_bytes <= max_bytes)) || fail "download failed or exceeded $max_bytes bytes: $url"
}

archive_path="$install_dir/$ARCHIVE_NAME"
checksums_path="$install_dir/$CHECKSUMS_NAME"
signature_path="$install_dir/$SIGNATURE_NAME"

# --- Verify --------------------------------------------------------------------

if [[ "$SKIP_VERIFICATION" != true ]]; then
  printf 'Authenticating the release checksum manifest...\n'
  download_file "$BASE_URL/$CHECKSUMS_NAME" "$checksums_path" "$MAX_TEXT_BYTES"
  download_file "$BASE_URL/$SIGNATURE_NAME" "$signature_path" "$MAX_TEXT_BYTES"
  # An explicit keyring in a private home excludes ambient GnuPG trust.
  if ! gpgv --homedir "$install_dir" --keyring "$RELEASE_KEYRING" "$signature_path" "$checksums_path"; then
    fail 'checksum manifest signature does not verify against GOMMITLINT_RELEASE_KEYRING; refusing the release'
  fi

  expected=$(awk -v name="$ARCHIVE_NAME" '{ file = $2; sub(/^\*/, "", file); if (file == name) print tolower($1) }' "$checksums_path")
  [[ -n "$expected" ]] || fail "signed manifest has no entry for $ARCHIVE_NAME"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || fail "signed manifest entry for $ARCHIVE_NAME is not one SHA-256 digest"
fi

printf 'Downloading gommitlint %s for %s/%s...\n' "$GOMMITLINT_VERSION" "$OS" "$ARCH"
download_file "$BASE_URL/$ARCHIVE_NAME" "$archive_path" "$MAX_ARCHIVE_BYTES"
if [[ "$SKIP_VERIFICATION" != true ]]; then
  actual=$(openssl dgst -sha256 -r "$archive_path")
  actual=${actual%% *}
  if [[ "$expected" != "$actual" ]]; then
    printf 'Expected: %s\nActual:   %s\n' "$expected" "$actual" >&2
    fail 'archive checksum does not match the signed manifest'
  fi
  printf 'Release signature and checksum verified\n'
else
  printf '::warning::Checksum verification is disabled; the downloaded gommitlint binary was not checked against the signed release manifest.\n'
fi

# --- Install -------------------------------------------------------------------

# Extract only the one member we want, into a private directory. tar never
# writes any other path, so the archive's shape cannot reach the runner.
# Only short options: OpenBSD tar has no long ones. Archive ownership and mode
# never reach the installed file, which is a fresh copy made below.
extract_root="$install_dir/extract"
mkdir "$extract_root"
tar -xzf "$archive_path" -C "$extract_root" -- "$EXTRACT_DIR/$BINARY_INSIDE" ||
  fail "archive does not contain $EXTRACT_DIR/$BINARY_INSIDE"
source_binary="$extract_root/$EXTRACT_DIR/$BINARY_INSIDE"
[[ -f "$source_binary" && ! -L "$source_binary" ]] || fail 'extracted gommitlint is not a regular file'

# noclobber makes creation atomic against a concurrent install and refuses
# file, directory, and symlink collisions; a collision is never removed.
set -o noclobber
if ! exec 9>"$output_path"; then
  fail "refusing to replace existing $output_path"
fi
set +o noclobber
output_created=true
if ! cat -- "$source_binary" >&9; then
  exec 9>&-
  rm -f -- "$output_path"
  fail 'could not write the installed binary'
fi
exec 9>&-
chmod 0755 "$output_path"
installed=true

printf 'gommitlint %s installed successfully at %s\n' "$GOMMITLINT_VERSION" "$output_path"
