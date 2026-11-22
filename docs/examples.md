# More examples

The [README](../README.md#examples) has the pull-request workflow, the
last-N-commits form and the configuration-file form. These are the rest.

Examples using `base-branch: origin/main` assume that remote-tracking ref was
fetched through the public or private path in
[Troubleshooting](troubleshooting.md#fatal-bad-revision-error). Pull-request
workflows can avoid that fetch by using the event-SHA `range` from the
README's Quick Start.

These examples assume the job already sets `GOMMITLINT_RELEASE_KEYRING` as
described in [Installation](installation.md#verification).

## Only Check Conventional Commits

```yaml
- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    base-branch: origin/main
    rules: conventional
```

## Skip Signature Checks

This excludes commit signature-policy and sign-off rules. It does not disable release-download verification.
It also does not establish cryptographic commit authentication or signer identity.

```yaml
- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    base-branch: origin/main
    exclude-rules: cryptosignature,signoff
```

## Allow Merge Commits

This excludes the linear-history rule only. Other rules and effective configuration can still reject a merge commit.

```yaml
- uses: itiquette/gommitlint-action@<reviewed-40-character-commit-sha>
  with:
    base-branch: origin/main
    exclude-rules: linearhistory
```

## Configuration

For advanced options like `ignore_commits`, `allow_fixup_commits`, spell
checking, and more, use a `.gommitlint.yaml` configuration file and pass it
with the `config` input. See the
[gommitlint configuration reference](https://docs.itiquette.org/gommitlint/reference/configuration.html)
for all available options. The `config` input maps to the pinned release's
`--config` flag; the current pin is Gommitlint v0.94.3.
