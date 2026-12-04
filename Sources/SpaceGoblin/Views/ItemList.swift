import AppKit
import SwiftUI

/// The items in the folder shown on the map, as a sortable list beside it (Show List).
/// Clicking a row selects that item on the map; double-click and right-click work as on the map.
/// Items too small to draw (or not read yet) are listed too.
struct ItemList: View {
    let model: WindowModel
    @State private var sortOrder = [KeyPathComparator(\Row.amount, order: .reverse)]

    struct Row: Identifiable {
        let node: FileNode
        var id: ObjectIdentifier { ObjectIdentifier(node) }
        var name: String { node.name }
        /// Size, or with Size By: Number of Files, the file count, as on the map.
        let amount: Int64
        init(node: FileNode, sizeBy: SizeBy) {
            self.node = node
            amount = TreemapLayout.measure(node, sizeBy)
        }
    }

    var body: some View {
        // Sizes live on FileNodes, which SwiftUI can't observe; reading treeVersion redraws on refresh.
        let _ = model.treeVersion
        if let focus = model.focus {
            let kids = focus.children.filter { !$0.flags.contains(.excluded) }
            let byFiles = Preferences.shared.sizeBy == .items
            let rows = kids.filter { !$0.isPseudo }.map { Row(node: $0, sizeBy: Preferences.shared.sizeBy) }.sorted(using: sortOrder)
            let pseudo = kids.filter(\.isPseudo)
            VStack(spacing: 0) {
                header(focus)
                Divider()
                Table(rows, selection: selection, sortOrder: $sortOrder) {
                    TableColumn("Name", value: \.name) { row in nameCell(row.node) }
                    TableColumn(byFiles ? "Files" : "Size", value: \.amount) { row in
                        Text(Fmt.amount(row.node))
                            .monospacedDigit()
                            .foregroundStyle(row.node.flags.contains(.scanning) ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 64, ideal: 76, max: 110)
                }
                .tableStyle(.inset)
                .contextMenu(forSelectionType: Row.ID.self) { ids in
                    // Right-clicking empty space below the rows offers to hide the list.
                    if let node = node(ids) { menu(node) } else { hideListButton }
                } primaryAction: { ids in
                    guard let node = node(ids) else { return }
                    if node.isDirectory { model.zoom(into: node) } else { model.perform(.quickLook, on: node) }
                }
                if !pseudo.isEmpty {
                    Divider()
                    VStack(spacing: 4) {
                        ForEach(pseudo, id: \.name) { p in
                            HStack(spacing: 6) {
                                Circle().fill(p.kind == .freeSpace ? Palette.freeSpace.color : Palette.unaccounted.color)
                                    .frame(width: 8, height: 8)
                                Text(p.kind == .freeSpace ? "Free space" : "Unreadable & system")
                                Spacer()
                                Text(Fmt.size(p.displaySize)).monospacedDigit()
                            }
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button(p.kind == .freeSpace ? "Hide Free Space" : "Hide Unreadable & System Space") {
                                    model.hideBlocks(p.kind == .freeSpace ? .freeSpace : .unaccounted)
                                }
                                Divider()
                                hideListButton
                            }
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .contextMenu { hideListButton }
                }
            }
        }
    }

    private var hideListButton: some View {
        Button("Hide List") { Preferences.shared.showList = false }
    }

    private func header(_ focus: FileNode) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: Icons.icon(forPath: focus.path)).resizable().frame(width: 20, height: 20)
            Text(focus.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(Fmt.amount(focus, used: true)).font(.headline).monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu { hideListButton }
    }

    private func nameCell(_ node: FileNode) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dotColor(node)).frame(width: 8, height: 8)
            Image(nsImage: Icons.icon(forPath: node.path)).resizable().frame(width: 16, height: 16)
            Text(node.name).lineLimit(1).truncationMode(.middle)
            if node.flags.contains(.scanning) {
                Image(systemName: model.session?.isStopped == true ? "pause.circle" : "hourglass")
                    .foregroundStyle(.tertiary)
                    .help(model.session?.isStopped == true ? "Not fully read (the scan was stopped)" : "Still being read")
            }
        }
        .help(node.path)
    }

    /// The same color as the item's block on the map (gray for items too small to draw).
    private func dotColor(_ node: FileNode) -> Color {
        if Preferences.shared.colorMode == .fileType {
            return node.isDirectory ? Palette.folderGray.mix(.white, 0.3).color : Preferences.shared.fileTypes.rgb(Preferences.shared.fileTypes.category(of: node.fileExtension)).color
        }
        if let i = model.mapColors.byNode[ObjectIdentifier(node)] { return Palette.base(i).color }
        if node.displaySize > 0, let i = model.mapColors.others { return Palette.base(i).color.opacity(0.5) }
        return Color.secondary.opacity(0.4)
    }

    /// The map's selection, shown as the list row of the top-level item that holds it.
    private var selection: Binding<Row.ID?> {
        Binding {
            guard let s = model.selection, let focus = model.focus else { return nil }
            var n: FileNode? = s
            while let c = n, c.parent !== focus { n = c.parent }
            return n.map(ObjectIdentifier.init)
        } set: { id in
            model.selection = id.flatMap { id in model.focus?.children.first { ObjectIdentifier($0) == id } }
        }
    }

    private func node(_ ids: Set<Row.ID>) -> FileNode? {
        guard let id = ids.first else { return nil }
        return model.focus?.children.first { ObjectIdentifier($0) == id }
    }

    @ViewBuilder private func menu(_ node: FileNode) -> some View {
        let scanningHere = model.isScanning && node.flags.contains(.scanning)
        Button("Quick Look") { model.perform(.quickLook, on: node) }
        Button("Show in Finder") { model.perform(.reveal, on: node) }
        Divider()
        Button("Zoom In") { model.zoom(into: node) }
            .disabled(!node.isDirectory || scanningHere)
        Button("Rescan") { model.rescan(node) }
            .disabled(model.isScanning)
        Button("Hide") { model.ignore(node) }
        if scanningHere && node.isDirectory {
            Button("Skip This Folder") { model.skipFolder(node.path) }
        }
        Divider()
        Button("Copy Path") { model.perform(.copyPath, on: node) }
    }
}
