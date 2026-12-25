#!/bin/sh
# Writes .fleet-lint-touched: the Swift files this pull request changes against its base, one per line.
# It exists because the SwiftLint image has no git: this runs in a step that has one, and fleet-lint.sh reads the file.
# Usage: scripts/fleet-lint-touched.sh   (base: $FLEET_LINT_BASE, else origin/$CI_COMMIT_TARGET_BRANCH; neither: writes nothing)
# Synced from obyw-one/shi-archi lint/ — never edit the copy. Exit 0 written or not a pull request, 2 base unavailable.
set -eu
unset GIT_DIR GIT_WORK_TREE
# The workspace belongs to another user inside a CI container, and git refuses a repository it does not own.
git config --global --add safe.directory "${CI_WORKSPACE:-$PWD}" 2>/dev/null || true
cd "$(git rev-parse --show-toplevel)"
rm -f .fleet-lint-touched
base="${FLEET_LINT_BASE:-}"
[ -z "$base" ] && [ -n "${CI_COMMIT_TARGET_BRANCH:-}" ] && base="origin/$CI_COMMIT_TARGET_BRANCH"
[ -n "$base" ] || { echo "fleet-lint-touched: no base (not a pull request, FLEET_LINT_BASE unset), nothing written"; exit 0; }
git rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1 || git fetch --no-tags --quiet origin "${base#origin/}" 2>/dev/null || true
git rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1 || { echo "fleet-lint-touched: base $base is not available" >&2; exit 2; }
git diff --name-only --diff-filter=ACMR "$base"...HEAD -- '*.swift' > .fleet-lint-touched
echo "fleet-lint-touched: $(wc -l < .fleet-lint-touched | tr -d ' ') Swift file(s) changed against $base"
