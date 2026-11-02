import Foundation

struct VolumeInfo: Identifiable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isInternal: Bool
    let total: Int64?
    let available: Int64?
    let usable: Int64?

    static let internalURL = URL(fileURLWithPath: "/System/Volumes/Data")

    static func read(_ url: URL, internalDisk: Bool = false) -> VolumeInfo {
        let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey,
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let total = values?.volumeTotalCapacity.map { Int64($0) }
        let available = values?.volumeAvailableCapacity.map { Int64($0) }
        let estimate = values?.volumeAvailableCapacityForImportantUsage
        let usable: Int64?
        if let estimate, let total, let available,
           estimate > 0, estimate >= available, estimate <= total {
            usable = estimate
        } else { usable = nil }
        let bootName = internalDisk ? (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) : nil
        return VolumeInfo(url: url, name: bootName ?? values?.volumeName ?? url.lastPathComponent,
                          isInternal: internalDisk || values?.volumeIsInternal == true,
                          total: total, available: available, usable: usable)
    }

    static func discover() -> [VolumeInfo] {
        let fm = FileManager.default
        let mounted = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        // Also inspect /Volumes, since the mounted-volume service may be unavailable.
        let entries = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"),
            includingPropertiesForKeys: [.volumeURLKey], options: [])) ?? []
        var urls: [String: URL] = [:]
        for candidate in mounted + entries {
            let url = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard url.path.hasPrefix("/Volumes/"),
                  let mount = try? url.resourceValues(forKeys: [.volumeURLKey]).volume,
                  mount.resolvingSymlinksInPath().standardizedFileURL.path == url.path else { continue }
            urls[url.path] = url
        }
        return [read(internalURL, internalDisk: true)] + urls.values
            .map { read($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
