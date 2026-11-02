import Foundation
import Darwin

func scannerSelfTest() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("disk-atlas-test-\(UUID().uuidString)")
    try fm.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let original = root.appendingPathComponent("nested/file.bin")
    try Data(repeating: 0x41, count: 65536).write(to: original)
    try fm.linkItem(at: original, to: root.appendingPathComponent("hardlink.bin"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
    let result = try DiskScanner().scan(root)
    guard result.root.fileCount == 1 else { throw TestError.failed("Hardlinks counted twice") }
    guard !result.root.children.contains(where: { $0.name == "loop" }) else { throw TestError.failed("Symlink was followed") }
    guard result.largestFiles.count == 1, result.largestFiles[0].bytes >= 65536 else {
        throw TestError.failed("Allocated size or largest files incorrect")
    }
    guard result.root.children.reduce(Int64(0), { $0 + $1.bytes }) <= result.root.bytes else {
        throw TestError.failed("Directory aggregation incorrect")
    }
    for i in 0..<90 { try Data([42]).write(to: root.appendingPathComponent("small-\(i)")) }
    let capped = try DiskScanner().scan(root)
    guard capped.root.fileCount == 91,
          capped.root.children.filter({ !$0.isDirectory }).count == 80 else {
        throw TestError.failed("Display cap changed aggregate counts")
    }
    print("PASS: allocated sizes, hardlink deduplication, symlink exclusion, folder totals, display cap")
}

enum TestError: Error { case failed(String) }
