#!/usr/bin/env just --justfile

# SPDX-FileCopyrightText: The Gommitlint Action Authors
#
# SPDX-License-Identifier: CC0-1.0

# Lint and test recipes for the Gommitlint GitHub Action.

set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

# Override with NANOLINTER=/path/to/nanolinter to lint with a local build.
nanolinter_cmd := env("NANOLINTER", "nanolinter")

[private]
default:
    @"{{ just_executable() }}" --justfile "{{ justfile() }}" --list --unsorted

# Install the pinned development tools
[group('setup')]
install-dev-tools:
    mise install

# Show the lint plan and its tools
[group('setup')]
doctor:
    @{{ nanolinter_cmd }} doctor

# Lint and run the offline installer tests
[group('development')]
verify: lint test

# Run the offline installer tests
[group('test')]
test:
    @bash tests/installer_test.sh

# Run the full lint suite
[group('lint')]
lint *args:
    @"{{ just_executable() }}" --justfile "{{ justfile() }}" --fmt --check
    @{{ nanolinter_cmd }} verify "$@"

# Apply configured lint fixes
[group('lint')]
lint-fix:
    @{{ nanolinter_cmd }} fix

# Preview the changelog for a version
[group('release')]
changelog version:
    git-chglog --config .chglog/config.yml {{ quote(version) }}
