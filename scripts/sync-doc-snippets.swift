/// Fleet tool, source obyw-one/shi-archi `scripts/sync-doc-snippets.swift`: edit it there, never a consumer's copy.
/// Run `swift scripts/sync-doc-snippets.swift <snippets.swift> <catalog.docc>`; fences marked `<!-- snippet: name -->` are rewritten.
enum SyncDocSnippets {
    static let usage = "<snippets.swift> <catalog.docc>"
}

import Foundation

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = CommandLine.arguments
guard args.count == 3 else { fail("usage: \(args[0]) \(SyncDocSnippets.usage)", code: 64) }
let swiftURL = URL(filePath: args[1])
let catalogURL = URL(filePath: args[2], directoryHint: .isDirectory)

let source = try String(contentsOf: swiftURL, encoding: .utf8).components(separatedBy: "\n")
guard let start = source.firstIndex(where: { $0.hasPrefix("enum DocSnippet {") }),
      let end = source.firstIndex(where: { $0.hasPrefix("// MARK: - The snippets actually run") })
else {
    fail("\(swiftURL.lastPathComponent): expected `enum DocSnippet {` and the `// MARK: - The snippets actually run` divider")
}

let funcPattern = try NSRegularExpression(pattern: #"^    static func (\w+)\("#)
let markerPattern = try NSRegularExpression(pattern: #"^<!-- snippet: (\w+)\b"#)

func firstCapture(_ pattern: NSRegularExpression, in line: String) -> String? {
    let range = NSRange(line.startIndex..., in: line)
    guard let match = pattern.firstMatch(in: line, range: range), let group = Range(match.range(at: 1), in: line)
    else { return nil }
    return String(line[group])
}

var bodies: [String: String] = [:]
var index = start
while index < end {
    guard let name = firstCapture(funcPattern, in: source[index]) else {
        index += 1
        continue
    }
    var open = index
    while !source[open].trimmingCharacters(in: .whitespaces).hasSuffix("{") { open += 1 }
    var cursor = open + 1
    var body: [String] = []
    while source[cursor] != "    }" {
        body.append(source[cursor])
        cursor += 1
    }
    var dedented = body.map { $0.hasPrefix("        ") ? String($0.dropFirst(8)) : $0 }
    while let first = dedented.first, first.trimmingCharacters(in: .whitespaces).isEmpty { dedented.removeFirst() }
    while let last = dedented.last, last.trimmingCharacters(in: .whitespaces).isEmpty { dedented.removeLast() }
    bodies[name] = dedented.joined(separator: "\n")
    index = cursor + 1
}

guard !bodies.isEmpty else { fail("\(swiftURL.lastPathComponent): no `static func` snippets found — refusing to blank the catalog") }

let pages = try FileManager.default.contentsOfDirectory(at: catalogURL, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "md" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !pages.isEmpty else { fail("\(args[2]): no markdown pages found") }

var changedFiles = 0
for page in pages {
    let original = try String(contentsOf: page, encoding: .utf8)
    let lines = original.components(separatedBy: "\n")
    var output: [String] = []
    var cursor = 0
    while cursor < lines.count {
        if let name = firstCapture(markerPattern, in: lines[cursor]),
           cursor + 1 < lines.count, lines[cursor + 1].trimmingCharacters(in: .whitespaces) == "```swift" {
            guard let body = bodies[name] else {
                fail("\(page.lastPathComponent): marker names `\(name)`, which is not a snippet in \(swiftURL.lastPathComponent)")
            }
            guard let close = ((cursor + 2)..<lines.count).first(where: {
                lines[$0].trimmingCharacters(in: .whitespaces) == "```"
            }) else { fail("\(page.lastPathComponent): the fence after `\(name)` never closes") }
            let old = lines[(cursor + 2)..<close].joined(separator: "\n")
            output.append(lines[cursor])
            output.append("```swift")
            output.append(contentsOf: body.components(separatedBy: "\n"))
            output.append("```")
            if old != body { print("  \(page.lastPathComponent): \(name) resynced") }
            cursor = close + 1
            continue
        }
        output.append(lines[cursor])
        cursor += 1
    }
    let text = output.joined(separator: "\n")
    if text != original {
        try text.write(to: page, atomically: true, encoding: .utf8)
        changedFiles += 1
    }
}

print("sync-doc-snippets: \(bodies.count) snippets, \(changedFiles) file(s) rewritten")
