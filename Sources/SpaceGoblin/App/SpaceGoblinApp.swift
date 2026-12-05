import AppKit
import SwiftUI

@main
struct SpaceGoblinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Developer aid: `SpaceGoblin --bench <path>` scans a folder and prints stats, then exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--bench"), i + 1 < args.count {
            Benchmark.run(path: args[i + 1])
        }
        // `SpaceGoblin --duplicates <path>` scans a folder and lists its possible duplicates.
        if let i = args.firstIndex(of: "--duplicates"), i + 1 < args.count {
            Benchmark.duplicates(path: args[i + 1])
        }
        if let i = args.firstIndex(of: "--snapshot-strip"), i + 3 < args.count, let w = Double(args[i + 3]) {
            let (path, out) = (args[i + 1], args[i + 2])
            MainActor.assumeIsolated { Snapshot.strip(path: path, out: out, width: w) }
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 2 < args.count {
            let (path, out, scanning) = (args[i + 1], args[i + 2], args.contains("--scanning"))
            MainActor.assumeIsolated { Snapshot.run(path: path, out: out, scanning: scanning) }
        }
        if let i = args.firstIndex(of: "--morph-bench"), i + 1 < args.count {
            let path = args[i + 1]
            MainActor.assumeIsolated { Snapshot.morphBench(path: path) }
        }
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            let path = args[i + 1]
            DispatchQueue.main.async { SelfTest.run(path: path) }
        }
    }

    var body: some Scene {
        WindowGroup("Space Goblin", id: "main") {
            ContentView()
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1240, height: 820)
        .windowToolbarStyle(.unified)
        .commands { AppCommands() }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // No Edit menu: there's nothing to edit. These keep AppKit from adding its own
        // Dictation and Emoji items, which would bring the menu back.
        UserDefaults.standard.register(defaults: [
            "NSDisabledDictationMenuItem": true,
            "NSDisabledCharacterPaletteMenuItem": true,
        ])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (e.g. `swift run`).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // AppKit adds Show Tab Bar, Show All Tabs and Enter Full Screen to a View menu, which keeps
        // SwiftUI's otherwise-empty View menu around (and SwiftUI rebuilds the menu bar now and
        // then), so take it out whenever it shows up. Tabs are handled by right-clicking the top
        // of the window instead.
        NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            if let menu = NSApp.mainMenu, let view = menu.item(withTitle: "View") { menu.removeItem(view) }
        }
        MainActor.assumeIsolated {
            WindowTabs.installTitlebarMenu()
            _ = ScanStore.shared  // starts restoring saved results right away
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Asks first when quitting would stop a running scan.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let running = ScanStore.shared.sessions.filter(\.isScanning)
            guard !running.isEmpty else { return .terminateNow }
            let alert = NSAlert()
            alert.alertStyle = .warning
            if running.count == 1 {
                alert.messageText = "Quit while “\(running[0].displayName)” is still scanning?"
                alert.informativeText = "The scan will stop. What it has read so far is kept, and you can resume it from the Home screen."
            } else {
                alert.messageText = "Quit while \(running.count) scans are still running?"
                alert.informativeText = "The scans will stop. What they’ve read so far is kept, and you can resume them from the Home screen."
            }
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            // Keep what they've read, so they can be resumed next time.
            for s in running {
                s.stop()
                s.save(wait: true)
            }
            return .terminateNow
        }
    }

    /// The tab bar's + button.
    @objc func newWindowForTab(_ sender: Any?) {
        MainActor.assumeIsolated { WindowTabs.newTab() }
    }

    /// Folders dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            PendingScans.shared.enqueue(url.path)
        }
    }
}

/// Paths waiting to be scanned by the next window that picks them up
/// (from the Dock, "Open With", or the `--scan <path>` launch argument).
@Observable @MainActor
final class PendingScans {
    static let shared = PendingScans()
    private(set) var paths: [String] = []
    /// Optional folder to zoom into after the launch-argument scan finishes.
    private(set) var launchFocus: String?

    private init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--scan"), i + 1 < args.count {
            paths.append(args[i + 1])
        }
        if let i = args.firstIndex(of: "--focus"), i + 1 < args.count {
            launchFocus = args[i + 1]
        }
    }

    func enqueue(_ path: String) { paths.append(path) }

    func take() -> (path: String, focus: String?)? {
        guard !paths.isEmpty else { return nil }
        defer { launchFocus = nil }
        return (paths.removeFirst(), launchFocus)
    }
}

struct WindowModelKey: FocusedValueKey {
    typealias Value = WindowModel
}

extension FocusedValues {
    var windowModel: WindowModel? {
        get { self[WindowModelKey.self] }
        set { self[WindowModelKey.self] = newValue }
    }
}

struct AppCommands: Commands {
    @FocusedValue(\.windowModel) private var model

    var body: some Commands {
        // Nothing in Space Goblin can be edited, so empty out the Edit menu (SwiftUI drops it).
        CommandGroup(replacing: .undoRedo) {}
        CommandGroup(replacing: .pasteboard) {}
        CommandGroup(replacing: .textEditing) {}
        // No View menu (see AppDelegate): the toolbar can't be hidden, and the list beside the
        // map is in the Navigate menu.
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(replacing: .sidebar) {}

        CommandGroup(after: .newItem) {
            Button("New Tab") { WindowTabs.newTab() }
                .keyboardShortcut("t")
            Button("Scan Folder…") { model?.chooseFolderToScan() }
                .keyboardShortcut("o")
                .disabled(model == nil)
            Divider()
            Button("Home") { model?.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model == nil || model?.screen == .home)
        }

        CommandMenu("Navigate") {
            let inTreemap = model?.isInteractive == true
            Toggle("Show List", isOn: Bindable(Preferences.shared).showList)
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Show Possible Duplicates") {
                Preferences.shared.listMode = .duplicates
                Preferences.shared.showList = true
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            Divider()
            Button("Zoom In") { model?.zoomIntoSelection() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(!inTreemap || model?.selection?.isDirectory != true)
            Button("Zoom Out") { model?.zoomOut() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model?.canZoomOut != true)
            Button("Go to Top") { if let r = model?.root { model?.navigate(to: r) } }
                .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                .disabled(model?.canZoomOut != true)
            Divider()
            Button("Quick Look") { model?.performOnSelection(.quickLook) }
                .keyboardShortcut("y")
                .disabled(!inTreemap || model?.selection == nil)
            Button("Show in Finder") { model?.performOnSelection(.reveal) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!inTreemap)
            Button("Copy Path") { model?.performOnSelection(.copyPath) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!inTreemap)
            Divider()
            Button("Rescan") { model?.rescanCurrent() }
                .keyboardShortcut("r")
                .disabled(model?.screen != .treemap || model?.session == nil)
            Button("Rescan Selection") { if let s = model?.selection { model?.rescan(s) } }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!inTreemap || model?.selection == nil || model?.isScanning == true)
            Button("Stop Scan") { model?.stopScan() }
                .keyboardShortcut(".")
                .disabled(model?.screen != .treemap || model?.isScanning != true)
            Divider()
            Button("Hide Selection") { if let s = model?.selection { model?.ignore(s) } }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!inTreemap || model?.selection == nil)
        }
    }
}
