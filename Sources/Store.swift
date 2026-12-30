// Mountie — Store: state, scanning, and disk operations for sparsebundles.

import SwiftUI
import AppKit

final class Store: ObservableObject {
    static let shared = Store()

    @Published var entries: [ImageEntry] = []
    /// Folders to scan for sparsebundles, saved in UserDefaults.
    @Published var folders: [String] = UserDefaults.standard.stringArray(forKey: "scanFolders") ?? []
    /// Configured folders that are not reachable right now (drive unplugged).
    @Published var missing: [String] = []
    /// False until the first scan finishes, so the empty state does not flash at launch.
    @Published var scanned = false
    @Published var busy: Set<String> = []
    @Published var lastError: String?
    @Published var pendingDelete: ImageEntry?
    @Published var pendingResize: ImageEntry?

    /// Bundle paths registered for automatic mounting at login.
    @Published var autoMounted: Set<String> = []

    var hasFolders: Bool { !folders.isEmpty }
    /// New volumes are created here.
    var primary: URL? { folders.first.map { URL(fileURLWithPath: $0) } }

    private func saveFolders() {
        UserDefaults.standard.set(folders, forKey: "scanFolders")
        refresh()
    }

    func addFolder(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !folders.contains(path) else { return }
        folders.append(path)
        saveFolders()
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        saveFolders()
    }

