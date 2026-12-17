#!/usr/bin/env bash
# kagami-floors.sh — enforce .kagami/scopes.override.toml's expected_test_min
# floors WITHOUT kagami.
#
# WHY THIS EXISTS, AND WHY IT IS NOT "just run kagami".
#
# `.woodpecker/linux-build.yml` ran a bare `swift build` + `swift test`. That
# proves the suite PASSES, but it proves nothing about the registry's claims:
# the registry's scopes declare expected_test_min floors — eight of them as of
# 0.11.0 — and a bare `swift test` is green whether 35 tests ran or 3 did. A test silently dropped
# out of discovery — a renamed @Suite, a file moved out of the target, a filter
# that stops matching — is exactly the failure a floor catches, and on Linux
# nothing was watching for it.
#
# Routing the Linux gate through kagami itself is NOT possible today, and this
# is measured rather than assumed: kagami's Package.swift declares
# `platforms: [.macOS(.v14)]` with no Linux entry, which is what the comment it
# replaces meant by "the macOS-only test runner". Building kagami from source
# inside every CI container would also mean compiling a large package per
# pipeline run to check four integers. So this script applies the SAME floors
# from the SAME registry file, and kagami stays the macOS entry point.
#
# It reads the registry — it does not restate the floors. Raise a floor in the
# TOML and this enforces the new one on the next run; there is no second copy
# to drift.
set -uo pipefail

REGISTRY="${1:-.kagami/scopes.override.toml}"
[ -f "$REGISTRY" ] || { echo "kagami-floors: no registry at $REGISTRY" >&2; exit 2; }

# Flatten the [[scopes]] blocks to `name<TAB>floor<TAB>pattern|pattern`.
SCOPES="$(awk '
  /^\[\[scopes\]\]/           { if (name != "") print name "\t" floor "\t" pats; name=""; floor=""; pats=""; next }
  /^name *=/                  { gsub(/^name *= *"|"$/, ""); name=$0; next }
  /^expected_test_min *=/     { gsub(/[^0-9]/, ""); floor=$0; next }
  /^type_patterns *=/         { line=$0
                                sub(/^type_patterns *= */, "", line)
                                # Join a MULTI-LINE array before parsing it. The
                                # single-line rule this replaces returned an
                                # EMPTY pattern list for a split array, and an
                                # empty list used to mean SKIPPED, so splitting
                                # one array silently switched off the floor of
                                # whichever scope it belonged to. Measured on
                                # 2026-12-04, when the six patterns of the
                                # ShellKit scope were reformatted and its floor
                                # of 35 quietly stopped being enforced.
                                # NOTE: no apostrophes in here. This awk program
                                # is a single-quoted shell string, so one
                                # apostrophe ends it and the script dies with
                                # "SCOPES: unbound variable".
                                while (line !~ /\]/) { if ((getline nxt) <= 0) break; line = line nxt }
                                sub(/^\[/, "", line); sub(/\].*$/, "", line)
                                gsub(/"/, "", line); gsub(/[ \t]/, "", line)
                                gsub(/,+/, "|", line)
                                sub(/^\|+/, "", line); sub(/\|+$/, "", line)
                                pats=line; next }
  END                         { if (name != "") print name "\t" floor "\t" pats }
' "$REGISTRY")"

[ -n "$SCOPES" ] || { echo "kagami-floors: parsed no scopes from $REGISTRY" >&2; exit 2; }

FAILED=0
printf '%-22s %-6s %-6s %s\n' SCOPE FLOOR RAN VERDICT

while IFS=$'\t' read -r NAME FLOOR PATS; do
  [ -n "$NAME" ] || continue
  # A floor that cannot be enforced is RED, never skipped.
  #
  # This used to `continue` for either missing field, which made a PARSE failure
  # indistinguishable from a scope that declares no floor — and the quiet path
  # won: reformatting one array turned a floor of 35 into a skipped line nobody
  # read. A registry that declares a floor and a gate that cannot apply it must
  # disagree loudly.
  if [ -n "$FLOOR" ] && [ -z "$PATS" ]; then
    printf '%-22s %-6s %-6s %s\n' "$NAME" "$FLOOR" "-" "RED: declares a floor but no type_patterns could be parsed"
    FAILED=1
    continue
  fi
  if [ -z "$FLOOR" ]; then
    printf '%-22s %-6s %-6s %s\n' "$NAME" "-" "-" "SKIPPED: scope declares no floor"
    continue
  fi

  OUT="$(swift test --filter "$PATS" 2>&1)"
  RC=$?

  # Both runners, because this package uses both: XCTest ends each TEST TARGET
  # with a `Test Suite <Selected tests>` header followed by `Executed N tests`,
  # and swift-testing prints `Test run with N test(s)` per target.
  #
  # SUMMED PER TARGET, never `tail -1`. One `swift test --filter` run covers
  # EVERY test target in the package, so the last summary belongs to whichever
  # target sorted last — not to the one holding the scope. The rule this
  # replaces took that last line, and it was correct only while the package had
  # a single test target: adding `ShellKitTerminalTests` made every
  # ShellKitTests scope read the new target s 0 and report RED at a floor it
  # was in fact meeting. The same trap as the multi-line `type_patterns` above
  # — a gate that looks stricter while measuring less.
  #
  # Only the per-target total is counted, never the inner per-suite `Executed`
  # lines, which would multiply-count the same tests.
  XC="$(printf '%s\n' "$OUT" | awk '
    /Test Suite .Selected tests./ {
      if ((getline nxt) <= 0) { exit }
      if (match(nxt, /Executed [0-9]+ test/)) {
        n = substr(nxt, RSTART + 9); sub(/ test.*/, "", n); total += n
      }
    }
    END { print total + 0 }
  ')"
  ST="$(printf '%s\n' "$OUT" | awk '
    match($0, /Test run with [0-9]+ test/) {
      n = substr($0, RSTART + 14); sub(/ test.*/, "", n); total += n
    }
    END { print total + 0 }
  ')"
  RAN=$(( ${XC:-0} + ${ST:-0} ))

  if [ "$RC" -ne 0 ]; then
    printf '%-22s %-6s %-6s %s\n' "$NAME" "$FLOOR" "$RAN" "RED: swift test exited $RC"
    printf '%s\n' "$OUT" | tail -25 | sed 's/^/    /'
    FAILED=1
  elif [ "$RAN" -lt "$FLOOR" ]; then
    printf '%-22s %-6s %-6s %s\n' "$NAME" "$FLOOR" "$RAN" "RED: ran fewer tests than the registry's floor"
    FAILED=1
  else
    printf '%-22s %-6s %-6s %s\n' "$NAME" "$FLOOR" "$RAN" "green"
  fi
done <<< "$SCOPES"

if [ "$FAILED" -ne 0 ]; then
  echo
  echo "kagami-floors: FAILED. A scope below its floor means tests stopped being"
  echo "discovered — fix the discovery, or change the floor in $REGISTRY and say why."
  exit 1
fi
echo
echo "kagami-floors: every scope met its registry floor."
