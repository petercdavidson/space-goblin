import AppKit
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
        .onChange(of: prefs.filter(for: model.session?.path ?? "")) { model.applyFilters() }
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

    private var rescanHelp: String {
        if model.isScanning { return "Start this scan over (⌘R)" }
        if let f = model.rescanTarget { return "Rescan “\(f.displayName)” (⌘R)" }
        return "Rescan “\(model.root.map(Fmt.place) ?? "")” (⌘R)"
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
                    .toolbarContextMenu {
                        guard model.canZoomOut else { return [] }
                        return [ClosureMenuItem("Zoom Out") { model.zoomOut() },
                                ClosureMenuItem("Go to Top") { if let r = model.root { model.navigate(to: r) } }]
                    }
            }
            ToolbarItem(placement: .navigation) {
                BreadcrumbBar(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                OptionsMenu(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                IgnoreMenu(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.rescanCurrent() } label: {
                    Label(model.isScanning ? "Restart Scan" : "Rescan", systemImage: "arrow.clockwise")
                }
                .help(rescanHelp)
                .disabled(model.session == nil)
                .toolbarContextMenu {
                    var items = [ClosureMenuItem(model.isScanning ? "Restart Scan" : "Rescan") { model.rescanCurrent() }]
                    if model.rescanTarget != nil { items.append(ClosureMenuItem("Rescan Everything") { model.rescanAll() }) }
                    return items
                }
            }
            // Rescan and List each get their own button shape instead of sharing one.
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { prefs.showList.toggle() } label: { Label("List", systemImage: "sidebar.right") }
                    .help(prefs.showList ? "Hide the list of items (⌥⌘L)" : "Show the items in this folder as a list (⌥⌘L)")
                    .toolbarContextMenu {
                        [ClosureMenuItem(prefs.showList ? "Hide List" : "Show List") { prefs.showList.toggle() }]
                    }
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

/// Settings is split into tabs so the window isn't so tall.
enum SettingsTab: String {
    case general, appearance, fileTypes, hide

    /// Opens Settings on this tab next time (call just before a SettingsLink opens it).
    static func select(_ tab: SettingsTab) {
        UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
    }
}

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            AppearanceSettings()
                .tabItem { Label("Map Appearance", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.appearance)
            FileTypeSettings()
                .tabItem { Label("File Types", systemImage: "paintpalette") }
                .tag(SettingsTab.fileTypes)
            HideSettings()
                .tabItem { Label("Hide/Show", systemImage: "eye.slash") }
                .tag(SettingsTab.hide)
        }
        .frame(width: 560)
    }
}

private struct GeneralSettings: View {
    @Bindable private var prefs = Preferences.shared
    @State private var hasFullDiskAccess = Permissions.hasFullDiskAccess()

