#!/bin/bash
# The fleet's shared rules over this repository: new findings fail, the committed baselines hold the old ones,
# and a Swift file a pull request CHANGES must reach zero findings, baseline or not.
# Usage: scripts/fleet-lint.sh [swift files...]   (no argument: the whole repository, for CI)
# Synced from obyw-one/shi-archi lint/ — never edit the copy.
#
# Two checks per run: SwiftLint with the shared rules (.swiftlint-base-baseline.json), and scripts/doc-in-body.pl, rule 24's
# scope-aware check that a /// doc comment never sits inside a body (.doc-in-body-baseline, a count per file that may only fall).
# The touched-file rule runs only with no argument, because that is the CI call. The changed files come, in order, from .fleet-lint-touched
# (written by scripts/fleet-lint-touched.sh, for a CI that has git and no list), from CI_PIPELINE_FILES (Woodpecker's own JSON list of the
# files the pipeline changes: the SwiftLint image has no git and a private repository cannot be fetched from a step), else from git.
# No list and not a pull request: skipped, and it says so. A pull request with no list FAILS (exit 2): a check that could not run is
# unknown, never clean. Woodpecker leaves CI_PIPELINE_FILES empty above 500 changed files, which is therefore unknown too.
# Exit 0 clean, 1 findings, 2 could not run.
#
# Personal layer (opt-in, never in CI): `--personal`, or FLEET_LINT_PERSONAL=1 in your shell profile so the hooks inherit it, adds the rules of your own
# SwiftLint config named in ~/.shikki/config/personal-rules.toml (`config = "..."`, `owns = ["owner", ...]`). They are ENFORCED (exit 1) only in a repository whose
# origin owner is in `owns`; everywhere else they are printed as advisory and NEVER change the exit status. CI (CI or CI_PIPELINE_EVENT set) ignores the flag and
# never reads that file, so a personal rule cannot fail anyone's pipeline. FLEET_PERSONAL_CONFIG points at another file (tests).
set -euo pipefail
# A git hook exports GIT_DIR, which would make the current folder look like the repository root.
unset GIT_DIR GIT_WORK_TREE
here="$(cd "$(dirname "$0")" && pwd)"
cd "$(git rev-parse --show-toplevel 2>/dev/null || (cd "$here/.." && pwd))"

# ---- personal layer (spec 471a61f5 W5): a wrapper around the floor run, so the floor's own exit points stay untouched ----
args=(); want_personal=${FLEET_LINT_PERSONAL:-0}
for a in "$@"; do if [ "$a" = "--personal" ]; then want_personal=1; else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
if [ "$want_personal" = 1 ] && [ -n "${CI:-}${CI_PIPELINE_EVENT:-}" ]; then
  echo "fleet-lint: personal layer ignored in CI (it is never read there)"; want_personal=0
