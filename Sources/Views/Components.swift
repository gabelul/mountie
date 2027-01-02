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

    private var pathText: String {
        let path = e.url.path
        if path.count <= 40 { return path }
        let prefix = path.prefix(16)
        let suffix = path.suffix(20)
        return "\(prefix)…\(suffix)"
    }

    var body: some View {
        HStack(spacing: 10) {
            DriveBadge(state: driveState, size: 34)
                .accessibilityLabel("\(e.name), \(e.isMounted ? "Mounted" : "Ejected")")
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                UsageBar(used: e.usedGB, limit: e.limitGB)
                HStack(spacing: 6) {
                    Text(e.usedGB.formatted(.number.precision(.fractionLength(1)).grouping(.never)))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                    if let limit = e.limitGB {
                        Text("of")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.muted)
                        Text(limit.formatted(.number.precision(.fractionLength(0)).grouping(.never)))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                        Text("GB")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.muted)
                    } else {
                        Text("GB")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.muted)
                    }
                    if e.isMounted {
                        Text("•")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.muted)
                        Text(e.mountPoint ?? "")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("• not mounted")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Text(pathText)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(e.url.path)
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

    private var pathText: String {
        let path = e.url.path
        if path.count <= 48 { return path }
        let prefix = path.prefix(20)
        let suffix = path.suffix(24)
        return "\(prefix)…\(suffix)"
    }

    var body: some View {
        HStack(spacing: 14) {
            DriveBadge(state: driveState)
                .accessibilityLabel("\(e.name), \(e.isMounted ? "Mounted" : "Ejected")")
            VStack(alignment: .leading, spacing: 5) {
                Text(e.name)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                UsageBar(used: e.usedGB, limit: e.limitGB)
                HStack(spacing: 8) {
                    Text(e.usedGB.formatted(.number.precision(.fractionLength(1)).grouping(.never)))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                    if let limit = e.limitGB {
                        Text("of")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                        Text(limit.formatted(.number.precision(.fractionLength(0)).grouping(.never)))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                        Text("GB")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    } else {
                        Text("GB")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    if e.isMounted {
                        Text("•")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                        Text(e.mountPoint ?? "")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("• not mounted")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Text(pathText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(e.url.path)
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
                        VStack(spacing: 12) {
                            SettingRow(
                                icon: "doc.text",
                                iconColor: Theme.muted,
                                title: "Open agent log",
                                subtitle: "View the auto-mount agent log in Console."
                            ) {
                                Button("Open") { store.openAgentLog() }
                                    .buttonStyle(PillButtonStyle(filled: false, compact: true, width: 80))
                            }

                            SettingRow(
                                icon: "arrow.clockwise.circle",
                                iconColor: Theme.terracotta,
                                title: "Show onboarding",
                                subtitle: "Re-run the first-time setup guide."
                            ) {
                                Button("Show") { store.showOnboarding() }
                                    .buttonStyle(PillButtonStyle(filled: false, compact: true, width: 80))
                            }

                            HStack {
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

/// First-run onboarding: Choose drive → Create/find workspace → Open in Finder.
struct OnboardingView: View {
    @ObservedObject var store = Store.shared
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var selectedDrive: URL?
    @State private var workspaceName = ""
    @State private var workspaceSizeGB = 32.0
    @State private var existingBundles: [URL] = []
    @State private var showExisting = false
    @State private var isCreating = false
    @State private var creatingMessage = ""
    @State private var createdBundlePath = ""
    @State private var selectedExistingBundlePath = ""
    @State private var finishMessage = ""
    @State private var mountPointPath = ""

    var body: some View {
        VStack(spacing: 0) {
            // Progress indicator
            HStack(spacing: 8) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(i <= step ? Theme.terracotta : Theme.track)
                        .frame(width: 10, height: 10)
                    if i < 2 {
                        Rectangle()
                            .fill(i < step ? Theme.terracotta : Theme.track)
                            .frame(height: 2)
                    }
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 24)

            // Content
            Group {
                switch step {
                case 0: chooseDriveStep
                case 1: createWorkspaceStep
                case 2: finishStep
                default: chooseDriveStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: step)

            // Navigation
            HStack {
                if step > 0 {
                    Button("Back") { step -= 1 }
                        .buttonStyle(PillButtonStyle(filled: false, compact: true))
                } else {
                    Button("Skip") { completeOnboarding() }
                        .buttonStyle(PillButtonStyle(filled: false, compact: true))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                if step < 2 {
                    Button(step == 1 ? "Create workspace" : "Continue") { nextStep() }
                        .buttonStyle(PillButtonStyle(filled: true))
                        .disabled(!canProceed)
                } else {
                    Button("Start using Mountie") { completeOnboarding() }
                        .buttonStyle(PillButtonStyle(filled: true))
                }
            }
            .padding(20)
        }
        .frame(width: 500, height: 420)
        .background(Theme.paper)
        .onAppear { scanForExistingBundles() }
    }

    private var chooseDriveStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where do your volumes live?")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text("Pick an external drive or folder. Mountie will create a Mac-compatible workspace (sparsebundle) on it, so your files work reliably on macOS without reformatting the drive.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            DriveBadge(state: .ejected, size: 80)
                .padding(.vertical, 8)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(driveCandidates(), id: \.path) { url in
                    Button { 
                        selectedDrive = url
                        scanForExistingBundles()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selectedDrive == url ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(selectedDrive == url ? Theme.terracotta : Theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.lastPathComponent)
                                    .font(.system(size: 14, weight: .medium, design: .rounded))
                                    .foregroundStyle(Theme.ink)
                                Text(url.path)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selectedDrive == url ? Theme.terracotta.opacity(0.1) : Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(selectedDrive == url ? Theme.terracotta : Theme.line, lineWidth: selectedDrive == url ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
                if driveCandidates().isEmpty {
                    Text("No external drives found. Connect a drive and click Refresh.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .padding(.vertical, 8)
                    Button("Refresh") { }
                        .buttonStyle(PillButtonStyle(filled: false, compact: true))
                }
                Button("Choose another folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Use this folder"
                    panel.message = "Pick a folder on any drive for your workspace."
                    if panel.runModal() == .OK, let url = panel.url {
                        selectedDrive = url
                        scanForExistingBundles()
                    }
                }
                .buttonStyle(PillButtonStyle(filled: false, compact: true))
                .padding(.top, 8)
            }
        }
        .padding(20)
    }

    private var createWorkspaceStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create your workspace")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text("A workspace is a sparsebundle disk image that lives on your drive. It gives you a Mac-native APFS volume with reliable eject, encryption, and auto-mount — without reformatting the drive.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            if isCreating {
                ProgressView()
                    .padding(.vertical, 20)
                Text(creatingMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else if !existingBundles.isEmpty {
                Toggle("Use existing sparsebundle", isOn: $showExisting)
                    .toggleStyle(.switch)
                    .tint(Theme.terracotta)

                if showExisting {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(existingBundles, id: \.path) { bundle in
                            Button {
                                selectedExistingBundlePath = bundle.path
                            } label: {
                                HStack {
                                    Image(systemName: selectedExistingBundlePath == bundle.path ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedExistingBundlePath == bundle.path ? Theme.terracotta : Theme.muted)
                                    Text(bundle.lastPathComponent)
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.ink)
                                    Spacer()
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(selectedExistingBundlePath == bundle.path ? Theme.terracotta : Theme.line, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if selectedExistingBundlePath.isEmpty && !existingBundles.isEmpty {
                        Text("Select a sparsebundle to use")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Workspace name (e.g. Work, Media, Backups)", text: $workspaceName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 14))

                        HStack {
                            Text("Size limit").font(.system(size: 13)).foregroundStyle(Theme.muted)
                            GigPicker(gb: $workspaceSizeGB, minGB: 8, maxGB: 512)
                        }
                        Text("Sparse: space is only used as you fill it. The limit is just a ceiling.")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Workspace name (e.g. Work, Media, Backups)", text: $workspaceName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 14))

                    HStack {
                        Text("Size limit").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        GigPicker(gb: $workspaceSizeGB, minGB: 8, maxGB: 512)
                    }
                    Text("Sparse: space is only used as you fill it. The limit is just a ceiling.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(20)
    }

    private var finishStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48, weight: .medium))
                .foregroundStyle(Theme.sage)
            Text("You're all set!")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text(finishMessage)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            if let drive = selectedDrive {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        DriveBadge(state: .ejected, size: 32)
                        Text(drive.lastPathComponent)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                    }
                    if !createdBundlePath.isEmpty {
                        Text("Workspace: \(URL(fileURLWithPath: createdBundlePath).lastPathComponent)")
                            .font(.caption).foregroundStyle(Theme.muted)
                    } else if !selectedExistingBundlePath.isEmpty {
                        Text("Using existing sparsebundle")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            }

            if !mountPointPath.isEmpty {
                Button("Open in Finder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: mountPointPath))
                }
                .buttonStyle(PillButtonStyle(filled: true, compact: true))
                .padding(.top, 8)
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("Auto-mount on connect", systemImage: "externaldrive.badge.timemachine")
                Label("Safe eject from menu bar", systemImage: "eject")
                Label("Resize anytime", systemImage: "arrow.up.left.and.arrow.down.right")
                Label("Verify integrity", systemImage: "checkmark.shield")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.muted)
        }
        .padding(20)
    }

    private func driveCandidates() -> [URL] {
        let keys: [URLResourceKey] = [
            .volumeIsInternalKey,
            .volumeIsLocalKey,
            .volumeIsReadOnlyKey
        ]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        return volumes.filter { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return values.volumeIsInternal == false
                && values.volumeIsLocal == true
                && values.volumeIsReadOnly == false
        }
    }

    private func scanForExistingBundles() {
        guard let drive = selectedDrive else { return }
        existingBundles = []
        selectedExistingBundlePath = ""
        
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var bundles: [URL] = []
            if let enumerator = fm.enumerator(at: drive, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for case let url as URL in enumerator {
                    if url.pathExtension == "sparsebundle" {
                        bundles.append(url)
                    }
                }
            }
            DispatchQueue.main.async {
                self.existingBundles = bundles
                if bundles.count == 1 {
                    self.selectedExistingBundlePath = bundles[0].path
                    self.showExisting = true
                }
            }
        }
    }

    private var canProceed: Bool {
        switch step {
        case 0: return selectedDrive != nil
        case 1:
            if showExisting {
                return !selectedExistingBundlePath.isEmpty
            } else {
                return !workspaceName.trimmingCharacters(in: .whitespaces).isEmpty
            }
        default: return true
        }
    }

    private func nextStep() {
        if step == 1 {
            createOrSelectWorkspace()
        } else if step < 2 {
            step += 1
        }
    }

    private func createOrSelectWorkspace() {
        guard selectedDrive != nil else { return }
        
        if showExisting, !selectedExistingBundlePath.isEmpty {
            // Use existing bundle
            createdBundlePath = selectedExistingBundlePath
            registerAndMount(selectedExistingBundlePath)
        } else {
            // Create new bundle
            isCreating = true
            creatingMessage = "Creating \(workspaceName).sparsebundle…"
            
            DispatchQueue.global(qos: .userInitiated).async {
                let path = Store.shared.create(name: self.workspaceName, gb: Int(self.workspaceSizeGB), destination: self.selectedDrive)
                DispatchQueue.main.async {
                    self.isCreating = false
                    if let createdPath = path, !createdPath.isEmpty {
                        self.createdBundlePath = createdPath
                        self.registerAndMount(createdPath)
                    } else {
                        self.creatingMessage = Store.shared.lastError ?? "Creation failed"
                    }
                }
            }
        }
    }

    private func registerAndMount(_ bundlePath: String) {
        creatingMessage = "Registering folder and mounting…"
        
        DispatchQueue.global(qos: .userInitiated).async {
            // Register the parent folder
            let bundleURL = URL(fileURLWithPath: bundlePath)
            let parentFolder = bundleURL.deletingLastPathComponent()
            
            DispatchQueue.main.async {
                Store.shared.addFolder(parentFolder)
            }
            
            // Mount the bundle
            Store.shared.mountByPath(bundleURL)
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let mp = Store.shared.entries.first(where: { $0.url.path == bundlePath })?.mountPoint
                self.mountPointPath = mp ?? ""
                self.finishMessage = !self.mountPointPath.isEmpty
                    ? "Your workspace is ready and mounted."
                    : "Workspace created but could not mount automatically. You can mount it from the menu bar."
                self.step = 2
            }
        }
    }

    private func completeOnboarding() {
        store.onboardingComplete = true
        dismiss()
    }
}
