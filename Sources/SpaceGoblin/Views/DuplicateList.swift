import AppKit
import SwiftUI

/// The panel beside the map: the current folder's items, or its possible duplicates.
struct SidePanel: View {
    let model: WindowModel
    @Bindable private var prefs = Preferences.shared

    init(model: WindowModel) {
        self.model = model
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $prefs.listMode) {
                Text("Items").tag(ListMode.items)
                Text("Possible Duplicates").tag(ListMode.duplicates)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
            switch prefs.listMode {
            case .items: ItemList(model: model)
            case .duplicates: DuplicateList(model: model)
            }
        }
    }
}

/// Possible duplicates in the folder shown on the map (see `Duplicates`): groups of files that
/// match by name, size and date modified, and folders whose contents all match. Biggest extra
/// space first. Clicking a copy shows it on the map.
struct DuplicateList: View {
    let model: WindowModel
    @State private var expanded: Set<Int> = []

    /// Rows are cheap, but a huge list is slow to scroll through and too long to be useful.
    private static let maxGroups = 1000

    var body: some View {
        // Sizes live on FileNodes, which SwiftUI can't observe; reading treeVersion redraws on refresh.
        let _ = model.treeVersion
        let _ = model.focus
        VStack(spacing: 0) {
            if let focus = model.focus {
                if let groups = model.duplicates() {
                    header(focus, groups)
                    Divider()
                    if groups.isEmpty {
                        empty("No possible duplicates in “\(focus.displayName)”",
                              "Nothing here matches by name, size and date modified.")
                    } else {
                        list(Array(groups.prefix(Self.maxGroups)), focus: focus, more: max(0, groups.count - Self.maxGroups))
                    }
                } else {
                    empty("Looking for duplicates waits for the scan to finish", "The files are still being read.")
                }
            }
        }
    }

    private func header(_ focus: FileNode, _ groups: [DuplicateGroup]) -> some View {
        let extra = groups.reduce(Int64(0)) { $0 + $1.extra }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(groups.isEmpty ? "No matches" : "\(Fmt.count(groups.count)) \(groups.count == 1 ? "match" : "matches")")
                    .font(.headline)
                Spacer(minLength: 6)
                if extra > 0 {
                    Text(Fmt.size(extra)).font(.headline).monospacedDigit()
                        .help("What all but one copy of each take up")
                }
            }
            Text("Same name, size and date modified. The contents aren’t compared, so check before deleting anything.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func empty(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Text(title).font(.headline).multilineTextAlignment(.center)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    private func list(_ groups: [DuplicateGroup], focus: FileNode, more: Int) -> some View {
        List {
            ForEach(groups) { g in
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(g.id) },
                    set: { if $0 { expanded.insert(g.id) } else { expanded.remove(g.id) } }
                )) {
                    ForEach(g.members, id: \.path) { m in
                        member(m, focus: focus)
                    }
                } label: {
                    groupLabel(g)
                }
            }
            if more > 0 {
                Text("\(Fmt.count(more)) smaller matches not shown. Zoom into a folder to see its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.inset)
    }

    private func groupLabel(_ g: DuplicateGroup) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: Icons.icon(forPath: g.members[0].path)).resizable().frame(width: 16, height: 16)
            Text(g.name).lineLimit(1).truncationMode(.middle)
            Text("×\(g.members.count)").foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 4)
            Text(Fmt.size(g.extra)).monospacedDigit()
        }
        .help(groupHelp(g))
        .contentShape(Rectangle())
        .onTapGesture {
            if expanded.contains(g.id) { expanded.remove(g.id) } else { expanded.insert(g.id) }
        }
    }

    private func groupHelp(_ g: DuplicateGroup) -> String {
        let what = g.isFolder
            ? "\(g.members.count) folders with the same \(g.fileCount == 1 ? "file" : "\(Fmt.count(g.fileCount)) files") in them"
            : "\(g.members.count) files with the same name, size and date modified"
        return "\(what), \(Fmt.size(g.size)) each. \(Fmt.size(g.extra)) in the extra copies."
    }

    private func member(_ node: FileNode, focus: FileNode) -> some View {
        let selected = model.selection === node
        return HStack(spacing: 6) {
            Text(relativePath(node, focus: focus))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(selected ? .primary : .secondary)
                .fontWeight(selected ? .semibold : .regular)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .help(node.path)
        .contentShape(Rectangle())
        .onTapGesture { model.showOnMap(node) }
        .contextMenu {
            Button("Show on Map") { model.showOnMap(node) }
            Button("Show in Finder") { model.perform(.reveal, on: node) }
            Button("Quick Look") { model.perform(.quickLook, on: node) }
            Divider()
            Button("Copy Path") { model.perform(.copyPath, on: node) }
        }
    }

    /// Where the copy is, from the folder shown on the map.
    private func relativePath(_ node: FileNode, focus: FileNode) -> String {
        let base = focus.path
        let p = node.path
        let prefix = base == "/" ? "/" : base + "/"
        return p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : Fmt.abbreviate(p)
    }
}
