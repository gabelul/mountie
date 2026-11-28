// Mountie — menu bar app + manager window to manage APFS sparsebundle volumes
// stored on any folder or drive you point it at.
// Lists *.sparsebundle images, shows used/limit, mount/eject, create new, resize, delete to Trash.

import SwiftUI
import AppKit

// MARK: - Shell helper

enum Shell {
    /// Run a process, discard output, return exit status.
    @discardableResult
    static func run(_ launchPath: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Run a process, capture stdout bytes.
    static func capture(_ launchPath: String, _ args: [String]) -> (Int32, Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return (-1, Data()) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }
}

// MARK: - Model

struct ImageEntry: Identifiable {
    let url: URL
    let name: String
    let limitBytes: Int64?
    let usedBytes: Int64
    let mountPoint: String?

    var id: String { url.path }
    var isMounted: Bool { mountPoint != nil }
    var usedGB: Double { Double(usedBytes) / 1_073_741_824 }
    var limitGB: Double? { limitBytes.map { Double($0) / 1_073_741_824 } }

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

// MARK: - Store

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
                let used = self.usedBytes(b)
                result.append(ImageEntry(
                    url: b,
                    name: b.deletingPathExtension().lastPathComponent,
                    limitBytes: limit,
                    usedBytes: used,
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

    func setBusy(_ path: String, _ value: Bool) {
        if value {
            busy.insert(path)
        } else {
            busy.remove(path)
        }
    }

    // MARK: Actions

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

    /// Mount a bundle. The mount point is left to macOS, which names it after
    /// the APFS volume inside the bundle. Exit codes are unreliable either
    /// way, so the mount table decides whether it worked.
    /// diskutil is faster; hdiutil is the fallback because it is refused by
    /// the sandbox in some launchd contexts.
    func mount(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            var st = Shell.run("/usr/sbin/diskutil", ["image", "attach", e.url.path])
            if st != 0 && !Self.isMounted("/Volumes/" + e.name) {
                st = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            }
            let mounted = Self.isMounted("/Volumes/" + e.name)
            DispatchQueue.main.async {
                if st != 0 && !mounted {
                    self.lastError = "could not mount \(e.name)"
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Whether a path is a live mount point.
    private static func isMounted(_ path: String) -> Bool {
        let (st, data) = Shell.capture("/sbin/mount", [])
        guard st == 0 else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains(" on \(path) ") || text.contains(" on \(path)\n")
    }

    /// Detach a mounted volume. hdiutil is used for the detach (diskutil has
    /// no image detach subcommand). Detaching the mount point only unmounts
    /// the volume and leaves the image attached, which blocks the next
    /// attach, so the whole image device is detached instead.
    func eject(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            var st: Int32 = -1
            if let mp = e.mountPoint, let whole = Self.imageDevice(for: e) {
                st = Shell.run("/usr/bin/hdiutil", ["detach", whole])
                if st != 0 {
                    st = Shell.run("/usr/bin/hdiutil", ["detach", mp])
                }
            }
            let stillMounted = Self.isMounted(e.mountPoint ?? "")
            DispatchQueue.main.async {
                if st != 0 && stillMounted {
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
    func resize(_ e: ImageEntry, toGB: Int) {
        setBusy(e.url.path, true)
        self.pendingResize = nil
        DispatchQueue.global().async {
            var wasMounted = false
            if let mp = e.mountPoint {
                wasMounted = true
                _ = Shell.run("/usr/bin/hdiutil", ["detach", mp])
            }
            let st = Shell.run("/usr/bin/hdiutil", ["resize", "-size", "\(toGB)g", e.url.path])
            if wasMounted {
                _ = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            }
            DispatchQueue.main.async {
                if st != 0 { self.lastError = "resize exited \(st) for \(e.name) (too small to shrink?)" }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Eject if mounted, then move the sparsebundle to Trash (recoverable).
    func delete(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        self.pendingDelete = nil
        DispatchQueue.global().async {
            if let mp = e.mountPoint {
                _ = Shell.run("/usr/bin/hdiutil", ["detach", mp, "-force"])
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
            var wasMounted = false
            var mp = e.mountPoint
            if mp == nil {
                // Mounted but detected by stale path: find it via hdiutil.
                mp = Self.mountPointForImage(e.url.path, folders: folders)
                if mp != nil { wasMounted = true }
            } else {
                wasMounted = true
            }
            if let m = mp {
                _ = Shell.run("/usr/bin/hdiutil", ["detach", m])
            }
            do {
                try FileManager.default.moveItem(at: e.url, to: dest)
                DispatchQueue.main.async {
                    if let m = mp {
                        // No -mountpoint: macOS names the mount after the APFS volume, and a
                        // failed attach with -mountpoint leaves an undeletable folder in /Volumes.
                        _ = m
                        _ = Shell.run("/usr/bin/hdiutil", ["attach", dest.path])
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

// MARK: - Manager window (AppKit-hosted, opened from the menu bar popover)

final class ManagerWindowController {
    static let shared = ManagerWindowController()
    private var window: NSWindow?

    /// Show (and lazily create) the manager window.
    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "Mountie"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.contentView = NSHostingView(rootView: ManagerView())
            w.center()
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("MountieWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Look & feel (warm paper, terracotta, sage — matches the app icon)

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Theme {
    /// Adaptive colour: first hex in light mode, second in dark mode.
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { a in
            let isDark = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }))
    }
    static let paper = dyn(0xF6EEE0, 0x221C18)
    static let card = dyn(0xFFFAF0, 0x2E2722)
    static let ink = dyn(0x3A2E26, 0xF2E8D9)
    static let muted = dyn(0x8C7B6B, 0xA69584)
    static let line = dyn(0xE8DCC8, 0x403730)
    static let terracotta = dyn(0xC8603A, 0xE27C52)
    static let sage = dyn(0x5B8A5E, 0x7FB583)
    static let track = dyn(0xEADFCC, 0x3A312B)
}

/// Small brand mark for headers: the full icon scene turns to mush at 26 px.
struct BrandMark: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0xE27C52)), Theme.terracotta],
                                     startPoint: .top, endPoint: .bottom))
            Image(systemName: "externaldrive.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Theme.terracotta.opacity(0.3), radius: 3, y: 1)
    }
}

/// Rounded-square drive badge; sage when mounted, soft paper when ejected.
struct DriveBadge: View {
    let mounted: Bool
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(mounted ? Theme.sage.opacity(0.18) : Theme.track)
            Image(systemName: mounted ? "externaldrive.fill.badge.checkmark" : "externaldrive")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(mounted ? Theme.sage : Theme.muted)
        }
        .frame(width: size, height: size)
    }
}

struct StatusPill: View {
    let mounted: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(mounted ? Theme.sage : Theme.muted.opacity(0.6)).frame(width: 6, height: 6)
            Text(mounted ? "mounted" : "ejected")
        }
        .font(.system(size: 10.5, weight: .medium, design: .rounded))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill((mounted ? Theme.sage : Theme.muted).opacity(0.14)))
        .foregroundStyle(mounted ? Theme.sage : Theme.muted)
    }
}

/// Used-of-ceiling bar. Turns warm red above 90% so a full volume is obvious.
struct UsageBar: View {
    let used: Double
    let limit: Double?

    var body: some View {
        let frac = limit.map { min(1, used / max($0, 0.001)) } ?? 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(frac > 0.9 ? Color(nsColor: NSColor(hex: 0xC0392B)) : Theme.terracotta)
                    .frame(width: max(4, g.size.width * frac))
            }
        }
        .frame(height: 6)
    }
}

/// Filled terracotta for the main action, soft outline for the opposite one.
struct PillButtonStyle: ButtonStyle {
    var filled: Bool
    var compact = false
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, width == nil ? (compact ? 12 : 16) : 0)
            .padding(.vertical, compact ? 5 : 7)
            .frame(width: width)
            .foregroundStyle(filled ? Color.white : Theme.ink)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(filled ? Theme.terracotta : Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(filled ? Color.clear : Theme.line, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Small square icon button for secondary actions.
struct IconButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? Theme.terracotta : Theme.muted)
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Theme.terracotta.opacity(0.14) : Color.clear)
            )
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// Compact row for the menu bar popover.
struct PopoverRow: View {
    @ObservedObject var store = Store.shared
    let e: ImageEntry

    var body: some View {
        HStack(spacing: 10) {
            DriveBadge(mounted: e.isMounted, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(e.name).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    StatusPill(mounted: e.isMounted)
                }
                UsageBar(used: e.usedGB, limit: e.limitGB)
                Text(e.statusText).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 6)
            if store.isBusy(e.url.path) {
                ProgressView().controlSize(.small)
            } else if e.isMounted {
                Button("Eject") { store.eject(e) }
                    .buttonStyle(PillButtonStyle(filled: false, compact: true, width: 66))
            } else {
                Button("Mount") { store.mount(e) }
                    .buttonStyle(PillButtonStyle(filled: true, compact: true, width: 66))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// Full row for the manager window: one main action, pin, and an overflow menu.
struct ManagerRow: View {
    @ObservedObject var store = Store.shared
    let e: ImageEntry

    private var pinned: Bool { store.autoMounted.contains(e.url.path) }
    private var inFolder: Bool {
        store.primary.map { e.url.deletingLastPathComponent() == $0.appendingPathComponent("SparseVolumes") } ?? false
    }

    var body: some View {
        HStack(spacing: 14) {
            DriveBadge(mounted: e.isMounted)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(e.name).font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    StatusPill(mounted: e.isMounted)
                }
                UsageBar(used: e.usedGB, limit: e.limitGB)
                Text(e.statusText).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 12)

            if store.isBusy(e.url.path) {
                ProgressView().controlSize(.small).frame(width: 80)
            } else {
                if e.isMounted {
                    Button("Eject") { store.eject(e) }
                        .buttonStyle(PillButtonStyle(filled: false, width: 84))
                } else {
                    Button("Mount") { store.mount(e) }
                        .buttonStyle(PillButtonStyle(filled: true, width: 84))
                }
                Button { store.toggleAutoMount(e) } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(IconButtonStyle(active: pinned))
                .help(pinned ? "Mounts at login — click to remove" : "Mount automatically at login")

                Menu {
                    Button("Open volume") { store.openVolume(e) }.disabled(!e.isMounted)
                    Button("Reveal image in Finder") { store.reveal(e) }
                    Divider()
                    Button("Resize…") { store.pendingResize = e }
                    if !inFolder {
                        Button("Move into SparseVolumes") { store.moveToFolder(e) }
                    }
                    Divider()
                    Button("Move to Trash…", role: .destructive) { store.pendingDelete = e }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 30)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
    }
}

// MARK: - Sheets & dialogs

/// GB size picker: numeric input + slider, kept in sync. Typed value drives the
/// slider live; dragging updates the field on release so typing never gets clobbered.
struct GigPicker: View {
    @Binding var gb: Double
    let minGB: Double
    let maxGB: Double
    @State private var text: String
    @FocusState private var focused: Bool

    init(gb: Binding<Double>, minGB: Double, maxGB: Double) {
        _gb = gb
        self.minGB = minGB
        self.maxGB = maxGB
        _text = State(initialValue: "\(Int(gb.wrappedValue))")
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("GB", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused)
                .onChange(of: text) { _, t in
                    let cleaned = t.replacingOccurrences(of: ",", with: ".")
                    if let v = Double(cleaned), v > 0 {
                        gb = min(maxGB, max(minGB, v))
                    }
                }
                .onChange(of: focused) { _, f in
                    if !f { text = "\(Int(gb))" }
                }
                .onSubmit { text = "\(Int(gb))" }
            Slider(value: $gb, in: minGB...maxGB, step: 8) { editing in
                if !editing { text = "\(Int(gb))" }
            }
            Text("GB")
                .foregroundStyle(.secondary)
        }
    }
}

struct CreateSheet: View {
    @ObservedObject var store = Store.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var gb = 32.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New APFS sparse volume").font(.headline)
            TextField("Name (e.g. voices)", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Limit")
                GigPicker(gb: $gb, minGB: 8, maxGB: 512)
            }
            Text("Sparse: nothing is consumed until you fill it. The limit is just a ceiling. Type the size or drag the slider.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    store.create(name: name, gb: Int(gb))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

struct ResizeSheet: View {
    @ObservedObject var store = Store.shared
    let entry: ImageEntry
    @Environment(\.dismiss) private var dismiss
    @State private var gb: Double

    /// Shrink floor: current used space + headroom, rounded up to the 8 GB step.
    private var minGB: Int {
        let floor = Int((entry.usedGB + 1.0).rounded(.up))
        let stepped = Int(ceil(Double(floor) / 8.0)) * 8
        return max(8, stepped)
    }

    init(entry: ImageEntry) {
        self.entry = entry
        let current = entry.limitGB.map { max(8, Int($0.rounded(.up))) } ?? 32
        _gb = State(initialValue: Double(current))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Resize \"\(entry.name)\"").font(.headline)
            Text(String(format: "Currently %.1f GB used · limit %.0f GB", entry.usedGB, entry.limitGB ?? 0))
                .font(.caption)
                .foregroundStyle(.secondary)
            GigPicker(gb: $gb, minGB: Double(minGB), maxGB: 512)
            Text("Growing is instant. Shrinking only works if enough free space remains inside (min \(minGB) GB). The volume is ejected and remounted automatically. Type the size or drag the slider.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Resize") {
                    store.resize(entry, toGB: Int(gb))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Int(gb) == Int(entry.limitGB ?? 0))
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

// MARK: - Main views

struct ManagerView: View {
    @ObservedObject var store = Store.shared
    @State private var showCreate = false

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { store.pendingDelete != nil },
            set: { if !$0 { store.pendingDelete = nil } }
        )
    }
    private var resizeBinding: Binding<Bool> {
        Binding(
            get: { store.pendingResize != nil },
            set: { if !$0 { store.pendingResize = nil } }
        )
    }

    private var subtitle: String {
        if !store.hasFolders { return "Pick a folder to scan" }
        if !store.missing.isEmpty && store.entries.isEmpty { return "Drive not connected" }
        let base = summary
        return store.missing.isEmpty ? base : base + " · \(store.missing.count) folder not connected"
    }

    private var summary: String {
        let used = store.entries.reduce(0.0) { $0 + $1.usedGB }
        let up = store.entries.filter { $0.isMounted }.count
        return String(format: "%d volumes · %d mounted · %.0f GB used", store.entries.count, up, used)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                BrandMark(size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mountie")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text(subtitle)
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle())
                    .help("Refresh")
                Button { showCreate = true } label: { Label("New volume", systemImage: "plus") }
                    .buttonStyle(PillButtonStyle(filled: true))
            }

            if !store.hasFolders {
                VStack(spacing: 12) {
                    DriveBadge(mounted: false, size: 64)
                    Text("Where do your sparsebundles live?")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text("Pick a folder or an external drive. Mountie looks two levels down for .sparsebundle images.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Button("Add folder…") { store.chooseFolder() }
                        .buttonStyle(PillButtonStyle(filled: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.scanned {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.entries.isEmpty {
                VStack(spacing: 10) {
                    DriveBadge(mounted: false, size: 64)
                    Text(store.missing.isEmpty ? "No sparsebundles here yet" : "Drive not connected")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text(store.missing.isEmpty
                         ? "Create one with New volume, or add the folder that already has them."
                         : "Plug it in. Mountie mounts the drive and your volumes show up on their own.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(store.entries) { e in
                            ManagerRow(e: e)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let err = store.lastError {
                Text(err).font(.caption).foregroundStyle(Color(nsColor: NSColor(hex: 0xC0392B)))
            }

            HStack {
                Label("Pin = mount at login", systemImage: "pin")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                FoldersMenu()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(minWidth: 700, minHeight: 480)
        .background(Theme.paper)
        .tint(Theme.terracotta)
        .sheet(isPresented: $showCreate) { CreateSheet() }
        .sheet(isPresented: resizeBinding) {
            if let e = store.pendingResize {
                ResizeSheet(entry: e)
            }
        }
        .confirmationDialog(
            "Delete sparse volume",
            isPresented: deleteBinding,
            titleVisibility: .visible
        ) {
            Button("Move \"\(store.pendingDelete?.name ?? "")\" to Trash", role: .destructive) {
                if let e = store.pendingDelete { store.delete(e) }
            }
            Button("Cancel", role: .cancel) { store.pendingDelete = nil }
        } message: {
            Text("The image file moves to Trash. A mounted copy is ejected first.")
        }
    }
}

/// Footer menu: which folders Mountie scans.
struct FoldersMenu: View {
    @ObservedObject var store = Store.shared

    var body: some View {
        Menu {
            ForEach(store.folders, id: \.self) { f in
                Button("Stop scanning \(f)") { store.removeFolder(f) }
            }
            if !store.folders.isEmpty { Divider() }
            Button("Add folder…") { store.chooseFolder() }
        } label: {
            Label("Folders", systemImage: "folder")
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(Theme.muted)
    }
}

struct PopoverContent: View {
    @ObservedObject var store = Store.shared
    @State private var showCreate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                BrandMark(size: 26)
                Text("Mountie")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button { showCreate = true } label: { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle())
                    .help("Create new volume")
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle())
                    .help("Refresh")
            }

            if !store.hasFolders {
                Button("Add folder to scan…") { store.chooseFolder() }
                    .buttonStyle(PillButtonStyle(filled: true, compact: true))
            } else if !store.scanned {
                ProgressView().controlSize(.small)
            } else if store.entries.isEmpty {
                Label(store.missing.isEmpty ? "No .sparsebundle images found" : "Drive not connected",
                      systemImage: store.missing.isEmpty ? "tray" : "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                ForEach(store.entries) { e in
                    PopoverRow(e: e)
                }
            }

            if let err = store.lastError {
                Text(err).font(.caption).foregroundStyle(Color(nsColor: NSColor(hex: 0xC0392B)))
            }

            HStack {
                Button("Open Manager") {
                    showCreate = false
                    ManagerWindowController.shared.show()
                }
                .buttonStyle(PillButtonStyle(filled: false, compact: true))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .padding(12)
        .frame(width: 380)
        .background(Theme.paper)
        .tint(Theme.terracotta)
        .sheet(isPresented: $showCreate) { CreateSheet() }
    }
}

@main
struct MountieApp: App {
    init() {
        // Testing hook: `open -a Mountie --args --show` opens the window.
        if CommandLine.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                ManagerWindowController.shared.show()
            }
        }
    }

    var body: some Scene {
        MenuBarExtra("Mountie", systemImage: "opticaldiscdrive") {
            PopoverContent()
        }
        .menuBarExtraStyle(.window)
    }
}
