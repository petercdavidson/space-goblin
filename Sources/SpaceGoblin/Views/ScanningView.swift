import SwiftUI

/// Shown under the treemap while its scan is running.
struct ScanProgressBar: View {
    let model: WindowModel
    let session: ScanSession

    var body: some View {
        let p = session.progress
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Scanning").fontWeight(.semibold)
            Text("\(Fmt.count(p.files)) files · \(Fmt.size(p.bytes)) · \(Fmt.duration(Date().timeIntervalSince(session.start)))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            if let f = session.fractionDone {
                ProgressView(value: f).frame(width: 120)
                Text(Fmt.percent(Int64(f * 1000), of: 1000)).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(Fmt.abbreviate(p.currentPath))
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(p.currentPath)
            Button("Cancel Scan", role: .cancel) { model.cancelScan() }
                .controlSize(.small)
                .help("Stop scanning and discard these results")
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Fills the treemap area until the first folders of a scan arrive.
struct ScanPlaceholder: View {
    let session: ScanSession

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: Icons.icon(forPath: session.path))
                .resizable()
                .frame(width: 80, height: 80)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            Text("Scanning “\(session.displayName)”…")
                .font(.title2.weight(.semibold))
            Text("Folders appear here as each one finishes. You can look around while the scan continues.")
                .foregroundStyle(.secondary)
            ProgressView().controlSize(.small).padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }
}
