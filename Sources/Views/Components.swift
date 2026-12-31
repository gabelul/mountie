// Mountie — view components (rows, sheets, menus)

import SwiftUI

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
                    Button("Verify integrity") { store.verifyIntegrity(e) }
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
                .onChange(of: text) { t in
                    let cleaned = t.replacingOccurrences(of: ",", with: ".")
                    if let v = Double(cleaned), v > 0 {
                        gb = min(maxGB, max(minGB, v))
                    }
                }
                .onChange(of: focused) { f in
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
    @State private var confirmResize = false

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
                    if entry.isMounted {
                        confirmResize = true
                    } else {
                        store.resize(entry, toGB: Int(gb))
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Int(gb) == Int(entry.limitGB ?? 0))
            }
        }
        .padding(16)
        .frame(width: 400)
        .alert("Eject " + entry.name + "?", isPresented: $confirmResize) {
            Button("Cancel", role: .cancel) { }
            Button("Resize", role: .destructive) {
                store.resize(entry, toGB: Int(gb))
                dismiss()
            }
        } message: {
            Text("Resizing a mounted volume ejects it first, then remounts it when done.")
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

/// Settings sheet: launch at login, auto-mount, notifications, folders, log.
struct SettingsSheet: View {
    @ObservedObject var store = Store.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.headline)

            // Launch at login
            Toggle("Launch Mountie at login", isOn: Binding(
                get: { store.launchAtLoginEnabled },
                set: { store.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)

            // Auto-mount
            Toggle("Auto-mount pinned volumes", isOn: Binding(
                get: { store.autoMountEnabled },
                set: { store.setAutoMountEnabled($0) }
            ))
            .toggleStyle(.checkbox)
            Text("Installs a background agent that mounts your pinned volumes when their drive connects.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // Notifications
            Toggle("Notify on failures", isOn: Binding(
                get: { store.notificationsEnabled },
                set: { store.notificationsEnabled = $0 }
            ))
            .toggleStyle(.checkbox)
            Text("Shows a notification when a mount, eject, or resize fails.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            // Scan folders
            VStack(alignment: .leading, spacing: 6) {
                Text("Scan folders").font(.subheadline).fontWeight(.medium)
                if store.folders.isEmpty {
                    Text("No folders configured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.folders, id: \.self) { folder in
                        HStack {
                            Text(URL(fileURLWithPath: folder).lastPathComponent)
                                .font(.system(size: 12))
                            Spacer()
                            Text(folder)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                store.removeFolder(folder)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("Add folder…") { store.chooseFolder() }
                    .font(.system(size: 12))
            }

            Divider()

            // Log and version
            HStack {
                Button("Open agent log") { store.openAgentLog() }
                    .font(.system(size: 12))
                Spacer()
                Text("Mountie \(store.appVersion)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
