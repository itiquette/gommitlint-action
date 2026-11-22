#!/usr/bin/env bash
# SPDX-FileCopyrightText: The Gommitlint Action Authors
# SPDX-License-Identifier: CC0-1.0
#
# Install the pinned mise release with checksum verification. mise is the only
# supported tool; mise then installs every other CI tool from .mise.toml.
#
# Usage: install-tool.sh mise [dest-dir]   (dest-dir defaults to ~/.local/bin)
#
# The script reads the mise version from versions.env and verifies the
# download against the upstream checksum file.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source versions (shellcheck can't follow dynamic paths)
# shellcheck source=versions.env disable=SC1091
source "${SCRIPT_DIR}/versions.env"

require_command() {
  local cmd="$1"

  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: ${cmd}" >&2
    exit 1
  fi
}

require_command curl
require_command grep
require_command awk
require_command chmod
require_command mktemp
require_command rm
require_command sha256sum
require_command tar
require_command wc

readonly MAX_ARTIFACT_BYTES=$((256 * 1024 * 1024))
readonly MAX_CHECKSUM_BYTES=$((2 * 1024 * 1024))
WORK_DIR=''

cleanup() {
  [[ -z "$WORK_DIR" ]] || rm -rf -- "$WORK_DIR"
}
trap cleanup EXIT

begin_install() {
  local temp_parent=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
  [[ -d "$temp_parent" && ! -L "$temp_parent" && -w "$temp_parent" ]] || {
    echo "ERROR: Temporary parent must be a writable, non-symlink directory" >&2
    exit 1
  }
  WORK_DIR=$(mktemp -d "${temp_parent%/}/gommitlint-tool.XXXXXXXX")
  chmod 0700 "$WORK_DIR"
  cd "$WORK_DIR"
}

download_file() {
  local url="$1"
  local dest="$2"
  local max_bytes="${3:-$MAX_ARTIFACT_BYTES}"
  local actual_bytes file_limit_blocks

  echo "Downloading ${url}..."
  file_limit_blocks=$(((max_bytes + 1023) / 1024))
  if ! (
    ulimit -f "$file_limit_blocks" || exit
    curl --fail --silent --show-error --location \
      --proto '=https' --tlsv1.2 \
      --connect-timeout 10 --max-time 120 --max-filesize "$max_bytes" \
      --retry 3 --retry-delay 2 --retry-connrefused \
      "${url}" -o "${dest}"
  ); then
    echo "ERROR: Download failed or exceeded ${max_bytes} bytes: ${url}" >&2
    exit 1
  fi
  if [[ ! -f "$dest" || -L "$dest" ]]; then
    echo "ERROR: Download did not produce a regular file: ${url}" >&2
    exit 1
  fi
  actual_bytes=$(wc -c <"$dest")
  if ((actual_bytes == 0 || actual_bytes > max_bytes)); then
    echo "ERROR: Download size is outside the permitted range: ${url}" >&2
    exit 1
  fi
}

verify_checksum() {
  local checksum_url="$1"
  local artifact_name="$2"
  local artifact_path="$3"
  local checksum_file
  local expected
  local matches=()
  local malformed=false
  local checksum filename extra line

  checksum_file=$(mktemp "$WORK_DIR/checksums.XXXXXXXX")
  download_file "${checksum_url}" "${checksum_file}" "$MAX_CHECKSUM_BYTES"

  while IFS= read -r line || [[ -n "$line" ]]; do
    checksum=''
    filename=''
    extra=''
    read -r checksum filename extra <<<"$line"
    filename=${filename#\*}
    filename=${filename#./}
    if [[ "$filename" == "$artifact_name" ]]; then
      [[ -z "$extra" ]] || malformed=true
      matches+=("$checksum")
    fi
  done <"$checksum_file"
  if [[ "$malformed" == true ]]; then
    echo "ERROR: Malformed checksum entry for ${artifact_name}" >&2
    rm -f "$checksum_file"
    exit 1
  fi

  if ((${#matches[@]} != 1)); then
    echo "ERROR: Expected exactly one checksum for ${artifact_name}; received ${#matches[@]}" >&2
    rm -f "${checksum_file}"
    exit 1
  fi
  expected=${matches[0],,}
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    echo "ERROR: Malformed SHA-256 checksum for ${artifact_name}" >&2
    rm -f "$checksum_file"
    exit 1
  fi

  local actual_checksum

  actual_checksum=$(sha256sum "${artifact_path}" | awk '{print $1}')
  if [[ "${actual_checksum}" != "${expected}" ]]; then
    echo "ERROR: Checksum mismatch for ${artifact_name}" >&2
    echo "Expected: ${expected}" >&2
    echo "Actual:   ${actual_checksum}" >&2
    rm -f "${checksum_file}"
    exit 1
  fi

  rm -f "${checksum_file}"

}

usage() {
  echo "Usage: $0 mise [dest-dir]"
  echo ""
  echo "Installs the pinned mise release (scripts/ci/versions.env); mise then"
  echo "installs every other CI tool from .mise.toml / mise.lock."
}

misuse() {
  echo "install-tool.sh: $1" >&2
  usage >&2
  exit 2
}

(($# <= 2)) || misuse "unexpected argument: $3"

case "${1:-}" in
mise)
  # mise is the only tool this script installs: every other CI tool comes
  # from .mise.toml / mise.lock through mise itself, so there is one pin list.
  dest="${2:-$HOME/.local/bin}"
  # Install the runner's native build; a foreign one would need CPU emulation.
  case "$(uname -s)/$(uname -m)" in
  Linux/x86_64 | Linux/amd64) mise_platform=linux-x64-musl ;;
  Linux/aarch64 | Linux/arm64) mise_platform=linux-arm64-musl ;;
  *)
    echo "ERROR: This CI installer supports Linux amd64 and arm64 runners, not $(uname -s)/$(uname -m)." >&2
    echo "Install mise from your package manager or https://mise.jdx.dev/ on this host." >&2
    exit 1
    ;;
  esac
  archive_name="mise-v${MISE_VERSION}-${mise_platform}.tar.gz"
  mkdir -p "${dest}"
  # begin_install changes into the private work directory, so a relative
  # destination must be made absolute first or the binary lands nowhere.
  dest=$(CDPATH='' cd -- "${dest}" && pwd -P)
  echo "Installing mise ${MISE_VERSION}..."
  begin_install
  download_file "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/${archive_name}" "${archive_name}"

  verify_checksum "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/SHASUMS256.txt" "${archive_name}" "${archive_name}"
  tar -xzf "${archive_name}"
  if [[ ! -f "mise/bin/mise" ]]; then
    echo "ERROR: mise binary not found in ${archive_name}" >&2
    exit 1
  fi
  mv mise/bin/mise "${dest}/mise"
  chmod +x "${dest}/mise"

  rm -rf "${archive_name}" mise
  echo "mise ${MISE_VERSION} installed successfully"
  ;;
--help | -h)
  usage
  exit 0
  ;;
"")
  misuse "name the tool to install"
  ;;
*)
  misuse "unknown tool: ${1}"
  ;;
esac
