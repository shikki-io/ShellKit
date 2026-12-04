#!/usr/bin/env bash
# sync-doc-snippets.sh — copy the compiled snippets into the DocC catalog.
#
# `DocumentationFenceRatchetTests` FAILS when the catalog's fenced Swift and
# `Tests/ShellKitTests/DocumentationSnippetTests.swift` disagree. That gate is
# the guarantee; this script is how you satisfy it after changing a snippet,
# instead of retyping the code into the markdown by hand.
#
# Each generated fence carries a provenance marker:
#
#     <!-- snippet: capturingOutput — kept identical to … -->
#     ```swift
#     …
#     ```
#
# The marker names the function in the Swift file whose BODY the fence holds.
# This script rewrites the fence under every marker from that function, so the
# Swift file is the single source and the markdown is a copy with a stated
# origin. Fences with NO marker are left alone — those are the `// Before`
# illustrations of raw `Process()`, which deliberately do not compile.
#
# Run it, then run the gate:
#     ./scripts/sync-doc-snippets.sh && swift test --filter Documentation
set -uo pipefail
cd "$(dirname "$0")/.."
exec /usr/bin/python3 - "$@" <<'PY'
import pathlib, re, sys

SWIFT = pathlib.Path("Tests/ShellKitTests/DocumentationSnippetTests.swift")
CATALOG = pathlib.Path("Sources/ShellKit/ShellKit.docc")

src = SWIFT.read_text().split("\n")
try:
    start = next(i for i, l in enumerate(src) if l.startswith("enum DocSnippet {"))
    end = next(i for i, l in enumerate(src) if l.startswith("// MARK: - The snippets actually run"))
except StopIteration:
    sys.exit(f"{SWIFT}: expected `enum DocSnippet {{` and the `// MARK: - The snippets actually run` divider")

bodies, i = {}, start
while i < end:
    m = re.match(r"    static func (\w+)\(", src[i])
    if not m:
        i += 1
        continue
    j = i
    while not src[j].rstrip().endswith("{"):
        j += 1
    k, body = j + 1, []
    while src[k] != "    }":
        body.append(src[k])
        k += 1
    ded = [(l[8:] if l.startswith("        ") else l) for l in body]
    while ded and not ded[0].strip():
        ded.pop(0)
    while ded and not ded[-1].strip():
        ded.pop()
    bodies[m.group(1)] = "\n".join(ded)
    i = k + 1

if not bodies:
    sys.exit(f"{SWIFT}: no `static func` snippets found — refusing to blank the catalog")

changed_files = 0
for md in sorted(CATALOG.glob("*.md")):
    lines = md.read_text().split("\n")
    out, idx, changed = [], 0, 0
    while idx < len(lines):
        marker = re.match(r"<!-- snippet: (\w+)\b", lines[idx])
        if marker and idx + 1 < len(lines) and lines[idx + 1].strip() == "```swift":
            name = marker.group(1)
            if name not in bodies:
                sys.exit(f"{md.name}: marker names `{name}`, which is not a snippet in {SWIFT.name}")
            close = next(n for n in range(idx + 2, len(lines)) if lines[n].strip() == "```")
            old = "\n".join(lines[idx + 2:close])
            out.append(lines[idx])
            out.append("```swift")
            out.extend(bodies[name].split("\n"))
            out.append("```")
            if old != bodies[name]:
                changed += 1
                print(f"  {md.name}: {name} resynced")
            idx = close + 1
            continue
        out.append(lines[idx])
        idx += 1
    text = "\n".join(out)
    if text != md.read_text():
        md.write_text(text)
        changed_files += 1

print(f"sync-doc-snippets: {len(bodies)} snippets, {changed_files} file(s) rewritten")
PY
