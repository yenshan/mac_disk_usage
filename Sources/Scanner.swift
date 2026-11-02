import Foundation
import Darwin

struct DiskNode: Identifiable, Sendable {
    let id = UUID()
    let path: String
    let name: String
    let isDirectory: Bool
    var bytes: Int64 = 0
    var fileCount = 0
    var children: [DiskNode] = []
}

struct ScanProgress: Sendable {
    let path: String
    let files: Int
    let bytes: Int64
}

struct ScanResult: Sendable {
    let root: DiskNode
    let largestFiles: [DiskNode]
    let inaccessible: [String]
    let inaccessibleCount: Int
    let duration: TimeInterval
}

/// Measures allocated blocks. Directory trees retain only the largest 80 direct files.
final class DiskScanner {
    private var device: dev_t = 0
    private var hardLinks = Set<String>()
    private var largest: [DiskNode] = []
    private var denied: [String] = []
    private var deniedCount = 0
    private var files = 0
    private var bytes: Int64 = 0
    private var lastUpdate = Date.distantPast
    private let progress: @Sendable (ScanProgress) -> Void

    init(progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) {
        self.progress = progress
    }

    func scan(_ url: URL) throws -> ScanResult {
        let start = Date()
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        device = info.st_dev
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            throw NSError(domain: "DiskScanner", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "フォルダを選択してください。"])
        }
        let root = try visit(url, info: info)
        return ScanResult(root: root, largestFiles: largest.sorted { $0.bytes > $1.bytes },
                          inaccessible: denied, inaccessibleCount: deniedCount,
                          duration: Date().timeIntervalSince(start))
    }

    private func recordFailure(_ path: String) {
        deniedCount += 1
        if denied.count < 500 { denied.append(path) }
    }

    private func visit(_ url: URL, info: stat) throws -> DiskNode {
        try Task.checkCancellation()
        let directory = (info.st_mode & S_IFMT) == S_IFDIR
        var node = DiskNode(path: url.path, name: url.lastPathComponent, isDirectory: directory)
        // Never follow symlinks, nor cross into mounted volumes.
        guard info.st_dev == device, (info.st_mode & S_IFMT) != S_IFLNK else { return node }
        if !directory && info.st_nlink > 1 {
            let key = "\(info.st_dev):\(info.st_ino)"
            guard hardLinks.insert(key).inserted else { return node }
        }
        node.bytes = max(0, Int64(info.st_blocks) * 512)
        bytes += node.bytes
        if !directory {
            guard (info.st_mode & S_IFMT) == S_IFREG else { return node }
            files += 1
            node.fileCount = 1
            if largest.count < 100 || node.bytes > (largest.last?.bytes ?? 0) {
                largest.append(node)
                largest.sort { $0.bytes > $1.bytes }
                if largest.count > 100 { largest.removeLast() }
            }
        } else {
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(at: url,
                    includingPropertiesForKeys: nil, options: [])
            } catch {
                recordFailure(url.path)
                return node
            }
            var folders: [DiskNode] = []
            var topFiles: [DiskNode] = []
            for entry in entries {
                try Task.checkCancellation()
                var childInfo = stat()
                guard lstat(entry.path, &childInfo) == 0 else {
                    recordFailure(entry.path)
                    continue
                }
                guard childInfo.st_dev == device,
                      (childInfo.st_mode & S_IFMT) != S_IFLNK else { continue }
                let child = try visit(entry, info: childInfo)
                node.bytes += child.bytes
                node.fileCount += child.fileCount
                if child.isDirectory {
                    folders.append(child)
                } else if topFiles.count < 80 || child.bytes > (topFiles.last?.bytes ?? 0) {
                    topFiles.append(child)
                    topFiles.sort { $0.bytes > $1.bytes }
                    if topFiles.count > 80 { topFiles.removeLast() }
                }
            }
            node.children = (folders + topFiles).sorted { $0.bytes > $1.bytes }
        }
        if Date().timeIntervalSince(lastUpdate) > 0.25 {
            lastUpdate = Date()
            progress(ScanProgress(path: url.path, files: files, bytes: bytes))
        }
        return node
    }
}
