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
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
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
    @State private var showOnboarding = false
    @State private var showEjectAllConfirm = false
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .name
    @State private var sidebarFilter: SidebarFilter = .all
    @State private var selectedLocation: String?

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

    enum SidebarFilter: String, CaseIterable {
        case all = "All Volumes"
        case mounted = "Mounted"
        case ejected = "Ejected"
        case pinned = "Pinned"

        var icon: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .mounted: return "externaldrive.fill.badge.checkmark"
            case .ejected: return "externaldrive"
            case .pinned: return "pin.fill"
            }
        }

        var count: (Store) -> Int {
            switch self {
            case .all: return { $0.entries.count }
            case .mounted: return { $0.entries.filter { $0.isMounted }.count }
            case .ejected: return { store in
                store.entries.filter { entry in
                    !entry.isMounted && !store.missing.contains(where: { missingPath in entry.url.path.hasPrefix(missingPath) })
                }.count
            }
            case .pinned: return { $0.autoMounted.count }
            }
        }
    }

    private var filteredEntries: [ImageEntry] {
        var result = store.entries
        // Apply sidebar filter
        switch sidebarFilter {
        case .all: break
        case .mounted: result = result.filter { $0.isMounted }
        case .ejected: result = result.filter { entry in
            !entry.isMounted && !store.missing.contains(where: { missingPath in entry.url.path.hasPrefix(missingPath) })
        }
        case .pinned: result = result.filter { store.autoMounted.contains($0.url.path) }
        }
        // Apply location filter (folder)
        if let loc = selectedLocation {
            result = result.filter { $0.url.path.hasPrefix(loc) }
        }
        // Apply search
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        // Apply sort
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
        HSplitView {
            // Sidebar
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack {
                    BrandMark(size: 28)
                    Text("Mountie")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.card)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        // Filters
                        SidebarSectionHeader(title: "Filters")
                        ForEach(SidebarFilter.allCases, id: \.self) { filter in
                            FilterChip(
                                title: filter.rawValue,
                                count: filter.count(store),
                                icon: filter.icon,
                                isSelected: sidebarFilter == filter
                            ) { sidebarFilter = filter }
                        }

                        // Locations (configured folders)
                        if store.hasFolders {
                            SidebarSectionHeader(title: "Locations")
                            ForEach(store.folders, id: \.self) { folder in
                                let folderName = URL(fileURLWithPath: folder).lastPathComponent
                                let folderCount = store.entries.filter { $0.url.path.hasPrefix(folder) }.count
                                let isSelected = selectedLocation == folder
                                let isMissing = store.missing.contains(folder)
                                FilterChip(
                                    title: folderName,
                                    count: folderCount,
                                    icon: "folder.fill",
                                    isSelected: isSelected,
                                    isDisabled: isMissing
                                ) {
                                    if !isMissing {
                                        selectedLocation = isSelected ? nil : folder
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .background(Theme.paper)

                Spacer()

                // Footer
                VStack(spacing: 6) {
                    if let err = store.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: NSColor(hex: 0xC0392B)))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                    }
                    HStack {
                        Label("Pin = mount at login", systemImage: "pin")
                            .font(.system(size: 10)).foregroundStyle(Theme.muted)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    HStack {
                        FoldersMenu()
                        Spacer()
                        Text("v\(store.appVersion)")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
                .background(Theme.card)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
            .frame(minWidth: 200, maxWidth: 240)
            .background(Theme.paper)

            // Main content
            VStack(alignment: .leading, spacing: 0) {
                // Toolbar
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sidebarFilter.rawValue)
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.ink)
                        Text(subtitle)
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(IconButtonStyle())
                        .help("Refresh")
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .buttonStyle(IconButtonStyle())
                        .help("Settings")
                    Button { showEjectAllConfirm = true } label: { Label("Eject All", systemImage: "eject") }
                        .buttonStyle(PillButtonStyle(filled: false, compact: true))
                        .disabled(!store.entries.contains { $0.isMounted })
                        .help("Eject all mounted volumes")
                        .confirmationDialog(
                            "Eject all mounted volumes?",
                            isPresented: $showEjectAllConfirm,
                            titleVisibility: .visible
                        ) {
                            let count = store.entries.filter { $0.isMounted }.count
                            Button("Eject \(count) volume\(count == 1 ? "" : "s")", role: .destructive) {
                                store.ejectAll()
                            }
                            Button("Cancel", role: .cancel) { }
                        } message: {
                            Text("This will eject \(store.entries.filter { $0.isMounted }.count) mounted volume\(store.entries.filter { $0.isMounted }.count == 1 ? "" : "s"). Open files may prevent some from ejecting.")
                        }
                    Button { showCreate = true } label: { Label("New volume", systemImage: "plus") }
                        .buttonStyle(PillButtonStyle(filled: true, compact: true))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Theme.card)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

                if !store.hasFolders {
                    VStack(spacing: 12) {
                        DriveBadge(state: .ejected, size: 64)
                        Text("Where do your sparsebundles live?")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.ink)
                        Text("Pick a folder or an external drive. Mountie looks two levels down for .sparsebundle images.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        Button("Add folder…") { store.chooseFolder() }
                            .buttonStyle(PillButtonStyle(filled: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.paper)
                } else if !store.scanned {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.paper)
                } else if store.entries.isEmpty {
                    VStack(spacing: 16) {
                        DriveBadge(state: store.missing.isEmpty ? .ejected : .offline, size: 64)
                        Text(store.missing.isEmpty ? "No sparsebundles here yet" : "Drive not connected")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.ink)
                        Text(store.missing.isEmpty
                             ? "Create one with New volume, or add the folder that already has them."
                             : "Plug in the drive containing your sparsebundles. Mountie will mount it and show your volumes automatically.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                        if store.missing.isEmpty {
                            Button("New volume") { showCreate = true }
                                .buttonStyle(PillButtonStyle(filled: true))
                        } else {
                            Button("Refresh") { store.refresh() }
                                .buttonStyle(PillButtonStyle(filled: false))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.paper)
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
                    .padding(.vertical, 10)
                    .background(Theme.paper)

                    ScrollView {
                        VStack(spacing: 10) {
                            if filteredEntries.isEmpty {
                                VStack(spacing: 12) {
                                    Image(systemName: searchText.isEmpty ? "tray" : "magnifyingglass")
                                        .font(.system(size: 28))
                                        .foregroundStyle(Theme.muted)
                                    Text(searchText.isEmpty ? "No volumes in this view" : "No volumes match \"\(searchText)\"")
                                        .font(.system(size: 13, weight: .medium, design: .rounded))
                                        .foregroundStyle(Theme.ink)
                                    if !searchText.isEmpty {
                                        Button("Clear search") { searchText = "" }
                                            .buttonStyle(PillButtonStyle(filled: false, compact: true))
                                    } else if sidebarFilter != .all {
                                        Button("Show all volumes") { sidebarFilter = .all }
                                            .buttonStyle(PillButtonStyle(filled: false, compact: true))
                                    }
                                }
                                .padding(.vertical, 30)
                            } else {
                                ForEach(filteredEntries) { e in
                                    ManagerRow(e: e)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .padding(.bottom, 20)
                    }
                    .background(Theme.paper)
                }
            }
            .frame(minWidth: 500)
            .background(Theme.paper)
        }
        .frame(minWidth: 800, minHeight: 520)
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
        .sheet(isPresented: $showOnboarding) { OnboardingView() }
        .onAppear {
            if !store.onboardingComplete && !store.hasFolders {
                showOnboarding = true
            }
        }
    }
}

struct PopoverContent: View {
    @ObservedObject var store = Store.shared
    @State private var showCreate = false
    @State private var showSettings = false
    @State private var showOnboarding = false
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
                Text("v\(store.appVersion)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(12)
        .frame(width: 380)
        .background(Theme.paper)
        .tint(Theme.terracotta)
        .sheet(isPresented: $showCreate) { CreateSheet() }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .sheet(isPresented: $showOnboarding) { OnboardingView() }
        .onAppear {
            if !store.onboardingComplete && !store.hasFolders {
                showOnboarding = true
            }
        }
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