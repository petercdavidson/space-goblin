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
                .layoutPriority(-2)  // gives way first in a narrow window
                .help(p.currentPath)
            Text("Clicking and zooming unlock when the scan finishes")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .truncationMode(.tail)
                .layoutPriority(-1)  // gives way after the path
                .help("The map keeps shifting while it builds, so it’s look-only until the scan finishes. Hovering works.")
            if session.estimate != nil {
                let hidden = Preferences.shared.hideUnscanned
                Button {
                    Preferences.shared.hideUnscanned.toggle()
                } label: {
                    Label(hidden ? "Show Unscanned" : "Hide Unscanned", systemImage: hidden ? "eye" : "eye.slash")
                }
                .controlSize(.small)
                .fixedSize()
                .help(hidden ? "Show the space not read yet as a “Still scanning” block"
                             : "Leave out the space not read yet, so what’s been scanned fills the map")
            }
            Button("Show Progress") { Preferences.shared.scanDisplay = .progress }
                .controlSize(.small)
                .fixedSize()
                .help("Switch to the progress screen while scanning")
            Button("Cancel Scan", role: .cancel) { model.cancelScan() }
                .controlSize(.small)
                .fixedSize()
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

/// The progress screen shown instead of the live map while scanning (Options → While Scanning).
struct ScanProgressView: View {
    let model: WindowModel
    let session: ScanSession

    var body: some View {
        let p = session.progress
        VStack(spacing: 18) {
            Image(nsImage: Icons.icon(forPath: session.path))
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            VStack(spacing: 4) {
                Text("Scanning “\(session.displayName)”…")
                    .font(.title2.weight(.semibold))
                Text(Fmt.abbreviate(session.path))
                    .foregroundStyle(.secondary)
            }

            Group {
                if let f = session.fractionDone {
                    ProgressView(value: f)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .frame(width: 380)

            HStack(spacing: 30) {
                stat("Files", Fmt.count(p.files))
                stat("Folders", Fmt.count(p.dirs))
                stat("Size", Fmt.size(p.bytes))
                stat("Elapsed", Fmt.duration(Date().timeIntervalSince(session.start)))
            }

            Text(Fmt.abbreviate(p.currentPath))
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 560)

            HStack(spacing: 12) {
                Button("Show Live Map") { Preferences.shared.scanDisplay = .liveMap }
                    .help("Watch the map build up as folders are read")
                Button("Cancel Scan", role: .cancel) { model.cancelScan() }
            }
            .controlSize(.large)
            .padding(.top, 6)
            Text("The scan keeps running if you go Home.")
                .font(.caption)
                .foregroundStyle(.tertiary)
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
            Text("The map builds up as folders are read. Hover to look around while the scan continues.")
                .foregroundStyle(.secondary)
            ProgressView().controlSize(.small).padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }
}
