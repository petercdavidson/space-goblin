import AppKit
import SwiftUI

struct HomeView: View {
    let model: WindowModel
    @State private var volumes: [VolumeInfo] = []
    @State private var locations: [Location] = []
    @State private var hasFullDiskAccess = true
    @State private var selectedRecent: String?
    private var recents = RecentsStore.shared

    init(model: WindowModel) {
        self.model = model
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    if !hasFullDiskAccess { fullDiskAccessBanner }
                    if let r = model.result { continueCard(r) }
                    section("Disks", systemImage: "internaldrive") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                            ForEach(volumes) { v in
                                DiskCard(volume: v) { model.startScan(path: v.path) }
                            }
                        }
                    }
                    section("Locations", systemImage: "folder") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                            ForEach(locations) { loc in
                                LocationTile(location: loc) { model.startScan(path: loc.path) }
                            }
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            VStack(spacing: 14) {
                NewScanCard { model.chooseFolderToScan() }
                recentsPanel
            }
            .padding(20)
            .frame(width: 340)
            .background(.background.secondary)
        }
        .onAppear(perform: refresh)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        volumes = VolumeInfo.mounted()
        locations = Location.standard()
        hasFullDiskAccess = Permissions.hasFullDiskAccess()
    }

    private var header: some View {
        HStack(spacing: 14) {
            AppGlyph().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text("Space Goblin").font(.largeTitle.weight(.bold))
                Text("Find out what’s eating your disk. Pick a disk, a folder, or drop one onto this window.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fullDiskAccessBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Full Disk Access is off").font(.headline)
                Text("Without it, macOS hides some folders (Mail, Safari, other apps’ containers…) and their space won’t be counted. Turn on Space Goblin in Privacy & Security → Full Disk Access, then relaunch.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings…") { Permissions.openFullDiskAccessSettings() }
        }
        .padding(14)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.orange.opacity(0.25)))
    }

    private func continueCard(_ r: ScanResult) -> some View {
        Button { model.showTreemap() } label: {
            HStack(spacing: 12) {
                Image(nsImage: Icons.icon(forPath: r.rootPath))
                    .resizable().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Return to \(r.root.displayName)").font(.headline)
                    Text("\(Fmt.size(r.root.size)) · \(Fmt.count(r.root.fileCount)) files · scanned \(Fmt.shortDate(r.date))")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.right.circle.fill").font(.title2).foregroundStyle(.tint)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
    }

    private func section<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private var recentsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Scans")
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            Group {
                if recents.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "clock").font(.largeTitle).foregroundStyle(.tertiary)
                        Text("Scans you run will show up here.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(recents.items, selection: $selectedRecent) { item in
                        RecentRow(item: item, isLoaded: model.result?.rootPath == item.path)
                            .tag(item.path)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .contextMenu(forSelectionType: String.self) { ids in
                        if let path = ids.first {
                            Button("Scan") { model.startScan(path: path) }
                            if model.result?.rootPath == path {
                                Button("Show Previous Results") { model.showTreemap() }
                            }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                            Divider()
                            Button("Remove from Recents") { recents.remove(path) }
                        }
                    } primaryAction: { ids in
                        if let path = ids.first { model.openRecent(path) }
                    }
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

            HStack {
                Button("Clear Recents") {
                    recents.clear()
                    selectedRecent = nil
                }
                .disabled(recents.items.isEmpty)
                Spacer()
                Button("Scan") {
                    if let p = selectedRecent { model.startScan(path: p) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(selectedRecent == nil)
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - Components

struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration)
    }

    private struct CardBody: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.background.secondary))
                )
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.snappy(duration: 0.15), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

struct DiskCard: View {
    let volume: VolumeInfo
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(nsImage: Icons.icon(forPath: volume.path))
                    .resizable()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(volume.name).font(.headline).lineLimit(1)
                        Spacer()
                        Text(Fmt.percent(volume.used, of: volume.total) + " used")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    UsageBar(fraction: volume.fractionUsed)
                    Text("\(Fmt.size(volume.free)) free of \(Fmt.size(volume.total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .help("Scan \(volume.name)")
    }
}

struct UsageBar: View {
    let fraction: Double

    var color: Color {
        switch fraction {
        case ..<0.75: .green
        case ..<0.9: .orange
        default: .red
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.8), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, geo.size.width * fraction))
            }
        }
        .frame(height: 7)
    }
}

struct LocationTile: View {
    let location: Location
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(nsImage: Icons.icon(forPath: location.path))
                    .resizable()
                    .frame(width: 56, height: 56)
                    .scaleEffect(hovering ? 1.06 : 1)
                Text(location.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .help("Scan \(Fmt.abbreviate(location.path))")
    }
}

struct NewScanCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(LinearGradient(colors: [.accentColor.opacity(0.9), .accentColor], startPoint: .top, endPoint: .bottom))
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Scan").font(.headline)
                    Text("Open a disk or folder to scan").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
    }
}

struct RecentRow: View {
    let item: RecentScan
    let isLoaded: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: Icons.icon(forPath: item.path))
                .resizable()
                .frame(width: 30, height: 30)
                .opacity(FileManager.default.fileExists(atPath: item.path) ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayPath).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text("Last scan: \(Fmt.shortDate(item.date))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.size(item.size)).font(.callout.monospacedDigit())
                if isLoaded {
                    Text("Loaded").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                }
            }
        }
        .padding(.vertical, 3)
        .help(item.path)
    }

    private var displayPath: String {
        if item.path == "/" { return FileManager.default.displayName(atPath: "/") }
        if item.path.hasPrefix("/Volumes/"), item.path.split(separator: "/").count == 2 {
            return FileManager.default.displayName(atPath: item.path)
        }
        return Fmt.abbreviate(item.path)
    }
}

/// Small treemap-ish logo drawn with SwiftUI.
struct AppGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width
            let gap = s * 0.04
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: s * 0.22).fill(Color(white: 0.12))
                Group {
                    block(Palette.bases[0], x: 0.1, y: 0.1, w: 0.48, h: 0.8, s: s, gap: gap)
                    block(Palette.bases[1], x: 0.58, y: 0.1, w: 0.32, h: 0.42, s: s, gap: gap)
                    block(Palette.bases[2], x: 0.58, y: 0.52, w: 0.18, h: 0.38, s: s, gap: gap)
                    block(Palette.bases[3], x: 0.76, y: 0.52, w: 0.14, h: 0.2, s: s, gap: gap)
                    block(Palette.bases[4], x: 0.76, y: 0.72, w: 0.14, h: 0.18, s: s, gap: gap)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func block(_ c: RGB, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, s: CGFloat, gap: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: s * 0.05)
            .fill(c.color)
            .frame(width: w * s - gap, height: h * s - gap)
            .offset(x: x * s + gap / 2, y: y * s + gap / 2)
    }
}
