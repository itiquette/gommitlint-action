# gommitlint-action

<div align="center">

[![GitHub Release](https://img.shields.io/github/v/release/itiquette/gommitlint-action?include_prereleases&style=for-the-badge&color=green)](https://github.com/itiquette/gommitlint-action/releases)

[![License: CC0-1.0](https://img.shields.io/badge/License-CC0--1.0-blue?style=for-the-badge)](#license)
[![REUSE](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fapi.reuse.software%2Fstatus%2Fgithub.com%2Fitiquette%2Fgommitlint-action&query=status&style=for-the-badge&label=REUSE&color=lightblue)](https://api.reuse.software/info/github.com/itiquette/gommitlint-action)

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/itiquette/gommitlint-action/badge?style=for-the-badge)](https://scorecard.dev/viewer/?uri=github.com/itiquette/gommitlint-action)

GitHub Action to validate Git commit messages with [Gommitlint](https://docs.itiquette.org/gommitlint/).

</div>

- Installs Gommitlint v0.94.3 from Codefloe and verifies the archive against
  its OpenPGP-signed SHA-256 manifest by default.
- Selects commits by base branch, range or count.
- Writes GitHub annotations by default. The `format` input also accepts text,
  plain, JSON, SARIF, Forgejo, GitLab and table.

> **Unreleased:** Signed-manifest verification exists only in the current
> source. The published tag `v0.9.10` predates it and uses an old Gommitlint.
> Pin a reviewed commit, not `v0.9.10` or `main`. See
> [Installation](docs/installation.md).

Linux, FreeBSD, OpenBSD, NetBSD and Apple Silicon macOS runners are supported
when the installer prerequisites are available. WSL is best effort.

A [Forgejo version](https://codefloe.com/itiquette/gommitlint-action) of this
action is maintained on Codefloe.

## Quick Start

Replace the placeholder with a commit you have reviewed. The first step
provisions the release key on a GitHub-hosted runner and pins it by digest.

```yaml
name: Validate Commits

on:
  pull_request:
    branches: [main]

permissions:
  contents: read

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - name: Provision Gommitlint release key
        shell: bash
        run: |
          set -euo pipefail
          key="$RUNNER_TEMP/release-gpg.asc"
          curl -fsSL -o "$key" https://codefloe.com/itiquette/ci-policy/raw/commit/2bedaa77c836990eb8a6b706737a3ed5c5017f0dc696d55cafdfa6b2663f2681/keys/release-gpg.asc
          echo "2de911871d9f6927acae43be0c07e6c96cfb6072dcac7dfe1972df133531a961  $key" | sha256sum --check --quiet -
          gpg --batch --dearmor --output "$RUNNER_TEMP/gommitlint-release.gpg" "$key"
          echo "GOMMITLINT_RELEASE_KEYRING=$RUNNER_TEMP/gommitlint-release.gpg" >> "$GITHUB_ENV"

      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0
        with:
          fetch-depth: 0
          persist-credentials: false

      - uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
        with:
          range: ${{ github.event.pull_request.base.sha }}..${{ github.event.pull_request.head.sha }}
```

The event-SHA range avoids a branch-name lookup when both commits are in the
checkout. Check this for pull requests from forks. An explicit `range` or
`count` always wins over the base branch read from the CI environment. To use
`base-branch`, first create the base ref as described in
[Troubleshooting](docs/troubleshooting.md#fatal-bad-revision-error).

## Inputs

| Input | Description | Required | Default |
|-------|-------------|----------|---------|
| `config` | Path to gommitlint configuration file | No | - |
| `base-branch` | Base branch to compare against (comma-separated for fallback, e.g., `main,master,develop`) | No | - |
| `range` | Commit range to validate (e.g., `HEAD~5..HEAD`, `main..HEAD`) | No | - |
| `count` | Validate last N commits from HEAD | No | - |
| `rules` | Narrow validation to specific rules already enabled by the active config (comma-separated) | No | - |
| `exclude-rules` | Exclude specific rules (comma-separated) | No | - |
| `format` | Output format: `text`, `plain`, `json`, `sarif`, `forgejo`, `github`, `gitlab`, `table` | No | `github` |
| `report-file` | Write the report to this path instead of stdout; use `-` for stdout | No | stdout |
| `verbose` | Pass one `--verbose` flag when `true`; accepts only `true` or `false` | No | `false` |
| `log-level` | Log level: `error`, `warn`, `info`, `debug`, `trace` | No | - |
| `skip-verification` | Disable release-signature and checksum verification; emits a warning | No | `false` |
| `ci-detect` | Pass `--ci-detect` when exactly `true` and no target input is supplied, using `origin/<base>` on a pull request when that ref exists; otherwise pass `--ci-detect=false` | No | `true` |

Use at most one of `base-branch`, `range` or `count`. Conflicting inputs are
rejected before anything is downloaded. Boolean inputs must be exactly `'true'`
or `'false'`.

The action has no outputs and uploads no artifacts. Use `format: json` with
`report-file` if a later step needs the result. For draft messages or options
not listed here, use the Gommitlint CLI directly.

### Migrating from v0.9.10

- `no-ci-detect: 'true'` is now `ci-detect: 'false'`.
- Verification needs `GOMMITLINT_RELEASE_KEYRING`, as in the Quick Start.
- Linear history is no longer a default rule, and other Gommitlint defaults
  have changed. Existing commits may get new findings.

## Examples

These assume the job has provisioned the release key as in the Quick Start.

### Validate Last N Commits

```yaml
- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    count: 5
```

### With Configuration File

This form needs the `origin/main` ref; fetch it as shown in
[Troubleshooting](docs/troubleshooting.md#fatal-bad-revision-error).

```yaml
- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    config: .gommitlint.yaml
    base-branch: origin/main
```

## Documentation

- [More examples](docs/examples.md): selecting rules, skipping signature
  checks, allowing merge commits and configuration
- [Installation](docs/installation.md): release verification, the pinned
  version and runner requirements
- [Troubleshooting](docs/troubleshooting.md): SHA-256 repositories, "bad
  revision" errors, private base-branch fetches and platforms
- [Gommitlint](https://docs.itiquette.org/gommitlint/): the commit linter

## Contributing

- [Contributing](CONTRIBUTING.md)
- [Security](SECURITY.md)
- [Changelog](CHANGELOG.md)

## License

The action definition, its scripts, tests, documentation and configuration are
CC0-1.0. The license text is in [`LICENSES/`](LICENSES). The Gommitlint binary
the action installs has its own license.
