// Mountie — main views: manager window, popover content, app entry point.

import SwiftUI
import AppKit

/// Manager window (AppKit-hosted, opened from the menu bar popover).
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

struct ManagerView: View {
    @ObservedObject var store = Store.shared
    @State private var showCreate = false
    @State private var showSettings = false
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .name

    enum SortOrder: String, CaseIterable {
        case name = "Name"
        case size = "Size"
        case state = "State"

        var icon: String {
            switch self {
            case .name: return "textformat.abc"
            case .size: return "internaldrive"
            case .state: return "circle.lefthalf.filled"
            }
        }
    }

    private var filteredEntries: [ImageEntry] {
        var result = store.entries
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        switch sortOrder {
        case .name:
            result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            result.sort { $0.usedGB > $1.usedGB }
        case .state:
            result.sort { ($0.isMounted ? 0 : 1, $0.name) < ($1.isMounted ? 0 : 1, $1.name) }
        }
        return result
    }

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
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(IconButtonStyle())
                    .help("Settings")
                Button { store.ejectAll() } label: { Label("Eject All", systemImage: "eject") }
                    .buttonStyle(PillButtonStyle(filled: false))
                    .disabled(!store.entries.contains { $0.isMounted })
                    .help("Eject all mounted volumes")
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
                // Search and sort controls
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                        TextField("Search volumes…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.card)
                    .cornerRadius(6)

                    Menu {
                        ForEach(SortOrder.allCases, id: \.self) { order in
                            Button {
                                sortOrder = order
                            } label: {
                                Label(order.rawValue, systemImage: order.icon)
                            }
                        }
                    } label: {
                        Label(sortOrder.rawValue, systemImage: sortOrder.icon)
                            .font(.system(size: 11))
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 100)
                }
                .padding(.horizontal, 20)

                ScrollView {
                    VStack(spacing: 10) {
                        if filteredEntries.isEmpty {
                            Text("No volumes match “\(searchText)”")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                                .padding(.vertical, 20)
                        } else {
                            ForEach(filteredEntries) { e in
                                ManagerRow(e: e)
                            }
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
        .sheet(isPresented: $showSettings) { SettingsSheet() }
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

struct PopoverContent: View {
    @ObservedObject var store = Store.shared
    @State private var showCreate = false
    @State private var showSettings = false
    @Environment(\.dismiss) private var dismiss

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
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(IconButtonStyle())
                    .help("Settings")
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
                    dismiss()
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
        .sheet(isPresented: $showSettings) { SettingsSheet() }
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
