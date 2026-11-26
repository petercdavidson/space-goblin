import SwiftUI

struct ScanningView: View {
    let model: WindowModel

    var body: some View {
        let p = model.progress
        let path = model.scanTarget ?? "/"
        VStack(spacing: 18) {
            Image(nsImage: Icons.icon(forPath: path))
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            VStack(spacing: 4) {
                Text("Scanning “\(FileManager.default.displayName(atPath: path))”…")
                    .font(.title2.weight(.semibold))
                Text(Fmt.abbreviate(path))
                    .foregroundStyle(.secondary)
            }

            Group {
                if let est = model.scanEstimate, est > 0 {
                    ProgressView(value: min(Double(p.bytes) / Double(est), 0.99))
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            .frame(width: 380)

            HStack(spacing: 30) {
                stat("Files", Fmt.count(p.files))
                stat("Folders", Fmt.count(p.dirs))
                stat("Size", Fmt.size(p.bytes))
                stat("Elapsed", Fmt.duration(Date().timeIntervalSince(model.scanStart)))
            }

            Text(p.currentPath)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 560)

            Button("Cancel") { model.cancelScan() }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.monospacedDigit().weight(.medium))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 80)
    }
}
