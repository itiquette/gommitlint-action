#!/usr/bin/env bash
# SPDX-FileCopyrightText: The Gommitlint Action Authors
#
# SPDX-License-Identifier: CC0-1.0

# Offline regression tests for scripts/install-gommitlint.sh and
# validation-args.sh against synthetic signed releases, with downloads,
# platform detection and git faked. Run by `just test-installer`.

set -euo pipefail
shopt -s nullglob

repo_root=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
readonly repo_root
readonly installer="$repo_root/scripts/install-gommitlint.sh"
# shellcheck source=scripts/validation-args.sh
source "$repo_root/scripts/validation-args.sh"
readonly system_path=/usr/local/bin:/usr/bin:/bin
system_cat=$(PATH="$system_path" command -v cat)
readonly system_cat
test_root=$(mktemp -d "${TMPDIR:-/tmp}/gommitlint-installer-test.XXXXXXXX")
signing_home="$test_root/gpg"
mkdir -m 700 "$signing_home"
trap 'gpgconf --homedir "$signing_home" --kill gpg-agent; rm -rf -- "$test_root"' EXIT
fixture_gpg() {
  gpg --no-options --homedir "$signing_home" --batch --pinentry-mode loopback --passphrase '' "$@"
}
fixture_gpg --quick-generate-key release@example.invalid ed25519 sign 0
fixture_gpg --quick-generate-key foreign@example.invalid ed25519 sign 0
trusted_keyring="$test_root/trusted release.gpg"
fixture_gpg --export release@example.invalid >"$trusted_keyring"

case_root=''
work=''
runner_temp=''
fake_bin=''
payload=''
archive=''
checksums=''
signature=''
keyring=''
request_log=''
extract_dir=''
binary_inside=''
archive_name=''
run_status=0
run_stdout=''
run_stderr=''

write_fake_tools() {
  cat >"$fake_bin/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -s) printf '%s\n' "${TEST_UNAME_S:-Linux}" ;;
    -m) printf '%s\n' "${TEST_UNAME_M:-x86_64}" ;;
    *) exit 2 ;;
esac
EOF
  cat >"$fake_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == --version ]]; then
    printf 'curl %s (fixture)\n' "${TEST_CURL_VERSION:-8.4.0}"
    exit 0
fi
output=''
url=''
while (($# > 0)); do
    case "$1" in
        -o) output=$2; shift 2 ;;
        http://* | https://*) url=$1; shift ;;
        --connect-timeout | --max-time | --retry | --retry-delay | --max-filesize) shift 2 ;;
        *) shift ;;
    esac
done
[[ -n "$output" && -n "$url" ]]
printf '%s\n' "${url##*/}" >>"$TEST_REQUEST_LOG"
base='https://codefloe.com/itiquette/gommitlint/releases/download/v0.94.3'
if [[ "$url" == "$base/checksums.sha256.asc" ]]; then
    case "${TEST_DOWNLOAD_MODE:-complete}" in
        signature-missing) exit 22 ;;
        signature-oversize) dd if=/dev/zero of="$output" bs=1 count=0 seek=2097153 2>/dev/null; exit 0 ;;
    esac
    cp -- "$TEST_SIGNATURE" "$output"
elif [[ "$url" == "$base/checksums.sha256" ]]; then
    case "${TEST_DOWNLOAD_MODE:-complete}" in
        checksums-partial) printf 'partial' >"$output"; exit 18 ;;
        checksums-oversize) dd if=/dev/zero of="$output" bs=1 count=0 seek=2097153 2>/dev/null; exit 0 ;;
    esac
    cp -- "$TEST_CHECKSUMS" "$output"
elif [[ "$url" == "$base/$TEST_ARCHIVE_NAME" ]]; then
    case "${TEST_DOWNLOAD_MODE:-complete}" in
        archive-partial) printf 'partial' >"$output"; exit 18 ;;
        archive-interrupted) printf 'partial' >"$output"; kill -TERM "$$" ;;
        archive-oversize) dd if=/dev/zero of="$output" bs=1 count=0 seek=134217729 2>/dev/null; exit 0 ;;
    esac
    cp -- "$TEST_ARCHIVE" "$output"