fi
personal_pass() {
  local cfgfile="${FLEET_PERSONAL_CONFIG:-$HOME/.shikki/config/personal-rules.toml}" parsed owns cfg remote owner owned out n files=()
  [ -f "$cfgfile" ] || { echo "fleet-lint: personal layer requested but $cfgfile does not exist; nothing to apply"; return 0; }
  command -v python3 >/dev/null 2>&1 || { echo "fleet-lint: the personal layer needs python3 to read $cfgfile; skipped (advisory only, floor result unchanged)" >&2; return 0; }
  parsed=$(python3 - "$cfgfile" <<'PYEOF'
import os, sys, tomllib
path = sys.argv[1]
d = tomllib.load(open(path, "rb"))
cfg = os.path.expanduser(d.get("config", ""))
if cfg and not os.path.isabs(cfg):
    cfg = os.path.join(os.path.dirname(path), cfg)
print(cfg)
print(" ".join(d.get("owns", [])))
PYEOF
) || { echo "fleet-lint: $cfgfile is not valid TOML; personal layer skipped" >&2; return 0; }
  cfg=$(printf '%s\n' "$parsed" | sed -n 1p); owns=$(printf '%s\n' "$parsed" | sed -n 2p)
  [ -f "$cfg" ] || { echo "fleet-lint: the personal config '$cfg' named in $cfgfile does not exist; personal layer skipped"; return 0; }
  remote=$(git remote get-url origin 2>/dev/null || true)
  owner=$(printf '%s' "$remote" | sed -E 's#^(git@[^:]+:|https?://[^/]+/|ssh://[^/]+/)##; s#/.*##')
  owned=0; for o in $owns; do [ -n "$owner" ] && [ "$o" = "$owner" ] && owned=1; done
  if [ $# -gt 0 ]; then
    for f in "$@"; do case "$f" in *.swift) [ -f "$f" ] && files+=("$f") ;; esac; done
  else
    local base; base=$(git merge-base HEAD origin/HEAD 2>/dev/null || echo HEAD)
    while IFS= read -r f; do [ -f "$f" ] && files+=("$f"); done < <(git diff --name-only --diff-filter=ACMR "$base" -- '*.swift' 2>/dev/null)
  fi
  [ ${#files[@]} -gt 0 ] || return 0
  out=$(swiftlint lint --quiet --no-cache --force-exclude --config "$cfg" "${files[@]}" 2>&1 || true)
  n=$(printf '%s\n' "$out" | grep -cE ': (error|warning):' || true)
  [ "$n" -gt 0 ] || return 0
  if [ "$owned" = 1 ]; then
    echo "fleet-lint: personal layer, ENFORCED here ($n finding(s); you own '$owner'):" >&2
    printf '%s\n' "$out" | grep -E ': (error|warning):' >&2
    return 1
  fi
  echo "fleet-lint: personal layer, ADVISORY here ($n finding(s); '${owner:-no remote}' is not in your owns list, this never fails):"
  printf '%s\n' "$out" | grep -E ': (error|warning):' | sed 's/: error:/: advisory:/; s/: warning:/: advisory:/'
  return 0
}
if [ "$want_personal" = 1 ] && [ -z "${FLEET_LINT_IN_PERSONAL:-}" ]; then
  frc=0; FLEET_LINT_IN_PERSONAL=1 "$here/$(basename "$0")" "$@" || frc=$?
  prc=0; personal_pass "$@" || prc=$?
  [ "$frc" -ne 0 ] && exit "$frc"
  exit "$prc"
fi
# ---- end of the personal layer ----
command -v swiftlint >/dev/null 2>&1 || { echo "fleet-lint: swiftlint is not installed (brew install swiftlint)" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "fleet-lint: perl is not installed" >&2; exit 2; }
detector="$here/doc-in-body.pl"
[ -f "$detector" ] || { echo "fleet-lint: $detector is missing — this repository is not wired" >&2; exit 2; }
for f in .swiftlint-base.yml .swiftlint-base-baseline.json; do
  [ -f "$f" ] || { echo "fleet-lint: $f is missing — this repository is not wired" >&2; exit 2; }
done
files=()
for f in "$@"; do case "$f" in *.swift) [ -f "$f" ] && files+=("$f") ;; esac; done
[ $# -gt 0 ] && [ ${#files[@]} -eq 0 ] && exit 0
# No argument lints every Swift file, the same set the baseline was written over, and prints how many were read.
quiet=(--quiet)
whole=0
[ ${#files[@]} -eq 0 ] && files=(.) && quiet=() && whole=1
rc=0
swiftlint lint --strict ${quiet[@]+"${quiet[@]}"} --no-cache --force-exclude \
  --config .swiftlint-base.yml --baseline .swiftlint-base-baseline.json "${files[@]}" || rc=$?
# swiftlint exits 2 when --strict finds violations; any other non-zero status means it could not run.
[ "$rc" -eq 2 ] && rc=1
[ "$rc" -le 1 ] || rc=2

swift_files() {
  find . -name '*.swift' -not -path '*/.build/*' -not -path '*/.swiftpm/*' -not -path '*/checkouts/*' \
    -not -path '*/DerivedData/*' -not -path '*/Pods/*' -not -path '*/node_modules/*' | sed 's#^\./##' | sort
}
# Rule 24, scope-aware: a file's count of /// inside a body may not exceed its baseline entry (absent means zero).
dib_rc=0
if [ "$whole" = 1 ]; then
  now=$(swift_files | tr '\n' '\0' | xargs -0 perl "$detector" --count || true)
  # A missing .doc-in-body-baseline claims zero findings; it is never generated here. The rollout command creates it
  # (scripts/refresh-lint-baseline.sh), in the same commit that wires the repository.
  dib_file=.doc-in-body-baseline; [ -f "$dib_file" ] || dib_file=/dev/null
  over=$(printf '%s\n' "$now" | awk -F'\t' -v bfile="$dib_file" 'FILENAME == bfile { if ($0 != "") base[$2] = $1; next } NF == 2 && $1 + 0 > base[$2] + 0 { printf "%s: %d doc comment(s) inside a body, baseline %d\n", $2, $1, base[$2] + 0 }' "$dib_file" -)
  if [ -n "$over" ]; then
    echo "$over" >&2
    echo "fleet-lint: a /// doc comment is allowed only directly above a declaration at type, extension or file scope (rule 24). Delete the comment or move it to the declaration's own ///." >&2
    [ -f .doc-in-body-baseline ] || echo "fleet-lint: this repository has no .doc-in-body-baseline: the rollout creates it (scripts/refresh-lint-baseline.sh in shi-archi), CI never does." >&2
    dib_rc=1
  fi
fi
# Explicit files (the commit and push hooks) are the files being changed, so they take the touched-file rule's zero: a doc comment
# inside a body in any of them fails, baselined or not.
if [ "$whole" = 0 ]; then
  perl "$detector" "${files[@]}" >&2 || { [ "$rc" -eq 0 ] && rc=1; }
  exit "$rc"
fi

touched=()
if [ -f .fleet-lint-touched ]; then
  while IFS= read -r f; do [ -n "$f" ] && [ -f "$f" ] && touched+=("$f"); done < .fleet-lint-touched
  src="from .fleet-lint-touched"
elif [ -n "${CI_PIPELINE_FILES:-}" ]; then
  # A JSON list of strings, read with the perl builtins only: the SwiftLint image's perl has no JSON::PP, and a parse that fails must be unknown, never an empty list.
  listed=$(printf '%s' "$CI_PIPELINE_FILES" | perl -e 'local $/; my $s = <STDIN>; $s =~ /\A\s*\[(.*)\]\s*\z/s or exit 3; my $in = $1; my @o; while ($in =~ /\G\s*"((?:[^"\\]|\\.)*)"\s*(?:,|\z)/gc) { my $x = $1; $x =~ s{\\u([0-9a-fA-F]{4})}{chr(hex($1))}ge; $x =~ s{\\(["\\/])}{$1}g; push @o, $x } $in =~ /\G\s*\z/gc or exit 3; print "$_\n" for @o') \
    || { echo "fleet-lint: CI_PIPELINE_FILES is not a JSON list of strings, so the touched-file rule cannot run" >&2; exit 2; }
  while IFS= read -r f; do [ -n "$f" ] && [ -f "$f" ] && case "$f" in *.swift) touched+=("$f") ;; esac; done <<< "$listed"
  src="from Woodpecker's CI_PIPELINE_FILES"
else
  base="${FLEET_LINT_BASE:-}"
  [ -z "$base" ] && [ -n "${CI_COMMIT_TARGET_BRANCH:-}" ] && base="origin/$CI_COMMIT_TARGET_BRANCH"
  if [ -z "$base" ]; then
    [ "${CI_PIPELINE_EVENT:-}" = "pull_request" ] && { echo "fleet-lint: this is a pull request and no list of changed files is available (CI_PIPELINE_FILES is empty, which Woodpecker does above 500 files, and none was written), so the touched-file rule cannot run" >&2; exit 2; }
    echo "fleet-lint: touched-file rule skipped (no base: not a pull request, FLEET_LINT_BASE unset)"
    [ "$rc" -ne 0 ] && exit "$rc"; exit "$dib_rc"
  fi
  command -v git >/dev/null 2>&1 || { echo "fleet-lint: no git and no .fleet-lint-touched, so the touched-file rule cannot run" >&2; exit 2; }
  if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then git fetch --no-tags --quiet origin "${base#origin/}" 2>/dev/null || true; fi
  git rev-parse --verify --quiet "$base^{commit}" >/dev/null \
    || { echo "fleet-lint: base $base is not available, so the touched-file rule cannot run" >&2; exit 2; }
  while IFS= read -r f; do [ -f "$f" ] && touched+=("$f"); done < <(git diff --name-only --diff-filter=ACMR "$base"...HEAD -- '*.swift')
  src="against $base"
fi
if [ ${#touched[@]} -eq 0 ]; then echo "fleet-lint: touched-file rule: no Swift file changed ($src)"; [ "$rc" -ne 0 ] && exit "$rc"; exit "$dib_rc"; fi
echo "fleet-lint: touched-file rule: ${#touched[@]} Swift file(s) changed ($src) must have zero findings, the baselines do not cover them"
trc=0
swiftlint lint --strict --quiet --no-cache --force-exclude --config .swiftlint-base.yml "${touched[@]}" || trc=$?
[ "$trc" -eq 2 ] && trc=1
[ "$trc" -le 1 ] || trc=2
if ! perl "$detector" "${touched[@]}" >&2; then
  [ "$trc" -eq 0 ] && trc=1
fi
[ "$trc" -ne 0 ] && echo "fleet-lint: a file this pull request changes still has findings (above). Fix them in this pull request; the baselines only hold files nobody touched." >&2
[ "$rc" -ne 0 ] && exit "$rc"
[ "$dib_rc" -ne 0 ] && exit "$dib_rc"
exit "$trc"
