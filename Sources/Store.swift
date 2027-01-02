// Mountie — Store: state, scanning, and disk operations for sparsebundles.

import SwiftUI
import AppKit
import Darwin
import UserNotifications
import ServiceManagement
import CoreServices

enum StoreError: Error {
    case busy
    case unknownState
}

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

    /// Onboarding state: true if user has completed onboarding (or skipped).
    var onboardingComplete: Bool {
        get { UserDefaults.standard.bool(forKey: "onboardingComplete") }
        set { UserDefaults.standard.set(newValue, forKey: "onboardingComplete") }
    }

    /// Show onboarding on first launch (or when user requests it).
    func showOnboarding() {
        onboardingComplete = false
    }

    /// Shared advisory lock with the Python LaunchAgent so Swift and the
    /// agent never detach/modify the same bundle simultaneously.
    private static let lockURL = URL(fileURLWithPath:
        NSHomeDirectory() + "/Library/Caches/Mountie/automount.lock")

    /// Acquire the same exclusive lock the Python LaunchAgent uses.
    /// Returns the file descriptor, or nil if another process holds it.
    /// The caller must call `releaseLock(_:)` when done.
    private func acquireLock() -> Int32? {
        let dir = Self.lockURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(Self.lockURL.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return nil }
        let result = flock(fd, Int32(LOCK_EX | LOCK_NB))
        if result != 0 {
            close(fd)
            return nil
        }
        return fd
    }

    private func releaseLock(_ fd: Int32) {
        close(fd)
    }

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
        startFSEvents()
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        saveFolders()
        startFSEvents()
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

    /// FSEvents stream watching configured folders for changes.
    private var fsStream: FSEventStreamRef?

    private init() {
        Self.migrateLegacy()
        autoMounted = Set(loadAutoMount().keys)

        // Always refresh the installed Python agent script so existing
        // installations pick up updates (including security fixes), even
        // when the LaunchAgent plist is already present.
        _ = refreshInstalledScript()

        // Only install agent if user has explicitly enabled auto-mount.
        // The preference defaults to true for backward compatibility.
        let autoMountPref = UserDefaults.standard.object(forKey: "autoMountEnabled") as? Bool ?? true
        if autoMountPref && !autoMounted.isEmpty && !FileManager.default.fileExists(atPath: Self.agentURL.path) {
            installAgent()
        }

        // Event-driven refresh: NSWorkspace mount/unmount notifications.
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onDriveEvent()
        }
        wsCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onDriveEvent()
        }

        startFSEvents()

        // Safety-net timer: catch anything events might miss (e.g. hdiutil
        // attach from outside the app). Slow enough to not thrash exFAT drives.
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Called when a drive is mounted or unmounted system-wide.
    private func onDriveEvent() {
        // Small delay to let the filesystem settle before scanning.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refresh()
        }
    }

    /// Start (or restart) the FSEvents watcher on configured folders.
    private func startFSEvents() {
        // Stop any existing stream.
        if let stream = fsStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            fsStream = nil
        }

        let paths = folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { (_, info, _, _, _, _) in
            guard let info = info else { return }
            let store = Unmanaged<Store>.fromOpaque(info).takeUnretainedValue()
            store.onDriveEvent()
        }

        fsStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, // latency in seconds
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        )
        if let stream = fsStream {
            FSEventStreamSetDispatchQueue(stream, scanQueue)
            FSEventStreamStart(stream)
        }
    }

    // MARK: Notifications

    private var notificationsAuthorized = false

    /// Request notification permission once, then post a notification.
    func notify(title: String, body: String) {
        guard notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        if !notificationsAuthorized {
            center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                DispatchQueue.main.async {
                    self?.notificationsAuthorized = granted
                    if granted { self?.postNotification(title: title, body: body) }
                }
            }
        } else {
            postNotification(title: title, body: body)
        }
    }

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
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

    /// Write the registry and (re)install the LaunchAgent if auto-mount is enabled.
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
        if autoMountEnabled {
            installAgent()
        }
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
    /// Refresh the installed Python agent script from the bundled copy.
    /// Copies atomically when contents differ, and sets executable permissions.
    /// Returns true if the script is up to date (or was successfully updated).
    private func refreshInstalledScript() -> Bool {
        guard let scriptSource = Bundle.main.url(forResource: "mountie-automount", withExtension: "py"),
              let bundled = try? String(contentsOf: scriptSource, encoding: .utf8) else {
            lastError = "could not read bundled automount script"
            return false
        }

        let installed = try? String(contentsOf: Self.scriptURL, encoding: .utf8)
        if installed == bundled {
            return true // already up to date
        }

        // Atomic replacement: write to temp, then replaceItemAt (APFS atomic).
        // Falls back to moveItem for first install where destination doesn't exist.
        let dir = Self.scriptURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent(".mountie-automount.tmp")
        do {
            try bundled.write(to: tempURL, atomically: true, encoding: .utf8)
            var isDir: ObjCBool = false
            let destExists = FileManager.default.fileExists(atPath: Self.scriptURL.path, isDirectory: &isDir)
            if destExists {
                _ = try FileManager.default.replaceItemAt(Self.scriptURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: Self.scriptURL)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: Self.scriptURL.path)
            return true
        } catch {
            lastError = "could not update automount script: \(error.localizedDescription)"
            return false
        }
    }

    private func installAgent() {
        _ = refreshInstalledScript()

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

    /// Ensure the drive holding `path` is mounted and the bundle is accessible.
    /// Returns true when the bundle directory and its Info.plist exist.
    /// Verifies the parent volume is actually mounted (not merely present as
    /// a directory) before considering the drive available.
    private static func ensureDriveMounted(for path: String) -> Bool {
        let fm = FileManager.default
        let infoPlist = path + "/Info.plist"
        // Bundle already accessible?
        if fm.fileExists(atPath: infoPlist) { return true }

        // Path looks like /Volumes/<DriveName>/.../bundle.sparsebundle
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        let volumeName = String(parts[1])
        let volumeRoot = "/Volumes/" + volumeName

        // Is the volume already actually mounted?
        if isMounted(volumeRoot) {
            // Volume is mounted but bundle may be missing.
            return fm.fileExists(atPath: infoPlist)
        }

        // Not mounted — find the partition by VolumeName and mount it.
        let (st, data) = Shell.capture("/usr/sbin/diskutil", ["list", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return false }

        var didMount = false
        for disk in disks {
            for part in disk["Partitions"] as? [[String: Any]] ?? [] {
                if let name = part["VolumeName"] as? String, name == volumeName,
                   part["MountPoint"] == nil,
                   let id = part["DeviceIdentifier"] as? String {
                    let mountSt = Shell.run("/usr/sbin/diskutil", ["mount", id])
                    didMount = (mountSt == 0)
                    break
                }
            }
            if didMount { break }
        }
        guard didMount else { return false }

        // Bounded polling: wait up to ~5 seconds for the bundle to appear.
        for _ in 0..<50 {
            Thread.sleep(forTimeInterval: 0.1)
            if fm.fileExists(atPath: infoPlist) {
                return true
            }
        }
        return false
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
                if !mounted {
                    self.lastError = "could not mount \(e.name)"
                    self.notify(title: "Mount failed", body: "Could not mount \(e.name). Check the volume and try again.")
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Mount a sparsebundle by URL path. Creates a minimal ImageEntry and mounts it.
    func mountByPath(_ url: URL) {
        // Create a minimal entry — refresh() will populate full details
        let entry = ImageEntry(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            limitBytes: nil,
            backingStoreBytes: 0,
            filesystemUsedBytes: nil,
            mountPoint: nil
        )
        mount(entry)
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

    /// Fresh state of a sparsebundle's backing image, resolved against a current
    /// `hdiutil info -plist` snapshot. Fails closed: any inspection failure is
    /// `.unknown`, never `.detached`.
    enum ImageState {
        case detached
        case attached(device: String, mountPoints: [String])
        case unknown
    }

    /// Resolve the backing image of the bundle at `path` using a fresh
    /// `hdiutil info -plist` snapshot. Matches by recorded image-path/image-alias
    /// and by live path (hdid-pid -> lsof) so moved bundles are still found.
    private static func imageState(for path: String, folders: [String]) -> ImageState {
        let (st, data) = Shell.capture("/usr/bin/hdiutil", ["info", "-plist"])
        guard st == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else {
            return .unknown
        }

        for img in images {
            let ip = img["image-path"] as? String ?? ""
            let alias = img["image-alias"] as? String ?? ""
            let matchesRecordedPath = (ip == path || alias == path)

            let matchesLivePath: Bool
            if matchesRecordedPath {
                matchesLivePath = true
            } else if let pid = (img["hdid-pid"] as? NSNumber)?.intValue, pid > 0,
                      let live = liveImagePath(pid: pid, folders: folders) {
                matchesLivePath = (live == path)
            } else {
                matchesLivePath = false
            }

            guard matchesRecordedPath || matchesLivePath else { continue }

            let ents = img["system-entities"] as? [[String: Any]] ?? []
            let mountPoints = ents.compactMap { $0["mount-point"] as? String }
            let wholeDevice = ents.first.flatMap { $0["dev-entry"] as? String }

            if mountPoints.isEmpty {
                // Image is attached but no volume is mounted (half-attached).
                // This is NOT detached — the backing image is still held.
                guard let device = wholeDevice else { return .unknown }
                return .attached(device: device, mountPoints: [])
            }
            guard let device = wholeDevice else { return .unknown }
            return .attached(device: device, mountPoints: mountPoints)
        }

        // Image not found in hdiutil info at all — not attached.
        return .detached
    }

    /// Detach the backing image of `e` and verify it is actually detached.
    /// Uses normal detach (no `-force`): a busy volume means an application
    /// may be writing to it, and we must not pull the filesystem out from
    /// under it. Returns false if state cannot be determined or detachment
    /// cannot be verified — callers must not proceed.
    private static func detachAndVerify(_ e: ImageEntry, folders: [String]) -> Bool {
        // Fresh state check, not trusting a potentially stale mountPoint field.
        let state = imageState(for: e.url.path, folders: folders)

        switch state {
        case .detached:
            return true
        case .unknown:
            return false
        case .attached(let device, _):
            // Try normal detach first. -force can pull a live filesystem out
            // from under running applications.
            let st = Shell.run("/usr/bin/hdiutil", ["detach", device])
            guard st == 0 else { return false }

            // Poll until the specific image is confirmed detached.
            for _ in 0..<25 {
                let newState = imageState(for: e.url.path, folders: folders)
                if case .detached = newState { return true }
                if case .unknown = newState { return false }
                Thread.sleep(forTimeInterval: 0.2)
            }

            // Final confirmation.
            if case .detached = imageState(for: e.url.path, folders: folders) {
                return true
            }
            return false
        }
    }

    /// Detach a mounted volume. Fails closed: if detachment cannot be
    /// verified, the volume stays mounted and the caller is told why.
    func eject(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            let ok = Self.detachAndVerify(e, folders: self.folders)
            var detail = "volume busy"
            if !ok, let procs = self.openFiles(on: e), !procs.isEmpty {
                detail = "files open by \(procs.prefix(3).joined(separator: ", "))"
                if procs.count > 3 { detail += " +\(procs.count - 3) more" }
            }
            DispatchQueue.main.async {
                if !ok {
                    self.lastError = "could not eject \(e.name) - \(detail)"
                    self.notify(title: "Eject failed", body: "Could not eject \(e.name): \(detail).")
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Eject all mounted volumes.
    func ejectAll() {
        let mounted = entries.filter { $0.isMounted }
        guard !mounted.isEmpty else { return }
        setBusy("__ejectAll__", true)
        DispatchQueue.global().async {
            var failures: [String] = []
            for e in mounted {
                if !Self.detachAndVerify(e, folders: self.folders) {
                    failures.append(e.name)
                }
            }
            DispatchQueue.main.async {
                let ejectedCount = mounted.count - failures.count
                if !failures.isEmpty {
                    let names = failures.joined(separator: ", ")
                    self.lastError = "could not eject: \(names)"
                    self.notify(title: "Eject All", body: "Ejected \(ejectedCount), failed: \(failures.count)")
                } else {
                    self.lastError = ""
                    self.notify(title: "Eject All", body: "Ejected \(ejectedCount) volume\(ejectedCount == 1 ? "" : "s")")
                }
                self.setBusy("__ejectAll__", false)
                self.refresh()
            }
        }
    }

    /// Verify sparsebundle integrity.
    /// When mounted, runs diskutil verifyVolume on the filesystem.
    /// When detached, checks the bundle structure (Info.plist, band files).
    func verifyIntegrity(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        DispatchQueue.global().async {
            var result = "verification failed"
            var success = false

            if let mp = e.mountPoint, FileManager.default.fileExists(atPath: mp) {
                // Mounted: verify the APFS filesystem.
                let (st, data) = Shell.capture("/usr/sbin/diskutil", ["verifyVolume", mp])
                if st == 0 {
                    success = true
                    result = "filesystem verified OK"
                } else {
                    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    result = "filesystem check failed: \(text)"
                }
            } else {
                // Detached: check bundle structure.
                let fm = FileManager.default
                let infoPlist = e.url.appendingPathComponent("Info.plist")
                guard fm.fileExists(atPath: infoPlist.path) else {
                    result = "Info.plist missing — bundle is corrupt"
                    DispatchQueue.main.async {
                        self.lastError = result
                        self.notify(title: "Verify failed", body: "\(e.name): \(result)")
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
                // Try to parse Info.plist.
                guard let _ = try? String(contentsOf: infoPlist, encoding: .utf8) else {
                    result = "Info.plist is not readable"
                    DispatchQueue.main.async {
                        self.lastError = result
                        self.notify(title: "Verify failed", body: "\(e.name): \(result)")
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
                // Check that the sparsebundle directory has bands.
                let contents = (try? fm.contentsOfDirectory(atPath: e.url.path)) ?? []
                let bandCount = contents.filter { $0.hasPrefix("bands/") || $0.contains(".band") }.count
                if bandCount == 0 && contents.count <= 2 {
                    result = "no band files found — bundle may be empty or corrupt"
                } else {
                    success = true
                    result = "bundle structure OK (\(contents.count) items)"
                }
            }

            DispatchQueue.main.async {
                self.lastError = success ? nil : result
                if !success {
                    self.notify(title: "Verify failed", body: "\(e.name): \(result)")
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Check for open files on a mounted volume before ejecting.
    /// Returns the list of processes holding files open, or nil if clean.
    func openFiles(on e: ImageEntry) -> [String]? {
        guard let mp = e.mountPoint else { return nil }
        let (st, data) = Shell.capture("/usr/sbin/lsof", ["+D", mp])
        guard st == 0 else { return nil } // lsof returns 1 when no files found
        let text = String(decoding: data, as: UTF8.self)
        var processes = Set<String>()
        for line in text.split(separator: "\n").dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 1 { processes.insert(String(parts[0])) }
        }
        return processes.isEmpty ? nil : Array(processes)
    }

    // MARK: Launch at login

    /// Whether the app is registered to launch at login.
    var launchAtLoginEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    /// Toggle launch at login registration.
    func setLaunchAtLogin(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            objectWillChange.send()
        } catch {
            lastError = "could not update login item: \(error.localizedDescription)"
        }
    }

    // MARK: Settings

    /// Whether the user wants auto-mount enabled (persisted preference).
    var autoMountEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoMountEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoMountEnabled") }
    }

    /// Whether the auto-mount LaunchAgent is currently installed.
    var autoMountInstalled: Bool {
        FileManager.default.fileExists(atPath: Self.agentURL.path)
    }

    /// Enable or disable the auto-mount LaunchAgent.
    func setAutoMountEnabled(_ enabled: Bool) {
        autoMountEnabled = enabled
        objectWillChange.send()
        if enabled {
            if !autoMounted.isEmpty && !autoMountInstalled {
                installAgent()
            }
        } else {
            // Unload the agent and remove the plist.
            _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/com.booplex.mountie.automount"])
            try? FileManager.default.removeItem(at: Self.agentURL)
        }
    }

    /// Whether failure notifications are enabled. Defaults to true.
    var notificationsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "notificationsEnabled"); objectWillChange.send() }
    }

    /// Open the auto-mount agent log file.
    func openAgentLog() {
        let logURL = URL(fileURLWithPath:
            NSHomeDirectory() + "/Library/Logs/mountie-automount.log")
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            lastError = "no agent log yet — mount or unmount a drive first"
        }
    }

    /// App version from the bundle.
    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// Create a new sparsebundle in the first configured folder (legacy).
    func create(name: String, gb: Int) {
        _ = create(name: name, gb: gb, destination: nil)
    }

    /// Create a new sparsebundle at a specific destination folder.
    /// Returns the created bundle path on success, nil on failure.
    func create(name: String, gb: Int, destination: URL?) -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        
        let destFolder = destination ?? primary
        guard let destFolder = destFolder else {
            lastError = "add a folder first, new volumes are created in the first one"
            return nil
        }
        
        let destPath = destFolder.appendingPathComponent("\(clean).sparsebundle").path
        
        // Validate: check if destination already exists
        if FileManager.default.fileExists(atPath: destPath) {
            lastError = "A sparsebundle named '\(clean)' already exists at this location"
            return nil
        }
        
        // Validate: check if destination is writable
        guard FileManager.default.isWritableFile(atPath: destFolder.path) else {
            lastError = "Destination folder is not writable"
            return nil
        }
        
        setBusy(destPath, true)
        DispatchQueue.global().async {
            let st = Shell.run("/usr/bin/hdiutil", [
                "create", "-type", "SPARSEBUNDLE", "-size", "\(gb)g",
                "-fs", "APFS", "-volname", clean, destPath
            ])
            DispatchQueue.main.async {
                if st != 0 {
                    self.lastError = "create exited \(st) (name already used?)"
                    self.setBusy(destPath, false)
                    return
                }
                self.setBusy(destPath, false)
                self.refresh()
            }
        }
        return destPath
    }

    /// Grow or shrink the size limit. Ejects first if mounted, remounts after.
    /// Growing is instant (only Info.plist changes); shrinking needs free space inside.
    /// Aborts if the volume cannot be verified detached — never resize a mounted image.
    /// Holds the same advisory lock as the Python LaunchAgent so the two
    /// processes never detach/modify the same bundle simultaneously.
    func resize(_ e: ImageEntry, toGB: Int) {
        setBusy(e.url.path, true)
        self.pendingResize = nil
        DispatchQueue.global().async {
            guard let lockFD = self.acquireLock() else {
                DispatchQueue.main.async {
                    self.lastError = "another operation is in progress for \(e.name)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            defer { self.releaseLock(lockFD) }

            // Fresh state check: a volume may have been mounted elsewhere
            // since this entry was scanned. Never trust a cached mountPoint.
            // Fail closed on unknown state — never modify without knowing.
            let resizeState = Self.imageState(for: e.url.path, folders: self.folders)
            var wasMounted = false
            switch resizeState {
            case .detached:
                wasMounted = false
            case .attached:
                wasMounted = true
                guard Self.detachAndVerify(e, folders: self.folders) else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, resize aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            case .unknown:
                DispatchQueue.main.async {
                    self.lastError = "could not inspect \(e.name) - resize aborted"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            let st = Shell.run("/usr/bin/hdiutil", ["resize", "-size", "\(toGB)g", e.url.path])
            var reattachErr: Int32 = 0
            if st != 0 && wasMounted {
                // Restore the original mount state on resize failure.
                reattachErr = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            } else if wasMounted {
                reattachErr = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
            }
            DispatchQueue.main.async {
                var msgs: [String] = []
                if st != 0 { msgs.append("resize exited \(st) for \(e.name) (too small to shrink?)") }
                if reattachErr != 0 { msgs.append("could not remount \(e.name)") }
                self.lastError = msgs.joined(separator: "; ")
                if !msgs.isEmpty {
                    self.notify(title: "Resize failed", body: msgs.joined(separator: ". "))
                }
                self.setBusy(e.url.path, false)
                self.refresh()
            }
        }
    }

    /// Eject if mounted, then move the sparsebundle to Trash (recoverable).
    /// Aborts if the volume cannot be verified detached — never trash a mounted image.
    /// Holds the same advisory lock as the Python LaunchAgent.
    func delete(_ e: ImageEntry) {
        setBusy(e.url.path, true)
        self.pendingDelete = nil
        DispatchQueue.global().async {
            guard let lockFD = self.acquireLock() else {
                DispatchQueue.main.async {
                    self.lastError = "another operation is in progress for \(e.name)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            defer { self.releaseLock(lockFD) }

            // Fresh state check before trash — never delete a mounted image.
            // Fail closed on unknown state.
            let deleteState = Self.imageState(for: e.url.path, folders: self.folders)
            var wasDetached = false
            switch deleteState {
            case .detached:
                wasDetached = false
            case .attached:
                wasDetached = true
                guard Self.detachAndVerify(e, folders: self.folders) else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, delete aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            case .unknown:
                DispatchQueue.main.async {
                    self.lastError = "could not inspect \(e.name) - delete aborted"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            do {
                try FileManager.default.trashItem(at: e.url, resultingItemURL: nil)
                // Remove the auto-mount pin for the deleted bundle.
                self.unregisterAutoMount(for: e.url.path)
                DispatchQueue.main.async {
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    // Attempt to restore the original mount state if we detached.
                    if wasDetached {
                        let restoreErr = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
                        if restoreErr != 0 {
                            self.lastError = "delete failed: \(error.localizedDescription); restore also failed"
                        } else {
                            self.lastError = "delete failed: \(error.localizedDescription); volume restored"
                        }
                    } else {
                        self.lastError = "delete failed: \(error.localizedDescription)"
                    }
                    self.notify(title: "Delete failed", body: self.lastError ?? "Unknown error")
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            }
        }
    }

    /// Move a bundle into SparseVolumes inside the first configured folder.
    /// Renames within the same filesystem; a mounted volume is detached and
    /// re-attached at the same mountpoint so hdiutil tracks the new path.
    /// Holds the same advisory lock as the Python LaunchAgent.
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
            guard let lockFD = self.acquireLock() else {
                DispatchQueue.main.async {
                    self.lastError = "another operation is in progress for \(e.name)"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            defer { self.releaseLock(lockFD) }

            // Fresh state check: never trust a cached mountPoint before moving.
            let moveState = Self.imageState(for: e.url.path, folders: folders)
            if case .attached = moveState {
                guard Self.detachAndVerify(e, folders: folders) else {
                    DispatchQueue.main.async {
                        self.lastError = "could not eject \(e.name) - volume busy, move aborted"
                        self.setBusy(e.url.path, false)
                        self.refresh()
                    }
                    return
                }
            } else if case .unknown = moveState {
                DispatchQueue.main.async {
                    self.lastError = "could not inspect \(e.name) - move aborted"
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
                return
            }
            let wasDetached: Bool
            switch moveState {
            case .attached: wasDetached = true
            default: wasDetached = false
            }
            do {
                try FileManager.default.moveItem(at: e.url, to: dest)
                // Migrate the auto-mount pin to the new path.
                self.migrateAutoMount(from: e.url.path, to: dest.path)
                var reattachErr: Int32 = 0
                if wasDetached {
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
                    // Attempt to restore the original mount state if we detached.
                    if wasDetached {
                        let restoreErr = Shell.run("/usr/bin/hdiutil", ["attach", e.url.path])
                        if restoreErr != 0 {
                            self.lastError = "move failed: \(error.localizedDescription); restore also failed"
                        } else {
                            self.lastError = "move failed: \(error.localizedDescription); volume restored"
                        }
                    } else {
                        self.lastError = "move failed: \(error.localizedDescription)"
                    }
                    self.setBusy(e.url.path, false)
                    self.refresh()
                }
            }
        }
    }

    /// Remove a bundle's auto-mount registry entry after deletion.
    private func unregisterAutoMount(for path: String) {
        var reg = loadAutoMount()
        if reg.removeValue(forKey: path) != nil {
            saveAutoMount(reg)
        }
    }

    /// Migrate a bundle's auto-mount registry entry to a new path after a move.
    /// Only migrates an existing pin — never creates a new one silently.
    private func migrateAutoMount(from oldPath: String, to newPath: String) {
        var reg = loadAutoMount()
        if let mount = reg.removeValue(forKey: oldPath) {
            reg[newPath] = mount
            saveAutoMount(reg)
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