else
    printf 'unexpected release URL: %s\n' "$url" >&2
    exit 2
fi
EOF
  cat >"$fake_bin/cat" <<'EOF'
#!/usr/bin/env bash
if [[ "${TEST_CAT_FAILURE:-false}" == true ]]; then
    printf 'partial install'
    exit 74
fi
exec "$TEST_SYSTEM_CAT" "$@"
EOF
  chmod +x "$fake_bin/uname" "$fake_bin/curl" "$fake_bin/cat"
}

new_case() {
  local name=$1 tool executable
  case_root="$test_root/$name"
  work="$case_root/work"
  runner_temp="$case_root/runner temp"
  fake_bin="$case_root/fake-bin"
  payload="$case_root/payload"
  archive="$case_root/release.tar.gz"
  checksums="$case_root/checksums.sha256"
  signature="$case_root/checksums.sha256.asc"
  keyring="$trusted_keyring"
  request_log="$case_root/requests"
  mkdir -p "$work" "$runner_temp" "$fake_bin" "$payload"
  # Expose only portable collaborators. In particular, the installer must
  # work without GNU sha256sum, base64 or truncate on a macOS runner.
  for tool in awk bash chmod cp dd gpgv gzip mkdir mktemp openssl rm tar tr wc; do
    executable=$(PATH="$system_path" command -v "$tool")
    ln -s "$executable" "$fake_bin/$tool"
  done
  : >"$request_log"
  extract_dir=gommitlint-0.94.3-linux-x86_64
  binary_inside=gommitlint
  archive_name="$extract_dir.tar.gz"
  mkdir -p "$payload/$extract_dir"
  printf '#!/usr/bin/env bash\nprintf "fixture binary\\n"\n' >"$payload/$extract_dir/$binary_inside"
  chmod +x "$payload/$extract_dir/$binary_inside"
  tar -C "$payload" -czf "$archive" "$extract_dir"
  refresh_checksum
  write_fake_tools
}

refresh_checksum() {
  local digest
  digest=$(openssl dgst -sha256 -r "$archive")
  digest=${digest%% *}
  printf '%s  %s\n' "$digest" "$archive_name" >"$checksums"
  sign_checksums
}

sign_checksums() {
  fixture_gpg --yes --local-user "${1:-release@example.invalid}" \
    --armor --output "$signature" --detach-sign "$checksums"
}

run_case() {
  local download_mode=${1:-complete}
  local uname_s=${2:-Linux}
  local uname_m=${3:-x86_64}
  local cat_failure=${4:-false}
  local curl_version=${5:-8.4.0}
  run_stdout="$case_root/stdout"
  run_stderr="$case_root/stderr"
  set +e
  (
    cd "$work"
    env -i \
      PATH="$fake_bin" \
      HOME="$case_root" TMPDIR="$case_root" \
      GOMMITLINT_VERSION=v0.94.3 \
      RUNNER_TEMP="$runner_temp" \
      SKIP_VERIFICATION="${SKIP_VERIFICATION_OVERRIDE:-false}" \
      TEST_ARCHIVE="$archive" \
      TEST_ARCHIVE_NAME="$archive_name" \
      TEST_CHECKSUMS="$checksums" \
      TEST_SIGNATURE="$signature" \
      GOMMITLINT_RELEASE_KEYRING="$keyring" \
      TEST_REQUEST_LOG="$request_log" \
      TEST_DOWNLOAD_MODE="$download_mode" \
      TEST_UNAME_S="$uname_s" \
      TEST_UNAME_M="$uname_m" \
      TEST_CAT_FAILURE="$cat_failure" \
      TEST_CURL_VERSION="$curl_version" \
      TEST_SYSTEM_CAT="$system_cat" \
      bash "$installer"
  ) >"$run_stdout" 2>"$run_stderr"
  run_status=$?
  set -e
}

assert_contains() {
  local file=$1 expected=$2
  if ! grep -Fq -- "$expected" "$file"; then
    printf 'missing %q in %s:\n' "$expected" "$file" >&2
    command cat "$file" >&2
    return 1
  fi
}

assert_not_contains() {
  local file=$1 unexpected=$2
  if grep -Fq -- "$unexpected" "$file"; then
    printf 'unexpected %q in %s:\n' "$unexpected" "$file" >&2
    command cat "$file" >&2
    return 1
  fi
}

