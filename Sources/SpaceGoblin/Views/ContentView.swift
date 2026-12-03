import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var model = WindowModel()
    @State private var dropTargeted = false
    @Environment(\.openWindow) private var openWindow
    private var prefs = Preferences.shared

    var body: some View {
        ZStack {
            switch model.screen {
            case .home: HomeView(model: model)
            case .treemap: TreemapScreen(model: model)
            }
        }
        .toolbar { toolbarContent }
        .toolbar(removing: .title)
        .navigationTitle(model.title)
        .focusedSceneValue(\.windowModel, model)
        .background(WindowHook())
        .onAppear { WindowTabs.openWindow = openWindow }
        .onChange(of: prefs.filter) { model.applyFilters() }
        .onChange(of: PendingScans.shared.paths, initial: true) {
            if let next = PendingScans.shared.take() { model.open(path: next.path, restoreFocusPath: next.focus) }
        }
        .overlay(alignment: .bottomLeading) {
            // On the treemap screen the version sits at the end of the status bar instead.
            if model.screen != .treemap { VersionLabel().padding(.horizontal, 12).padding(.vertical, 8) }
        }
        .overlay(alignment: .bottom) { ToastView(toast: model.toast) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .padding(8)
                    .overlay(Label("Drop to Scan", systemImage: "arrow.down.doc").font(.title2.bold()).padding(14)
                        .background(.regularMaterial, in: Capsule()))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.hasDirectoryPath || isDirectory($0) }) else { return false }
            model.open(path: url.path)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Home has no toolbar buttons: its own big New Scan button (and ⌘O) covers scanning.
        if model.screen == .treemap {
            ToolbarItem(placement: .navigation) {
                Button { model.goHome() } label: { Label("Home", systemImage: "house") }
                    .help("Back to the Home screen")
            }
            ToolbarItem(placement: .navigation) {
                Button { model.zoomOut() } label: { Label("Zoom Out", systemImage: "chevron.backward") }
                    .help("Zoom out to the enclosing folder (Esc)")
                    .disabled(!model.canZoomOut)
            }
            ToolbarItem(placement: .navigation) {
                BreadcrumbBar(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                OptionsMenu(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                IgnoreMenu()
            }
            ToolbarItem(placement: .primaryAction) {
                Button { prefs.showList.toggle() } label: { Label("List", systemImage: "sidebar.right") }
                    .help(prefs.showList ? "Hide the list of items (⌥⌘L)" : "Show the items in this folder as a list (⌥⌘L)")
            }
        }
    }
}

/// The app version (from Info.plist), shown small and faint in a corner of every screen.
/// The build number is left to the About window.
struct VersionLabel: View {
    static let text: String = {
        "v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
    }()

    var body: some View {
        Text(Self.text)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .help("Space Goblin \(Self.text)")
    }
}

struct ToastView: View {
    let toast: Toast?

    var body: some View {
        if let toast {
            HStack(spacing: 8) {
                if toast.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: toast.systemImage)
                }
                Text(toast.message).lineLimit(1)
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .padding(.bottom, 44)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .allowsHitTesting(false)
        }
    }
}

struct SettingsView: View {
    @Bindable private var prefs = Preferences.shared

    var body: some View {
        Form {
            Section("Treemap") {
                Picker("Color by", selection: $prefs.colorMode) {
                    ForEach(ColorMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("While scanning, show", selection: $prefs.scanDisplay) {
                    ForEach(ScanDisplay.allCases) { Text($0.title).tag($0) }
                }
                Picker("Live map updates", selection: $prefs.liveUpdates) {
                    Text("Fast (several times a second)").tag(LiveUpdates.fast)
                    Text("Calm (about once a second)").tag(LiveUpdates.calm)
                }
                Toggle("Show info when hovering", isOn: $prefs.showHoverInfo)
                Toggle("Animate zooming", isOn: $prefs.animateZoom)
            }
            Section("Hide") {
                Toggle("Free space", isOn: $prefs.hideFreeSpace)
                Toggle("Unreadable & system space (disk scans)", isOn: $prefs.hideUnaccounted)
                Toggle("Still-scanning space (while a disk scan runs)", isOn: $prefs.hideUnscanned)
                Toggle("Hidden files", isOn: $prefs.hideHidden)
                Toggle("Restricted files (owned by other users)", isOn: $prefs.hideRestricted)
                if prefs.ignoredPaths.isEmpty {
                    Text("Nothing hidden. Right-click an item in the treemap and choose Hide.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(prefs.ignoredPaths, id: \.self) { path in
                        HStack {
                            Text(Fmt.abbreviate(path)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { prefs.unignore(path) }
                        }
                    }
                    Button("Unhide All") { prefs.clearIgnored() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