    var body: some View {
        Form {
            Section {
                Picker("Size boxes by", selection: $prefs.sizeBy) {
                    ForEach(SizeBy.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show online-only files at full size", isOn: $prefs.fullSizeOnlineOnly)
                Picker("Draw online-only items", selection: $prefs.onlineLook) {
                    ForEach(OnlineOnlyLook.allCases) { Text($0.title).tag($0) }
                }
                Picker("Color by", selection: $prefs.colorMode) {
                    ForEach(ColorMode.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
Text("Number of Files sizes each box by how many files are inside it, instead of how much space they take. Online-only files (in Dropbox, iCloud Drive and the like, not downloaded) take no space on this Mac; showing them at full size draws them (and folders holding nothing else) at the size they’d take if downloaded. Online-only items on the map (with either setting) are drawn hatched or with a dotted outline. A disk scan’s progress still goes by space on disk.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("While Scanning") {
                Picker("Show", selection: $prefs.scanDisplay) {
                    ForEach(ScanDisplay.allCases) { Text($0.title).tag($0) }
                }
                Picker("Live map updates", selection: $prefs.liveUpdates) {
                    Text("Fast (several times a second)").tag(LiveUpdates.fast)
                    Text("Calm (about once a second)").tag(LiveUpdates.calm)
                }
            }
            Section {
                Picker("Zoom and hide animations", selection: $prefs.animationSpeed) {
                    ForEach(AnimationSpeed.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Behavior")
            } footer: {
                Text("When something is hidden, it goes away first and then the other boxes close the gap; when something is shown again, the boxes make room first and then it appears. Hold Shift as an animation starts to see it in slow motion.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Full Disk Access") {
                    HStack(spacing: 8) {
                        Text(hasFullDiskAccess ? "On" : "Off").foregroundStyle(hasFullDiskAccess ? Color.secondary : Color.orange)
                        Button("Open Privacy Settings…") { Permissions.openFullDiskAccessSettings() }
                    }
                }
            } footer: {
                Text("Without Full Disk Access, macOS keeps some folders (Mail, Safari, other apps’ data) closed and their space isn’t counted. Relaunch Space Goblin after turning it on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasFullDiskAccess = Permissions.hasFullDiskAccess()
        }
    }
}

private struct AppearanceSettings: View {
    @Bindable private var prefs = Preferences.shared

    private var isDefault: Bool {
        var s = prefs.style
        s.sizeBy = .space
        s.fullSizeOnlineOnly = false
        s.fileTypes = .standard
        return s == TreemapStyle()
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show file names", isOn: $prefs.showFileNames)
                Picker("Show folder names", selection: $prefs.folderNameDepth) {
                    ForEach(FolderNameDepth.choices, id: \.self) { Text(FolderNameDepth.title($0)).tag($0) }
                }
                Toggle("Combine nested folders (a/b/c)", isOn: $prefs.combineChains)
                Toggle("Show packages as files (.app, .photoslibrary…)", isOn: $prefs.packagesAsFiles)
                AppearanceSlider(title: "Text size", value: $prefs.textScale, range: 0.7...1.6, step: 0.1,
                                 format: { "\(Int(($0 * 100).rounded()))%" })
                    .disabled(!prefs.showFileNames && prefs.folderNameDepth < 0)
            } header: {
                Text("Text")
            } footer: {
                Text("Turning folder names off, or off below a level, also removes their name strips, which leaves room for more boxes. File names includes sizes and the labels on blocks like free space.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Spacing", selection: $prefs.spacing) {
                    ForEach(SpacingPreset.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Cozy leaves room around and inside every box. Compact packs them tight, with a thin line between the top-level folders, so more fits.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Reset Appearance") { prefs.resetAppearance() }
                    .disabled(isDefault)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Edit the categories Color By File Type uses: names, colors and extensions.
private struct FileTypeSettings: View {
    @Bindable private var prefs = Preferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("With Color by File Type, each file takes the color of the first category below that lists its extension; files in no category are Other. Folders are gray. Files inside a package (like an .app) whose extension is listed take the package’s color, so everything in an app counts as Apps.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($prefs.fileTypes.categories) { $cat in
                    FileTypeRow(category: $cat, onChange: rebuild) {
                        prefs.fileTypes.categories.removeAll { $0.id == cat.id }
                        rebuild()
                    }
                }
                .onMove { from, to in
                    prefs.fileTypes.categories.move(fromOffsets: from, toOffset: to)
                    rebuild()
                }
                HStack(spacing: 10) {
                    ColorPicker("", selection: Binding(
                        get: { (RGB(hex: prefs.fileTypes.otherHex) ?? FileTypes.defaultOther).color },
                        set: { prefs.fileTypes.otherHex = RGB($0).hex }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    Text("Other").fontWeight(.medium)
                    Text("Every extension not listed above").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 3)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(height: 400)
            HStack {
                Button {
                    prefs.fileTypes.categories.append(FileTypeCategory(name: "New Category", hex: Palette.base(prefs.fileTypes.categories.count).hex, extensions: []))
                    rebuild()
                } label: { Label("Add Category", systemImage: "plus") }
                Spacer()
                Text("Drag to reorder").font(.caption).foregroundStyle(.tertiary)
                Button("Reset to Defaults") { prefs.fileTypes = .standard }
                    .disabled(prefs.fileTypes == .standard)
            }
        }
        .padding(20)
    }

    private func rebuild() { prefs.fileTypes.rebuildLookup() }
}

private struct FileTypeRow: View {
    @Binding var category: FileTypeCategory
    let onChange: () -> Void
    let onDelete: () -> Void
    @State private var extText = ""
    @FocusState private var editingExts: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ColorPicker("", selection: Binding(
                get: { category.rgb.color },
                set: { category.hex = RGB($0).hex }
            ), supportsOpacity: false)
            .labelsHidden()
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $category.name)
                    .textFieldStyle(.plain)
                    .fontWeight(.medium)
                TextField("Extensions, like jpg png heic", text: $extText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...4)
                    .focused($editingExts)
                    .onSubmit(commit)
            }
            Button(action: onDelete) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove this category (its files become Other)")
        }
        .padding(.vertical, 3)
        .onAppear { extText = category.extensions.joined(separator: " ") }
        .onChange(of: editingExts) { if !editingExts { commit() } }
    }

    private func commit() {
        let exts = FileTypes.parseExtensions(extText)
        extText = exts.joined(separator: " ")
        guard exts != category.extensions else { return }
        category.extensions = exts
        onChange()
    }
}

/// The hide rules new scans start with. Each scan keeps its own, changed from the Hide/Show menu
/// (the eye in the toolbar), along with the items hidden in it.
private struct HideSettings: View {
    @Bindable private var prefs = Preferences.shared

    var body: some View {
        Form {
            Section {
                eye("Free space", $prefs.hideFreeSpace)
                eye("Unreadable & system space (disk scans)", $prefs.hideUnaccounted)
                eye("Still-scanning space (while a disk scan runs)", $prefs.hideUnscanned)
                eye("Hidden files", $prefs.hideHidden)
                eye("Restricted files (owned by other users or the system)", $prefs.hideRestricted)
            } header: {
                Text("Hide/Show in New Scans")
            } footer: {
                Text("An eye means it’s shown and a slashed eye means it’s hidden; click to switch. These are where new scans start. Scans that are already open or saved keep their own settings: change those, and unhide items you’ve hidden, from the Hide/Show menu (the eye) in the scan’s toolbar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A row with an eye when the thing is shown (`hidden` off) and a slashed eye when it's
    /// hidden, like layers in Adobe apps. Click anywhere on the row to switch.
    private func eye(_ title: String, _ hidden: Binding<Bool>) -> some View {
        Button { hidden.wrappedValue.toggle() } label: {
            HStack(spacing: 10) {
                Image(nsImage: hidden.wrappedValue ? EyeIcon.slashed : EyeIcon.eye)
                    .frame(width: 22)
                    .foregroundStyle(hidden.wrappedValue ? .secondary : .primary)
                Text(title)
                    .foregroundStyle(hidden.wrappedValue ? .secondary : .primary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(hidden.wrappedValue ? "Hidden" : "Shown")
        .help(hidden.wrappedValue ? "Hidden in new scans. Click to show." : "Shown in new scans. Click to hide.")
    }
}

/// Choices for Show Folder Names: 0 means every level, -1 none.
enum FolderNameDepth {
    static let choices = [-1, 1, 2, 3, 4, 5, 0]
    static func title(_ n: Int) -> String {
        switch n {
        case -1: "Off"
        case 0: "At all levels"
        case 1: "Top level only"
        default: "\(n) levels deep"
        }
    }
}

/// A labeled slider with its current value, for the map appearance settings.
struct AppearanceSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Slider(value: $value, in: range, step: step).frame(width: 160)
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
    }
}
