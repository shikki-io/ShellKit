#!/usr/bin/env bash
# sync-doc-snippets.sh <snippets.swift> <catalog.docc> — copy compiled snippets into a DocC catalog.
#
# Fleet tool. The source is obyw-one/shi-archi `scripts/sync-doc-snippets.sh`: change it there, then copy it
# into each consuming repo, whose drift test pins the copy's digest. Never edit a consumer's copy.
#
# Contract with the Swift file: the snippets are `static func`s inside `enum DocSnippet {`, which ends at the
# line `// MARK: - The snippets actually run`. A fence preceded by `<!-- snippet: <functionName> ... -->` is
# rewritten from that function's body. Fences without a marker are left alone.
# Run from the consuming package's root.
set -euo pipefail
[ "$#" -eq 2 ] || { echo "usage: $0 <snippets.swift> <catalog.docc>" >&2; exit 64; }
exec /usr/bin/python3 -I - "$@" <<'PY'
import pathlib, re, sys

SWIFT = pathlib.Path(sys.argv[1])
CATALOG = pathlib.Path(sys.argv[2])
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
pages = sorted(CATALOG.glob("*.md"))
if not pages:
    sys.exit(f"{CATALOG}: no markdown pages found")
for md in pages:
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