    /// Ask the user for a folder to scan.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan this folder"
        panel.message = "Pick the folder or drive that holds your .sparsebundle images."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { addFolder(url) }
    }
    private var timer: Timer?
    private let scanQueue = DispatchQueue(label: "com.booplex.mountie.scan", qos: .utility)
    private var refreshing = false

    private init() {
        Self.migrateLegacy()
        autoMounted = Set(loadAutoMount().keys)
        if !autoMounted.isEmpty && !FileManager.default.fileExists(atPath: Self.agentURL.path) { installAgent() }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func isBusy(_ path: String) -> Bool { busy.contains(path) }

    private static var lastDriveAttempt = Date.distantPast

    /// If a drive that holds a configured folder is attached but unmounted,
    /// ask diskutil to mount it. Throttled to one attempt per 15s so a missing
    /// drive does not spawn a diskutil every refresh tick.
    static func mountDrivesIfPresent(for folders: [String]) {
        guard Date().timeIntervalSince(lastDriveAttempt) > 15 else { return }
        lastDriveAttempt = Date()
        let wanted = Set(folders.compactMap { f -> String? in
            let parts = f.split(separator: "/")
            return parts.count >= 2 && parts[0] == "Volumes" ? String(parts[1]) : nil
        })
        guard !wanted.isEmpty else { return }
        let (st, data) = Shell.capture("/usr/sbin/diskutil", ["list", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return }
        for disk in disks {
            for part in disk["Partitions"] as? [[String: Any]] ?? [] {
                if let name = part["VolumeName"] as? String, wanted.contains(name),
                   part["MountPoint"] == nil,
                   let id = part["DeviceIdentifier"] as? String {
                    _ = Shell.run("/usr/sbin/diskutil", ["mount", id])
                }
            }
        }
    }

    /// Snapshot scan, off the main thread: a slow external drive can stall for
    /// seconds on metadata IO, so the UI never waits on it. The timer keeps
    /// calling this; overlapping scans are skipped via `refreshing`.
    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let folders = self.folders
        scanQueue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            var missing = folders.filter { !fm.fileExists(atPath: $0) }
            // Drive is plugged in but macOS has not mounted it yet (slow after boot).
            if !missing.isEmpty {
                Self.mountDrivesIfPresent(for: missing)
                missing = folders.filter { !fm.fileExists(atPath: $0) }
            }

            // Look a couple of levels deep (e.g. DevCache/project.sparsebundle)
            // WITHOUT walking the whole drive.
            var seen = Set<String>()
            var bundles: [URL] = []
            for f in folders where !missing.contains(f) {
                for b in Self.findBundles(root: URL(fileURLWithPath: f), maxDepth: 2) where seen.insert(b.path).inserted {
                    bundles.append(b)
                }
            }
            bundles.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }

            // Map mounted sparsebundles to their images.
            // hdiutil's "image-path" is the path at attach time and goes stale after
            // the bundle is moved, so resolve the live backing-store path from the
            // hdid process instead.
            var mounts: [String: String] = [:] // bundle path -> mount point
            let (status, data) = Shell.capture("/usr/bin/hdiutil", ["info", "-plist"])
            if status == 0,
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let images = plist["images"] as? [[String: Any]] {
                for img in images {
                    guard let ents = img["system-entities"] as? [[String: Any]],
                          let mp = ents.compactMap({ $0["mount-point"] as? String }).first else { continue }
                    let pid = (img["hdid-pid"] as? NSNumber)?.intValue ?? 0
                    if let live = pid > 0 ? Self.liveImagePath(pid: pid, folders: folders) : nil {
                        mounts[live] = mp
                    } else if let ip = img["image-path"] as? String {
                        mounts[ip] = mp
                    }
                }
            }

            var result: [ImageEntry] = []
            for b in bundles {
                let path = b.path
                let mp = mounts[path]
                let info = b.appendingPathComponent("Info.plist")
                var limit: Int64?
                if let d = try? Data(contentsOf: info),
                   let pl = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) as? [String: Any],
                   let n = pl["size"] as? NSNumber {
                    limit = n.int64Value
                }
                let backing = self.usedBytes(b)
                // Live APFS filesystem usage when mounted; backing-store footprint otherwise.
                let fsUsed = mp.flatMap { Self.filesystemUsedBytes(at: $0) }
                result.append(ImageEntry(
                    url: b,
                    name: b.deletingPathExtension().lastPathComponent,
                    limitBytes: limit,
                    backingStoreBytes: backing,
                    filesystemUsedBytes: fsUsed,
                    mountPoint: mp
                ))
            }

            DispatchQueue.main.async {
                self.missing = missing
                self.entries = result
                self.scanned = true
                self.refreshing = false
            }
        }
    }

    /// Live path of the sparsebundle backing the given hdid process.
    /// The hdid helper keeps the band files open, so lsof reports the current
    /// on-disk path even after the bundle was moved.
    private static func liveImagePath(pid: Int, folders: [String]) -> String? {
        let (st, data) = Shell.capture("/usr/sbin/lsof", ["-p", String(pid)])
        guard st == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") {
            for f in folders {
                guard let range = line.range(of: f + "/") else { continue }
                var path = String(line[range.lowerBound...])
                if let bands = path.range(of: "/bands") {
                    path = String(path[..<bands.lowerBound])
                }
                if path.hasSuffix(".sparsebundle") { return path }
            }
        }
        return nil
    }

    /// Depth-limited search for *.sparsebundle directories under root.
    /// Never descends into a sparsebundle itself (children are band files).
    private static func findBundles(root: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
            for item in items {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                if item.pathExtension == "sparsebundle" {
                    found.append(item)
                } else {
                    walk(item, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        found.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        return found
    }

    /// Sum real bytes on disk inside a sparsebundle (allocated band files).
    private func usedBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileSizeKey]) {
            for case let f as URL in en {
                if let v = try? f.resourceValues(forKeys: [.totalFileSizeKey]), let s = v.totalFileSize {
                    total += Int64(s)
                }
            }
        }
        return total
    }

    /// Live APFS filesystem utilization for a mounted volume, read via df.
    /// Returns nil when the mount point is unavailable or unreadable.
    private static func filesystemUsedBytes(at mountPoint: String) -> Int64? {
        let (st, data) = Shell.capture("/bin/df", ["-k", mountPoint])
        guard st == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 2 else { return nil }
        // df -k output: Filesystem 1024-blocks Used Available Capacity Mounted-on
        let cols = lines[1].split(separator: " ", omittingEmptySubsequences: true)
        guard cols.count >= 3, let used = Int64(cols[2]) else { return nil }
        return used * 1024
    }

    func setBusy(_ path: String, _ value: Bool) {
        if value {
            busy.insert(path)
        } else {
            busy.remove(path)
        }
    }

    // MARK: Auto-mount registry

    private static let confURL = URL(fileURLWithPath:
        NSHomeDirectory() + "/Library/Application Support/Mountie/automount.conf")
    private static let agentURL = URL(fileURLWithPath:
        NSHomeDirectory() + "/Library/LaunchAgents/com.booplex.mountie.automount.plist")
    private static let scriptURL = URL(fileURLWithPath:
        NSHomeDirectory() + "/Library/Scripts/mountie-automount.py")

    /// Read the registry: bundle path -> preferred mount point.
    func loadAutoMount() -> [String: String] {
        guard let text = try? String(contentsOf: Self.confURL, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard let path = parts.first, !path.isEmpty, !path.hasPrefix("#") else { continue }
            out[String(path)] = parts.count > 1 ? String(parts[1]) : ""
        }
        return out
    }

    /// Write the registry and (re)install the LaunchAgent.
    func saveAutoMount(_ registry: [String: String]) {
        let dir = Self.confURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = registry.keys.sorted().map { "\($0)|\(registry[$0] ?? "")" }.joined(separator: "\n") + "\n"
        do {
            try text.write(to: Self.confURL, atomically: true, encoding: .utf8)
        } catch {
            lastError = "could not write automount.conf: \(error.localizedDescription)"
            return
        }
        installAgent()
        autoMounted = Set(registry.keys)
    }

    /// Register or unregister a bundle for mounting at login.
    func toggleAutoMount(_ e: ImageEntry) {
        var reg = loadAutoMount()
        if reg[e.url.path] != nil {
            reg.removeValue(forKey: e.url.path)
        } else {
            // Use the current mount point so it comes back where the user expects.
            reg[e.url.path] = e.mountPoint ?? defaultMountPoint(for: e)
        }
        saveAutoMount(reg)
    }

    /// Where a bundle should mount when it is not currently mounted.
    /// Volume name is stored in the APFS container, not in Info.plist, so the
    /// bundle name is the best available guess.
    private func defaultMountPoint(for e: ImageEntry) -> String {
        "/Volumes/" + e.name
    }

    /// Carry the pin list over from the app's old name (Sparse Manager) and
    /// retire its LaunchAgent so two agents never fight over the same bundles.
    private static func migrateLegacy() {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let oldConf = home + "/Library/Application Support/SparseManager/automount.conf"
        let oldAgent = home + "/Library/LaunchAgents/com.booplex.sparse-manager.automount.plist"
        if fm.fileExists(atPath: oldConf), !fm.fileExists(atPath: confURL.path) {
            try? fm.createDirectory(at: confURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(atPath: oldConf, toPath: confURL.path)
        }
        if fm.fileExists(atPath: oldAgent) {
            _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/com.booplex.sparse-manager.automount"])
            try? fm.removeItem(atPath: oldAgent)
            try? fm.removeItem(atPath: home + "/Library/Scripts/sparse-manager-automount.py")
        }
    }

    /// Install (or refresh) the LaunchAgent that runs the mount script.
    /// The script ships as a bundle resource and is copied into place, so the
    /// agent always runs the version that matches this build.
    private func installAgent() {
        if let scriptSource = Bundle.main.url(forResource: "mountie-automount", withExtension: "py") {
            try? FileManager.default.removeItem(at: Self.scriptURL)
            try? FileManager.default.copyItem(at: scriptSource, to: Self.scriptURL)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: Self.scriptURL.path)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>com.booplex.mountie.automount</string>
          <key>ProgramArguments</key>
          <array>
            <string>/usr/bin/python3</string>
            <string>\(Self.scriptURL.path)</string>
          </array>
          <key>RunAtLoad</key><true/>
          <!-- StartOnMount (a boolean), not WatchPaths: mounting a bundle
               writes band files inside the drive, which would re-trigger a
               WatchPaths directory watch and loop the agent forever. -->
          <key>StartOnMount</key><true/>
        </dict>
        </plist>
        """
        try? plist.write(to: Self.agentURL, atomically: true, encoding: .utf8)

        // Reload the agent so changes take effect without a logout.
        _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/com.booplex.mountie.automount"])
        _ = Shell.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", Self.agentURL.path])
    }

    /// Ensure the drive holding `path` is mounted before we try to touch a
    /// file on it. Returns true when the path is accessible (already mounted
    /// or successfully mounted).
    private static func ensureDriveMounted(for path: String) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return true }
        // Path looks like /Volumes/<DriveName>/.../bundle.sparsebundle
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        let volumeRoot = "/Volumes/" + parts[1]
        if fm.fileExists(atPath: volumeRoot) { return true }
        let (st, data) = Shell.capture("/usr/sbin/diskutil", ["list", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return false }
        for disk in disks {
            for part in disk["Partitions"] as? [[String: Any]] ?? [] {
                if let name = part["VolumeName"] as? String, name == String(parts[1]),
                   part["MountPoint"] == nil,
                   let id = part["DeviceIdentifier"] as? String {
                    _ = Shell.run("/usr/sbin/diskutil", ["mount", id])
                    break
                }
            }
        }
        // Give the kernel a moment to attach the drive.
        Thread.sleep(forTimeInterval: 1.0)
        return fm.fileExists(atPath: path)
    }

    /// Mount a bundle. The mount point is left to macOS, which names it after
    /// the APFS volume inside the bundle. Exit codes are unreliable either
    /// way, so hdiutil info -plist decides whether the specific image came up,
    /// not just any volume appearing in the mount table.
    /// diskutil is faster; hdiutil is the fallback because it is refused by
    /// the sandbox in some launchd contexts.
    func mount(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            // Already up? Skip the attach entirely — hdiutil would just
            // report "already attached" and we'd waste a second cycle.
            if Self.imageIsMounted(at: e.url.path) {
                DispatchQueue.main.async {
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            // The bundle lives on an external drive that may be plugged in
            // but not yet mounted. Mount the drive first so the path exists.
            guard Self.ensureDriveMounted(for: e.url.path) else {
                DispatchQueue.main.async {
                    self.lastError = "drive not available for \(e.name)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            var st = Shell.run("/usr/sbin/diskutil", ["image", "attach", e.url.path])
            if st != 0 && !Self.imageIsMounted(at: e.url.path) {
                st = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            }
            let mounted = Self.imageIsMounted(at: e.url.path)
            DispatchQueue.main.async {
                if st != 0 && !mounted {
                    self.lastError = "could not mount \(e.name)"
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Whether the sparsebundle at `path` is currently mounted, verified
    /// against hdiutil info -plist so we confirm the specific image, not
    /// just any volume with a similar name appearing in the mount table.
    private static func imageIsMounted(at path: String) -> Bool {
        let (st, data) = Shell.capture("/usr/bin/hdiutil", ["info", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return false }
        for img in images {
            let ip = img["image-path"] as? String ?? ""
            let alias = img["image-alias"] as? String ?? ""
            if ip != path && alias != path { continue }
            let ents = img["system-entities"] as? [[String: Any]] ?? []
            let mp = ents.compactMap { $0["mount-point"] as? String }.first
            return mp != nil
        }
        return false
    }

    /// Whether a path is a live mount point.
    private static func isMounted(_ path: String) -> Bool {
        let (st, data) = Shell.capture("/sbin/mount", [])
        guard st == 0 else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains(" on \(path) ") || text.contains(" on \(path)\n")
    }

    /// Detach a mounted volume. Uses detachAndVerify so the kernel has time
    /// to tear down the mount point and the mount table confirms the volume
    /// is actually gone before we return.
    func eject(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            let ok = Self.detachAndVerify(e)
            let stillMounted = e.mountPoint.map { Self.isMounted($0) } ?? false
            DispatchQueue.main.async {
                if !ok && stillMounted {
                    self.lastError = "could not eject \(e.name) - volume busy"
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Whole disk device of the image backing a mounted bundle.
    private static func imageDevice(for e: ImageEntry) -> String? {
        let (st, data) = Shell.capture("/usr/bin/hdiutil", ["info", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return nil }
        for img in images {
            let ents = img["system-entities"] as? [[String: Any]] ?? []
            let mp = ents.compactMap { $0["mount-point"] as? String }.first
            guard mp == e.mountPoint else { continue }
            // The first entity is the whole disk of the image.
            guard let first = ents.first,
                  let dev = first["dev-entry"] as? String else { continue }
            return dev
        }
        return nil
    }

    /// Detach a mounted bundle and verify the volume is actually gone.
    /// Returns true only when detachment is confirmed via the mount table.
    /// Callers must not modify a backing bundle while it is still mounted.
    private static func detachAndVerify(_ e: ImageEntry) -> Bool {
        guard let mp = e.mountPoint else { return true } // nothing mounted, nothing to detach
        let st = Shell.run("/usr/bin/hdiutil", ["detach", mp, "-force"])

        // Give the kernel a moment to tear down the mount point.
        if st == 0 {
            for _ in 0..<10 {
                if !Self.isMounted(mp) { return true }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }

        // Final check: is the volume truly gone?
        return !Self.isMounted(mp)
    }

    func create(name: String, gb: Int) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        guard let primary = primary else {
            lastError = "add a folder first, new volumes are created in the first one"
            return
        }
        let dest = primary.appendingPathComponent("\(clean).sparsebundle").path
        setBusy(dest, true)
        DispatchQueue.global().async {
            let st = Shell.run("/usr/bin/hdiutil", [
                "create", "-type", "SPARSEBUNDLE", "-size", "\(gb)g",
                "-fs", "APFS", "-volname", clean, dest
            ])
            DispatchQueue.main.async {
                if st != 0 { self.lastError = "create exited \(st) (name already used?)" }
                self.setBusy(dest, false)
                self.refresh()
            }
        }
    }

    /// Grow or shrink the size limit. Ejects first if mounted, remounts after.
    /// Growing is instant (only Info.plist changes); shrinking needs free space inside.
    /// Aborts if the volume cannot be verified detached — never resize a mounted image.
    func resize(_ e: ImageEntry, toGB: Int) {
        setBusy(e.url.path, true)
        self.pendingResize = nil
        DispatchQueue.global().async {
            var wasMounted = false
            if e.mountPoint != nil {
                wasMounted = true
                guard Self.detachAndVerify(e) else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, resize aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            }
            let st = Shell.run("/usr/bin/hdiutil", ["resize", "-size", "\(toGB)g", e.url.path])
            var reattachErr: Int32 = 0
            if wasMounted {
                reattachErr = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            }
            DispatchQueue.main.async {
                if st != 0 { self.lastError = "resize exited \(st) for \(e.name) (too small to shrink?)" }
                else if reattachErr != 0 { self.lastError = "resized but could not remount \(e.name)" }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Eject if mounted, then move the sparsebundle to Trash (recoverable).
    /// Aborts if the volume cannot be verified detached — never trash a mounted image.
    func delete(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        self.pendingDelete = nil
        DispatchQueue.global().async {
            if e.mountPoint != nil {
                guard Self.detachAndVerify(e) else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, delete aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            }
            do {
                try FileManager.default.trashItem(at: e.url, resultingItemURL: nil)
                DispatchQueue.main.async {
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastError = "delete failed: \(error.localizedDescription)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            }
        }
    }

    /// Move a bundle into SparseVolumes inside the first configured folder.
    /// Renames within the same filesystem; a mounted volume is detached and
    /// re-attached at the same mountpoint so hdiutil tracks the new path.
    func moveToFolder(_ e: ImageEntry) {
        let fm = FileManager.default
        guard let primary = primary else { return }
        let folders = self.folders
        let folder = primary.appendingPathComponent("SparseVolumes")
        let dest = folder.appendingPathComponent(e.url.lastPathComponent)
        guard dest != e.url else { return }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            lastError = "could not create SparseVolumes: \(error.localizedDescription)"
            return
        }
        guard !fm.fileExists(atPath: dest.path) else {
            lastError = "\(e.name) already exists in SparseVolumes"
            return
        }
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            var mp = e.mountPoint
            if mp == nil {
                // Mounted but detected by stale path: find it via hdiutil.
                mp = Self.mountPointForImage(e.url.path, folders: folders)
            }
            if let m = mp {
                // Temporarily swap mountPoint so detachAndVerify checks the right path.
                let detached = Self.detachAndVerify(ImageEntry(
                    url: e.url, name: e.name, limitBytes: e.limitBytes,
                    backingStoreBytes: e.backingStoreBytes,
                    filesystemUsedBytes: e.filesystemUsedBytes, mountPoint: m
                ))
                guard detached else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, move aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            }
            do {
                try FileManager.default.moveItem(at: e.url, to: dest)
                var reattachErr: Int32 = 0
                if mp != nil {
                    // No -mountpoint: macOS names the mount after the APFS volume, and a
                    // failed attach with -mountpoint leaves an undeletable folder in /Volumes.
                    reattachErr = Shell.run("/usr/bin/hdiutil", ["attach", dest.path])
                }
                DispatchQueue.main.async {
                    if reattachErr != 0 {
                        self.lastError = "moved but could not remount \(e.name)"
                    }
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastError = "move failed: \(error.localizedDescription)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            }
        }
    }

    /// Find the mount point of a sparsebundle image path, matching either the
    /// recorded image-path or the live hdid backing-store path.
    private static func mountPointForImage(_ path: String, folders: [String]) -> String? {
        let (st, data) = Shell.capture("/usr/bin/hdiutil", ["info", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return nil }
        for img in images {
            guard let ents = img["system-entities"] as? [[String: Any]],
                  let mp = ents.compactMap({ $0["mount-point"] as? String }).first else { continue }
            if let ip = img["image-path"] as? String, ip == path { return mp }
            if let pid = (img["hdid-pid"] as? NSNumber)?.intValue, pid > 0,
               let live = liveImagePath(pid: pid, folders: folders), live == path { return mp }
        }
        return nil
    }

    func reveal(_ e: ImageEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([e.url])
    }

    func openVolume(_ e: ImageEntry) {
        if let mp = e.mountPoint {
            NSWorkspace.shared.open(URL(fileURLWithPath: mp))
        }
    }
}
