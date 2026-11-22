# How the action installs gommitlint

> **Unreleased:** Signed-manifest authentication described here exists only in
> the current source tree. Published action `v0.9.10` predates this path and
> verifies only the archive checksum from an unsigned same-origin manifest.

## Verification

Gommitlint v0.94.3 publishes `checksums.sha256` and its detached OpenPGP
signature, `checksums.sha256.asc`. The action authenticates the manifest
with `gpgv`, then checks the archive's SHA-256 against it before extraction.
Cosign signs container images and is not used for this archive.

Set `GOMMITLINT_RELEASE_KEYRING` to an absolute, job-visible path to a binary
OpenPGP public keyring containing only the independently trusted release key.
Provision it on the runner outside the repository checkout. The action does
not fetch a key or use the runner's default keyring. Follow the
[v0.94.3 verification guide](https://codefloe.com/itiquette/gommitlint/src/tag/v0.94.3/docs/modules/ROOT/pages/verify.adoc)
to authenticate the full fingerprint. The
[ci-policy revision that introduced the key](https://codefloe.com/itiquette/ci-policy/src/commit/2bedaa77c836990eb8a6b706737a3ed5c5017f0dc696d55cafdfa6b2663f2681/keys)
contains `release-gpg.asc` and `release-gpg.asc.sha256`. From that `keys/`
directory, compare the digest of the armored file against the companion file,
then inspect the fingerprint before converting:

```bash
digest=$(shasum -a 256 < release-gpg.asc) &&
  test "${digest%% *}" = "$(cat release-gpg.asc.sha256)" &&
  gpg --show-keys --with-fingerprint release-gpg.asc
```

The v0.94.3 key fingerprint is `5F29F08D9DA594CBBDF0FF4A68FBFF1293A03E8E`.
After independently confirming the fingerprint, convert with
`gpg --dearmor --output release.gpg release-gpg.asc`. The signature's issuer
fingerprint and the companion digest do not by themselves authenticate the key.
Use a current trusted keyring: `gpgv` does not enforce expiration or revocation.

On GitHub-hosted runners, provision the key in the job as shown in the
[Quick Start](../README.md#quick-start). That step pins the armored key by
SHA-256, so review the digest and fingerprint when you adopt it.

Missing keys or release evidence fail installation. `skip-verification: true`
disables both checks for diagnostics and prints a warning; it is not a fix
for a missing or incorrect trust root.

## The pinned tool

The current tool pin is **Gommitlint v0.94.3**.
The action commit and downloaded tool version are separate identities. There is no tool-version input.
The action's `config` input maps to `--config`. Its `ci-detect` input enables
inference with `--ci-detect` only when no target input is supplied. An explicit
target or opt-out passes `--ci-detect=false`, overriding even an inherited
`GOMMITLINT_CI_DETECT` environment value so selected commits are not overridden.

## Runner requirements

The runner needs Bash, curl 8.4 or newer (Ubuntu 24.04 or newer), tar, Git for checkout, and standard
Unix utilities. Verified installation additionally requires `gpgv` and
OpenSSL for SHA-256 hashing. No Cosign executable or GNU `sha256sum` is needed.

`RUNNER_TEMP` must be writable and must not be a symlink. Each invocation installs into its own private directory under it, so a job can use the action more than once.

Downloads are capped at 128 MiB for the archive and 2 MiB each for the manifest and signature.
Those are download limits, not expanded-size limits. Selected-member extraction is not a whole-archive safety audit.

[Troubleshooting](troubleshooting.md#platforms) lists the archives the installer selects.

## The historical v0.9.10 tag

The historical action tag `v0.9.10` is not a drop-in substitute for the current-source examples.
It downloads from Codeberg, extracts into the working checkout, and interpolates inputs into shell text rather than the current argument array.
Its unsigned checksum comparison is not signed-manifest authentication. Do not select it as an automatic fallback after current verification fails.
