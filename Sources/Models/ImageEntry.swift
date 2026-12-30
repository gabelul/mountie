// Mountie — data model for a sparsebundle image entry.

import Foundation

struct ImageEntry: Identifiable {
    let url: URL
    let name: String
    let limitBytes: Int64?
    /// Backing-store footprint: sum of allocated band files on disk.
    let backingStoreBytes: Int64
    /// Live APFS filesystem utilization when mounted; nil when not mounted.
    let filesystemUsedBytes: Int64?
    let mountPoint: String?

    var id: String { url.path }
    var isMounted: Bool { mountPoint != nil }
    /// Displayed "used" figure: live filesystem usage when mounted, backing-store footprint otherwise.
    var usedBytes: Int64 { filesystemUsedBytes ?? backingStoreBytes }
    var usedGB: Double { Double(usedBytes) / 1_073_741_824 }
    var limitGB: Double? { limitBytes.map { Double($0) / 1_073_741_824 } }
    var backingStoreGB: Double { Double(backingStoreBytes) / 1_073_741_824 }

    /// "14.2 of 20 GB used · /Volumes/kokoro-work" or "… · not mounted"
    var statusText: String {
        var s: String
        if let lb = limitBytes {
            s = String(format: "%.1f of %.0f GB used", usedGB, Double(lb) / 1_073_741_824)
        } else {
            s = String(format: "%.1f GB used", usedGB)
        }
        if let mp = mountPoint {
            s += " · \(mp)"
        } else {
            s += " · not mounted"
        }
        return s
    }
}
