# shellcheck shell=bash
# SPDX-FileCopyrightText: The Gommitlint Action Authors
# SPDX-License-Identifier: CC0-1.0

# Check inputs and build argv only; no installation or product execution.
# Keep these flags compatible with GOMMITLINT_VERSION in action.yml.
validate_action_inputs() {
  local selector_count=0
  [[ -n "${INPUT_BASE_BRANCH:-}" ]] && selector_count=$((selector_count + 1))
  [[ -n "${INPUT_RANGE:-}" ]] && selector_count=$((selector_count + 1))
  [[ -n "${INPUT_COUNT:-}" ]] && selector_count=$((selector_count + 1))
  if ((selector_count > 1)); then
    printf "ERROR: choose at most one target input: base-branch, range, or count. Leave all three empty to use the tool's default selection.\n" >&2
    return 1
  fi

  validate_boolean_input verbose "${INPUT_VERBOSE:-false}" || return 1
  validate_boolean_input ci-detect "${INPUT_CI_DETECT:-true}" || return 1
  validate_boolean_input skip-verification "${INPUT_SKIP_VERIFICATION:-false}" || return 1
}

validate_boolean_input() {
  case "$2" in
  true | false) return 0 ;;
  *)
    printf "ERROR: input %s must be exactly 'true' or 'false'.\n" "$1" >&2
    return 1
    ;;
  esac
}

build_validation_args() {
  ARGS=(validate)
  [[ -n "${INPUT_CONFIG:-}" ]] && ARGS+=(--config "$INPUT_CONFIG")
  [[ -n "${INPUT_BASE_BRANCH:-}" ]] && ARGS+=(--base-branch "$INPUT_BASE_BRANCH")
  [[ -n "${INPUT_RANGE:-}" ]] && ARGS+=(--range "$INPUT_RANGE")
  [[ -n "${INPUT_COUNT:-}" ]] && ARGS+=(--count "$INPUT_COUNT")
  [[ -n "${INPUT_RULES:-}" ]] && ARGS+=(--rule "$INPUT_RULES")
  [[ -n "${INPUT_EXCLUDE_RULES:-}" ]] && ARGS+=(--exclude-rule "$INPUT_EXCLUDE_RULES")
  [[ -n "${INPUT_FORMAT:-}" ]] && ARGS+=(--format "$INPUT_FORMAT")
  [[ -n "${INPUT_REPORT_FILE:-}" ]] && ARGS+=(--report-file "$INPUT_REPORT_FILE")
  [[ "${INPUT_VERBOSE:-false}" == "true" ]] && ARGS+=(--verbose)
  [[ -n "${INPUT_LOG_LEVEL:-}" ]] && ARGS+=(--log-level "$INPUT_LOG_LEVEL")

  # CI detection is opt-in in the pinned release. Explicit false also
  # overrides GOMMITLINT_CI_DETECT inherited from the runner environment.
  if [[ "${INPUT_CI_DETECT:-true}" != "true" || -n "${INPUT_BASE_BRANCH:-}${INPUT_RANGE:-}${INPUT_COUNT:-}" ]]; then
    ARGS+=(--ci-detect=false)
    return 0
  fi
  # Detection yields the bare base name, but a pull-request checkout usually
  # has only the remote-tracking ref.
  if [[ -n "${GITHUB_BASE_REF:-}" ]] &&
    git show-ref --verify --quiet "refs/remotes/origin/${GITHUB_BASE_REF}"; then
    ARGS+=(--base-branch "origin/${GITHUB_BASE_REF}")
  fi
  ARGS+=(--ci-detect)
  return 0
}
