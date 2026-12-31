// Mountie — view components (rows, sheets, menus)

import SwiftUI

/// Compact row for the menu bar popover.
struct PopoverRow: View {
    @ObservedObject var store = Store.shared
    let e: ImageEntry

    private var driveState: DriveBadge.State {
        if e.isMounted { return .mounted }
        if store.missing.contains(where: { e.url.path.hasPrefix($0) }) { return .offline }
        return .ejected
    }

    var body: some View {
        HStack(spacing: 10) {
            DriveBadge(state: driveState, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(e.name).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    StatusBadge(state: e.isMounted ? .mounted : .ejected, compact: true)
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

    private var driveState: DriveBadge.State {
        if e.isMounted { return .mounted }
        if store.missing.contains(where: { e.url.path.hasPrefix($0) }) { return .offline }
        return .ejected
    }

    var body: some View {
        HStack(spacing: 14) {
            DriveBadge(state: driveState)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(e.name).font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    StatusBadge(state: e.isMounted ? .mounted : .ejected)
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
/// Custom toggle matching the app's terracotta/sage aesthetic.
/// Native macOS switch toggle with themed tint.
struct ThemedSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label
        }
        .toggleStyle(.switch)
        .tint(Theme.terracotta)
        .labelsHidden()
    }
}

/// Small card container used in Settings.
struct SettingsCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

struct SettingsSheet: View {
    @ObservedObject var store = Store.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                BrandMark(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mountie").font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink)
                    Text("Settings").font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            .padding(.bottom, 4)

            // Content with scrolling
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // General section
                    SettingsCard {
                        VStack(spacing: 12) {
                            SettingRow(
                                icon: "gear",
                                iconColor: Theme.terracotta,
                                title: "Launch at login",
                                subtitle: "Start Mountie automatically when you log in."
                            ) {
                                Toggle(isOn: Binding(
                                    get: { store.launchAtLoginEnabled },
                                    set: { store.setLaunchAtLogin($0) }
                                )) {
                                    Text("Launch at login").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Theme.ink)
                                }
                                .toggleStyle(ThemedSwitchToggleStyle())
                            }

                            Divider().padding(.leading, 44)

                            SettingRow(
                                icon: "externaldrive.badge.timemachine",
                                iconColor: Theme.sage,
                                title: "Auto-mount pinned volumes",
                                subtitle: "Mount pinned bundles when their drive connects via a background agent."
                            ) {
                                Toggle(isOn: Binding(
                                    get: { store.autoMountEnabled },
                                    set: { store.setAutoMountEnabled($0) }
                                )) {
                                    Text("Auto-mount pinned volumes").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Theme.ink)
                                }
                                .toggleStyle(ThemedSwitchToggleStyle())
                            }

                            Divider().padding(.leading, 44)

                            SettingRow(
                                icon: "bell",
                                iconColor: Theme.terracotta,
                                title: "Notify on failures",
                                subtitle: "Show a notification when a mount, eject, or resize fails."
                            ) {
                                Toggle(isOn: Binding(
                                    get: { store.notificationsEnabled },
                                    set: { store.notificationsEnabled = $0 }
                                )) {
                                    Text("Notify on failures").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Theme.ink)
                                }
                                .toggleStyle(ThemedSwitchToggleStyle())
                            }
                        }
                    }

                    // Folders section
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "folder").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.terracotta)
                                Text("Scan folders").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                                Spacer()
                                Button("Add…") { store.chooseFolder() }.font(.system(size: 12)).foregroundStyle(Theme.terracotta)
                            }

                            if store.folders.isEmpty {
                                Text("No folders configured. Click Add… to pick one.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.muted)
                                    .padding(.vertical, 4)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(store.folders, id: \.self) { folder in
                                        HStack(spacing: 10) {
                                            Image(systemName: "folder.fill")
                                                .font(.system(size: 13))
                                                .foregroundStyle(Theme.muted)
                                                .frame(width: 24)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(URL(fileURLWithPath: folder).lastPathComponent)
                                                    .font(.system(size: 13)).foregroundStyle(Theme.ink)
                                                Text(folder)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(Theme.muted)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                            Spacer()
                                            Button { store.removeFolder(folder) } label: {
                                                Image(systemName: "minus.circle.fill")
                                                    .font(.system(size: 16))
                                                    .foregroundStyle(Theme.muted)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.vertical, 6)
                                        .padding(.leading, 4)
                                        if folder != store.folders.last {
                                            Divider().padding(.leading, 44)
                                        }
                                    }
                                }
                                .frame(maxHeight: 200) // scrollable if many
                            }
                        }
                    }

                    // About / Log section
                    SettingsCard {
                        HStack {
                            SettingRow(
                                icon: "doc.text",
                                iconColor: Theme.muted,
                                title: "Open agent log",
                                subtitle: "View the auto-mount agent log in Console."
                            ) {
                                Button("Open") { store.openAgentLog() }
                                    .buttonStyle(PillButtonStyle(filled: false, compact: true, width: 80))
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text("Mountie \(store.appVersion)")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(Theme.ink)
                                Text("Built by Gabi @ Booplex")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(maxHeight: 480)

            // Footer with Done button
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButtonStyle(filled: true))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 460)
        .background(Theme.paper)
    }
}

/// Helper row: icon + title/subtitle on left, control on right.
struct SettingRow<Control: View>: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String
    let control: Control

    init(icon: String, iconColor: Color, title: String, subtitle: String, @ViewBuilder control: () -> Control) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconColor.opacity(0.15))
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Theme.ink)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer()
            control
        }
    }
}
