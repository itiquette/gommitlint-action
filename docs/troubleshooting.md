# Troubleshooting

## SHA256 Repositories

The action repository's object format and the consumer checkout's object format are separate.

The action installs the one `gommitlint` binary for every checkout; there is no separate SHA-256 build or `sha256` input.
The pinned v0.94.3 reads SHA-1 and SHA-256 repositories in process, without a system Git fallback.

## "fatal: bad revision" Error

This occurs when Git cannot find a referenced commit or branch.
Confirm the intended checkout, commit objects, and remote URL before an approved fetch.
For a public repository, fetch an explicit remote-tracking ref after checkout.
These examples assume the job sets `GOMMITLINT_RELEASE_KEYRING` (see
[Installation](installation.md#verification)).

```yaml
- uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0
  with:
    fetch-depth: 0  # Full history, not just latest commit
    persist-credentials: false

- name: Fetch public base branch
  env:
    GIT_TERMINAL_PROMPT: '0'
  run: git fetch --no-tags origin refs/heads/main:refs/remotes/origin/main

- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    base-branch: origin/main
```

For this public example, `origin` must be publicly readable.
That does not prove Git sent no inherited credentials.

### Private repositories

For a private repository, use a dedicated read-only token scoped to the fetch step.
Do not restore checkout's persisted runner credential for the later third-party action.
This example supplies credentials through a step-local Git helper without writing them to `.git/config`.

Run this before any untrusted step. Review the checkout's local URL rewrites, HTTP headers, and credential configuration first.
Set `GOMMITLINT_FETCH_USERNAME` to the read-only token's account, not necessarily the event actor.
The example disables inherited global/system configuration and credential helpers, but it is not process or host isolation.

```yaml
- name: Fetch private base branch
  env:
    GIT_TERMINAL_PROMPT: '0'
    GIT_CONFIG_NOSYSTEM: '1'
    GIT_CONFIG_GLOBAL: /dev/null
    GIT_CONFIG_COUNT: '0'
    FETCH_USERNAME: ${{ vars.GOMMITLINT_FETCH_USERNAME }}
    FETCH_TOKEN: ${{ secrets.GOMMITLINT_FETCH_TOKEN }}
    FETCH_URL: ${{ github.server_url }}/${{ github.repository }}.git
  shell: bash
  run: |
    set -euo pipefail
    : "${FETCH_USERNAME:?set the token account}" "${FETCH_TOKEN:?set the read-only token}"
    : "${FETCH_URL:?set the reviewed repository URL}"
    [[ "$FETCH_URL" == https://* ]] || exit 1
    git -c credential.helper= \
      -c 'credential.helper=!f() { if [ "$1" = get ]; then printf "username=%s\npassword=%s\n" "$FETCH_USERNAME" "$FETCH_TOKEN"; fi; }; f' \
      -c http.extraHeader= -c http.followRedirects=false \
      fetch --no-tags "$FETCH_URL" refs/heads/main:refs/remotes/origin/main

- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    base-branch: origin/main
```

Keep the token account in the reviewed repository variable. Grant repository read access only.
The token is declared only for the fetch step and is not intentionally passed to the action step.
That scope does not prevent same-user processes or privileged runner operators from inspecting credentials or retained state.
Do not enable shell tracing or assume that `persist-credentials: false` clears unrelated host credentials.

## Platforms

The installer picks the release archive from `uname -s` and `uname -m`
(`aarch64` and `arm64` map to `arm64`, `amd64` and `x86_64` to `x86_64`) and
downloads `gommitlint-<version>-<os>-<arch>.tar.gz`. It accepts these
combinations and refuses any other with
`unsupported gommitlint release platform`:

- `linux`: `x86_64`, `arm64`, `riscv64`
- `freebsd`: `x86_64`, `arm64`
- `netbsd`: `x86_64`, `arm64`
- `openbsd`: `x86_64`, `arm64`
- `darwin`: `arm64` only

WSL reports `linux`, so it gets the Linux archive.
