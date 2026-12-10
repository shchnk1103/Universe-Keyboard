// Byte-level .xcstrings canonical checker (REL-108-B1-BUMP-001).
//
// Re-serializes each input catalog with Foundation JSONSerialization using
// the exact options Xcode uses (prettyPrinted + sortedKeys +
// withoutEscapingSlashes) and fails on any byte difference. Unlike the
// Python checker (scripts/ci/check_xcstrings_json.py), this also validates
// key ORDER, because Foundation applies the same ICU collation Xcode does.
//
// Run on macOS (same Foundation as Xcode). Usage:
//   swift scripts/ci/check_xcstrings_canonical.swift <file.xcstrings> [...]
// Exit 0 = all canonical; exit 1 = at least one file differs.

import Foundation

var paths: [String] = []
for arg in CommandLine.arguments.dropFirst() {
    if arg == "--write" { continue }  // reserved; checker is read-only
    paths.append(arg)
}

guard !paths.isEmpty else {
    FileHandle.standardError.write(
        "usage: swift check_xcstrings_canonical.swift <file.xcstrings> [...]\n"
            .data(using: .utf8)!)
    exit(2)
}

var failures: [String] = []
for path in paths {
    let url = URL(fileURLWithPath: path)
    guard let raw = try? Data(contentsOf: url) else {
        failures.append("\(path): unreadable")
        continue
    }
    guard let obj = try? JSONSerialization.jsonObject(with: raw) else {
        failures.append("\(path): invalid JSON")
        continue
    }
    guard
        let canonical = try? JSONSerialization.data(
            withJSONObject: obj,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else {
        failures.append("\(path): re-serialization failed")
        continue
    }
    if canonical != raw {
        failures.append("\(path): not byte-identical to Xcode canonical layout")
    }
}

if !failures.isEmpty {
    FileHandle.standardError.write(
        (failures.joined(separator: "\n") + "\n"
            + "FAIL xcstrings-canonical files=\(paths.count) problems=\(failures.count)\n")
            .data(using: .utf8)!)
    exit(1)
}
FileHandle.standardError.write(
    "PASS xcstrings-canonical files=\(paths.count)\n".data(using: .utf8)!)
exit(0)
