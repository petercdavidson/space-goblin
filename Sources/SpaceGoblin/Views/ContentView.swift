import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var model = WindowModel()
    @State private var dropTargeted = false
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
        switch model.screen {
        case .treemap:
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
        case .home:
            ToolbarItem(placement: .primaryAction) {
                Button { model.chooseFolderToScan() } label: { Label("Scan Folder…", systemImage: "folder.badge.plus") }
                    .help("Choose a disk or folder to scan")
            }
        }
    }
}

/// The app version (from Info.plist), shown small and faint in a corner of every screen.
struct VersionLabel: View {
    static let text: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String
        return "v\(short)" + (build.map { " (\($0))" } ?? "")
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
                Toggle("Show info when hovering", isOn: $prefs.showHoverInfo)
                Toggle("Animate zooming", isOn: $prefs.animateZoom)
            }
            Section("Ignore") {
                Toggle("Free space", isOn: $prefs.hideFreeSpace)
                Toggle("Unreadable & system space (disk scans)", isOn: $prefs.hideUnaccounted)
                Toggle("Still-scanning space (while a disk scan runs)", isOn: $prefs.hideUnscanned)
                Toggle("Hidden files", isOn: $prefs.hideHidden)
                Toggle("Restricted files (owned by other users)", isOn: $prefs.hideRestricted)
                if prefs.ignoredPaths.isEmpty {
                    Text("No ignored items. Right-click an item in the treemap and choose Ignore.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(prefs.ignoredPaths, id: \.self) { path in
                        HStack {
                            Text(Fmt.abbreviate(path)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { prefs.unignore(path) }
                        }
                    }
                    Button("Clear List") { prefs.clearIgnored() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