assert_failure() {
  local expected=$1
  ((run_status != 0)) || {
    printf 'installer unexpectedly succeeded\n' >&2
    return 1
  }
  if [[ -n "$expected" ]]; then
    assert_contains "$run_stderr" "$expected" || return 1
  fi
  [[ ! -e "$work/gommitlint" && ! -L "$work/gommitlint" ]] || {
    printf 'failed install wrote into the checkout\n' >&2
    return 1
  }
  [[ ! -e "$runner_temp/gommitlint" && ! -L "$runner_temp/gommitlint" ]] || {
    printf 'failed install left an output behind\n' >&2
    return 1
  }
  local leftovers=("$runner_temp"/gommitlint-action.*)
  ((${#leftovers[@]} == 0)) || {
    printf 'failed install left temporary state: %s\n' "${leftovers[*]}" >&2
    return 1
  }
}

test_successful_verified_install() {
  new_case success
  run_case
  ((run_status == 0))
  [[ -x "$runner_temp/gommitlint" ]]
  [[ ! -e "$work/gommitlint" ]]
  assert_contains "$run_stdout" 'Release signature and checksum verified'
  assert_contains "$run_stdout" 'installed successfully'
  [[ $(<"$request_log") == $'checksums.sha256\nchecksums.sha256.asc\ngommitlint-0.94.3-linux-x86_64.tar.gz' ]]
}

test_darwin_arm64_verified_install() {
  new_case darwin-arm64
  mv "$payload/$extract_dir" "$payload/gommitlint-0.94.3-darwin-arm64"
  extract_dir=gommitlint-0.94.3-darwin-arm64
  archive_name="$extract_dir.tar.gz"
  tar -C "$payload" -czf "$archive" "$extract_dir"
  refresh_checksum
  run_case complete Darwin arm64
  ((run_status == 0))
  [[ -x "$runner_temp/gommitlint" ]]
  assert_contains "$run_stdout" 'Release signature and checksum verified'
  assert_contains "$request_log" "$archive_name"
}

# OpenBSD tar parses options with getopt(3) alone and refuses long options.
test_openbsd_tar_short_options_only() {
  local system_tar
  new_case openbsd-amd64
  mv "$payload/$extract_dir" "$payload/gommitlint-0.94.3-openbsd-x86_64"
  extract_dir=gommitlint-0.94.3-openbsd-x86_64
  archive_name="$extract_dir.tar.gz"
  tar -C "$payload" -czf "$archive" "$extract_dir"
  refresh_checksum
  system_tar=$(readlink "$fake_bin/tar")
  rm -f -- "$fake_bin/tar"
  cat >"$fake_bin/tar" <<EOF
#!/usr/bin/env bash
for argument in "\$@"; do
    [[ "\$argument" == -- || "\$argument" != --* ]] || {
        printf 'tar: unknown option %s\n' "\$argument" >&2
        exit 1
    }
done
exec "$system_tar" "\$@"
EOF
  chmod +x "$fake_bin/tar"
  run_case complete OpenBSD amd64
  ((run_status == 0)) || {
    command cat "$run_stderr" >&2
    return 1
  }
  [[ -x "$runner_temp/gommitlint" ]]
  assert_contains "$request_log" "$archive_name"
}

test_tampered_manifest_fails_signature() {
  new_case tampered-manifest
  # A manifest swapped on the origin does not carry the release key's signature.
  printf '%064d  %s\n' 0 "$archive_name" >"$checksums"
  run_case
  assert_failure 'signature does not verify'
  assert_not_contains "$request_log" "$archive_name"
  assert_not_contains "$run_stderr" 'skip-verification'
}

test_foreign_key_signature_fails() {
  new_case foreign-key
  sign_checksums foreign@example.invalid
  run_case
  assert_failure 'signature does not verify'
}

test_invalid_signature_fails() {
  new_case invalid-signature
  printf 'not an OpenPGP signature\n' >"$signature"
  run_case
  assert_failure 'signature does not verify'
}

test_missing_signature_fails() {
  new_case missing-signature
  run_case signature-missing
  assert_failure 'checksums.sha256.asc'
  assert_not_contains "$request_log" "$archive_name"
}

test_missing_keyring_fails() {
  new_case missing-key
  keyring=''
  run_case
  assert_failure 'GOMMITLINT_RELEASE_KEYRING must point to'
  [[ ! -s "$request_log" ]]
}

test_archive_mismatch_against_signed_manifest() {
  new_case archive-mismatch
  printf 'tampered' >>"$archive"
  run_case
  assert_failure 'archive checksum does not match the signed manifest'
}

test_missing_manifest_entry() {
  new_case missing-entry
  printf '%064d  another-file.tar.gz\n' 0 >"$checksums"
  sign_checksums
  run_case
  assert_failure 'has no entry for'
}

test_malformed_manifest_entry() {
  new_case malformed-entry
  printf 'not-a-sha256  %s\n' "$archive_name" >"$checksums"
  sign_checksums
  run_case
  assert_failure 'is not one SHA-256 digest'
}

test_missing_binary_member() {
  new_case missing-binary
  rm "$payload/$extract_dir/$binary_inside"
  printf 'release notes' >"$payload/$extract_dir/README"
  tar -C "$payload" -czf "$archive" "$extract_dir"
  refresh_checksum
  run_case
  assert_failure 'archive does not contain'
}

test_archive_download_limit() {
  new_case archive-oversize
  run_case archive-oversize
  assert_failure 'download'
}

test_checksum_download_limit() {
  new_case checksums-oversize
  run_case checksums-oversize
  assert_failure 'download'
}

test_signature_download_limit() {
  new_case signature-oversize
  run_case signature-oversize
  assert_failure 'download failed or exceeded 2097152 bytes'
}

test_old_curl_is_rejected_before_download() {
  new_case old-curl
  run_case complete Linux x86_64 false 8.3.9
  assert_failure 'curl 8.4 or newer is required for bounded downloads'
  [[ ! -s "$request_log" ]]
}

test_unparsable_curl_version_is_rejected_before_download() {
  new_case invalid-curl-version
  run_case complete Linux x86_64 false invalid
  assert_failure 'could not determine curl version'
  [[ ! -s "$request_log" ]]
}

test_partial_archive_download_cleanup() {
  new_case partial-download
  run_case archive-partial
  assert_failure 'download failed or exceeded'
}

test_interrupted_archive_download_cleanup() {
  new_case interrupted-download
  run_case archive-interrupted
  assert_failure 'download failed or exceeded'
}

test_partial_output_cleanup() {
  new_case partial-output
  run_case complete Linux x86_64 true
  assert_failure 'could not write the installed binary'
}

test_skip_verification_warning() {
  new_case skip-verification
  keyring=''
  rm -- "$fake_bin/gpgv" "$fake_bin/openssl"
  SKIP_VERIFICATION_OVERRIDE=true run_case
  ((run_status == 0))
  assert_contains "$run_stdout" '::warning::Checksum verification is disabled'
  [[ -x "$runner_temp/gommitlint" ]]
  [[ $(<"$request_log") == "$archive_name" ]]
}

test_existing_file_collision() {
  new_case file-collision
  printf 'keep me' >"$runner_temp/gommitlint"
  run_case
  ((run_status != 0))
  assert_contains "$run_stderr" 'refusing to replace existing'
  [[ "$(<"$runner_temp/gommitlint")" == 'keep me' ]]
}

test_existing_symlink_collision() {
  new_case symlink-collision
  printf 'target' >"$runner_temp/target"
  ln -s target "$runner_temp/gommitlint"
  run_case
  ((run_status != 0))
  assert_contains "$run_stderr" 'refusing to replace existing'
  [[ -L "$runner_temp/gommitlint" && "$(<"$runner_temp/target")" == target ]]
}

test_existing_directory_collision() {
  new_case directory-collision
  mkdir "$runner_temp/gommitlint"
  printf 'keep me' >"$runner_temp/gommitlint/sentinel"
  run_case
  ((run_status != 0))
  assert_contains "$run_stderr" 'refusing to replace existing'
  [[ "$(<"$runner_temp/gommitlint/sentinel")" == 'keep me' ]]
}

test_unsupported_os() {
  new_case unsupported-os
  run_case complete Solaris x86_64
  assert_failure 'unsupported gommitlint release platform'
}

test_unsupported_arch() {
  new_case unsupported-arch
  run_case complete Linux i686
  assert_failure 'unsupported gommitlint release platform'
  run_case complete OpenBSD riscv64
  assert_failure 'unsupported gommitlint release platform'
  [[ ! -s "$request_log" ]]
}

assert_validation_args() {
  local -a expected=("$@")
  local index
  build_validation_args
  [[ ${#ARGS[@]} -eq ${#expected[@]} ]]
  for index in "${!expected[@]}"; do
    [[ "${ARGS[index]}" == "${expected[index]}" ]]
  done
}

test_action_inputs_reject_conflicting_targets() {
  local INPUT_BASE_BRANCH='' INPUT_RANGE='' INPUT_COUNT=''
  local INPUT_VERBOSE=false INPUT_CI_DETECT=true INPUT_SKIP_VERIFICATION=false
  local output

  validate_action_inputs
  INPUT_BASE_BRANCH=origin/main
  validate_action_inputs
  INPUT_RANGE='main..feature'
  if output=$(validate_action_inputs 2>&1); then
    printf 'conflicting base-branch and range were accepted\n' >&2
    return 1
  fi
  [[ "$output" == *'choose at most one target input: base-branch, range, or count'* ]]

  INPUT_BASE_BRANCH=''
  validate_action_inputs
  INPUT_COUNT=5
  if validate_action_inputs >/dev/null 2>&1; then
    return 1
  fi
  INPUT_RANGE=''
  validate_action_inputs
  INPUT_BASE_BRANCH=origin/main
  if validate_action_inputs >/dev/null 2>&1; then
    return 1
  fi
}

test_action_inputs_require_explicit_boolean_spellings() {
  local INPUT_BASE_BRANCH='' INPUT_RANGE='' INPUT_COUNT=''
  local INPUT_VERBOSE=false INPUT_CI_DETECT=true INPUT_SKIP_VERIFICATION=false
  local input invalid output

  for input in verbose ci-detect skip-verification; do
    for invalid in TRUE False 1 yes 'true '; do
      INPUT_VERBOSE=false
      INPUT_CI_DETECT=true
      INPUT_SKIP_VERIFICATION=false
      case "$input" in
      verbose) INPUT_VERBOSE=$invalid ;;
      ci-detect) INPUT_CI_DETECT=$invalid ;;
      skip-verification) INPUT_SKIP_VERIFICATION=$invalid ;;
      esac
      if output=$(validate_action_inputs 2>&1); then
        printf 'invalid boolean accepted for %s\n' "$input" >&2
        return 1
      fi
      [[ "$output" == *"input $input must be exactly 'true' or 'false'"* ]]
    done
  done

  INPUT_VERBOSE=true
  INPUT_CI_DETECT=false
  INPUT_SKIP_VERIFICATION=true
  validate_action_inputs
  INPUT_VERBOSE=false
  INPUT_CI_DETECT=true
  INPUT_SKIP_VERIFICATION=false
  validate_action_inputs
}

test_validation_args_use_the_pinned_release_interface() {
  local INPUT_CONFIG='' INPUT_BASE_BRANCH='' INPUT_RANGE='' INPUT_COUNT=''
  local INPUT_RULES='' INPUT_EXCLUDE_RULES='' INPUT_FORMAT='' INPUT_VERBOSE=false INPUT_LOG_LEVEL=''
  local INPUT_CI_DETECT=true GITHUB_BASE_REF=''
  local -a ARGS=()

  assert_validation_args validate --ci-detect
  INPUT_CI_DETECT=false
  assert_validation_args validate --ci-detect=false
  INPUT_CI_DETECT=TRUE
  assert_validation_args validate --ci-detect=false
  INPUT_CI_DETECT=true
  INPUT_RANGE='main..feature'
  assert_validation_args validate --range main..feature --ci-detect=false
  INPUT_RANGE=''
  INPUT_COUNT=5
  assert_validation_args validate --count 5 --ci-detect=false
  INPUT_COUNT=''
  INPUT_BASE_BRANCH=origin/main
  assert_validation_args validate --base-branch origin/main --ci-detect=false
}

test_validation_args_use_remote_base_on_pull_request() {
  local INPUT_CONFIG='' INPUT_BASE_BRANCH='' INPUT_RANGE='' INPUT_COUNT=''
  local INPUT_RULES='' INPUT_EXCLUDE_RULES='' INPUT_FORMAT='' INPUT_REPORT_FILE=''
  local INPUT_VERBOSE=false INPUT_LOG_LEVEL='' INPUT_CI_DETECT=true GITHUB_BASE_REF=main
  local repo="$test_root/pull-request" tree commit
  local -a ARGS=()

  git init -q "$repo"
  tree=$(git -C "$repo" mktree </dev/null)
  commit=$(git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit-tree "$tree" -m base)
  git -C "$repo" update-ref refs/remotes/origin/main "$commit"
  cd "$repo"

  assert_validation_args validate --base-branch origin/main --ci-detect
  GITHUB_BASE_REF=release
  assert_validation_args validate --ci-detect
  GITHUB_BASE_REF=main
  INPUT_COUNT=3
  assert_validation_args validate --count 3 --ci-detect=false
}

test_validation_args_keep_values_as_single_arguments() {
  local INPUT_CONFIG='policy with spaces.yaml' INPUT_BASE_BRANCH='' INPUT_RANGE='' INPUT_COUNT=''
  local INPUT_RULES='conventional,signoff' INPUT_EXCLUDE_RULES='spell' INPUT_FORMAT=json
  local INPUT_REPORT_FILE='report dir/results.json'
  local INPUT_VERBOSE=true INPUT_LOG_LEVEL=debug INPUT_CI_DETECT=false
  local -a ARGS=()

  assert_validation_args validate --config 'policy with spaces.yaml' \
    --rule conventional,signoff --exclude-rule spell --format json --report-file 'report dir/results.json' --verbose \
    --log-level debug --ci-detect=false
  # shellcheck disable=SC2016 # Shell syntax must stay literal input, never execute.
  INPUT_CONFIG='literal $(not-a-command); *'
  INPUT_VERBOSE=false
  INPUT_FORMAT=sarif
  INPUT_REPORT_FILE=''
  # shellcheck disable=SC2016 # Compare the exact literal argv value.
  assert_validation_args validate --config 'literal $(not-a-command); *' \
    --rule conventional,signoff --exclude-rule spell --format sarif \
    --log-level debug --ci-detect=false
}

tests=(
  test_action_inputs_reject_conflicting_targets
  test_action_inputs_require_explicit_boolean_spellings
  test_validation_args_use_the_pinned_release_interface
  test_validation_args_use_remote_base_on_pull_request
  test_validation_args_keep_values_as_single_arguments
  test_successful_verified_install
  test_darwin_arm64_verified_install
  test_openbsd_tar_short_options_only
  test_tampered_manifest_fails_signature
  test_foreign_key_signature_fails
  test_invalid_signature_fails
  test_missing_signature_fails
  test_missing_keyring_fails
  test_archive_mismatch_against_signed_manifest
  test_missing_manifest_entry
  test_malformed_manifest_entry
  test_missing_binary_member
  test_archive_download_limit
  test_checksum_download_limit
  test_signature_download_limit
  test_old_curl_is_rejected_before_download
  test_unparsable_curl_version_is_rejected_before_download
  test_partial_archive_download_cleanup
  test_interrupted_archive_download_cleanup
  test_partial_output_cleanup
  test_skip_verification_warning
  test_existing_file_collision
  test_existing_symlink_collision
  test_existing_directory_collision
  test_unsupported_os
  test_unsupported_arch
)

failures=0
for test_name in "${tests[@]}"; do
  # A function used as an if condition silently disables errexit throughout
  # its body. Run each case in a strict subshell before inspecting its status.
  set +e
  (
    set -e
    "$test_name"
  )
  test_status=$?
  set -e
  if ((test_status == 0)); then
    printf 'ok - %s\n' "${test_name#test_}"
  else
    printf 'not ok - %s\n' "${test_name#test_}" >&2
    ((failures += 1))
  fi
done

((failures == 0)) || exit 1
printf '1..%d\n' "${#tests[@]}"
