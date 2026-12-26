#!/bin/bash
# Measures reading, sorting, filtering and folder sizes with 1,000 and 20,000 throwaway files.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cat > "$work/main.swift" <<'SWIFT'
import Foundation
func median(_ work: () -> Void) -> String {
    let clock = ContinuousClock()
    let times = (0..<5).map { _ in clock.measure(work) }.sorted()
    return "\(Int(Double(times[2].components.attoseconds) / 1e15 + Double(times[2].components.seconds) * 1000)) ms"
}
if let folder = ProcessInfo.processInfo.environment["COMPARE"] {
    // Both ways of reading must agree on real folders. Prints differences only.
    var folders = [URL(filePath: folder, directoryHint: .isDirectory)], checked = 0, files = 0, different = 0
    while let next = folders.popLast(), checked < 4000 {
        var kinds: [String: String] = [:]
        guard let fast = BulkReader.read(next, includeHidden: true, &kinds), let slow = try? DirectoryReader.readOneByOne(next, includeHidden: true) else { continue }
        checked += 1; files += slow.count
        let a = fast.sorted { $0.url.path < $1.url.path }, b = slow.sorted { $0.url.path < $1.url.path }
        if a != b {
            different += 1
            if different < 6 {
                if a.count != b.count { print("count", a.count, b.count, next.lastPathComponent) }
                for (x, y) in zip(a, b) where x != y { print(x, "\n", y); break }
            }
        }
        folders += slow.filter { $0.isFolder && !$0.isSymbolicLink }.map(\.url)
    }
    print("compared \(checked) folders, \(files) files, \(different) differ")
    exit(different == 0 ? 0 : 1)
}
for count in [1000, 20000] {
    let folder = URL(filePath: CommandLine.arguments[1]).appending(path: "\(count)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for i in 0..<count { FileManager.default.createFile(atPath: folder.appending(path: "Datei \(i * 7919 % count).txt").path, contents: Data("x".utf8)) }
    var items: [FileItem] = []
    let read = median { items = try! DirectoryReader.read(folder) }
    let sort = median { _ = ListOrder().sorted(items) }
    let match = NameMatch.filter("datei 12")
    let filter = median { _ = items.filter { match($0.name) } }
    let size = median { _ = FolderSize.measure(folder, cancellation: .init()) }
    print("\(count) files: read \(read), sort \(sort), filter \(filter), folder size \(size)")
}
SWIFT
swiftc -O -swift-version 6 Sources/CoveCore/*.swift "$work/main.swift" -o "$work/speed"
"$work/speed" "$work"
