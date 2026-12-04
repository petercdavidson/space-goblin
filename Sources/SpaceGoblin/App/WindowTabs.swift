import AppKit
import SwiftUI

/// Window tabs: New Tab (⌘T, the tab bar's + button, or right-clicking the top of the window),
/// and the right-click menu for the top of the window.
@MainActor
enum WindowTabs {
    /// Set by the first window, so tabs can be opened from AppKit code.
    static var openWindow: OpenWindowAction?
    /// The window the next new window should join as a tab.
    private static var pendingHost: NSWindow?

    static func isMainWindow(_ w: NSWindow) -> Bool {
        w.identifier?.rawValue.hasPrefix("main") == true
    }

    static func newTab(in host: NSWindow? = nil) {
        guard let openWindow else { return }
        let host = host ?? NSApp.keyWindow.flatMap { isMainWindow($0) ? $0 : nil }
            ?? NSApp.windows.first(where: isMainWindow)
        pendingHost = host
        if let host {
            // A new window joins its tab group when it's shown (see `windowWillShow`).
            host.tabbingMode = .preferred
        }
        openWindow(id: "main")
        // Fallback in case the new window didn't join on its own.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard let host = pendingHost else { return }
            pendingHost = nil
            host.tabbingMode = .automatic
        }
    }

    /// Called by every main window as soon as its content is in it, before it's on screen.
    static func windowWillShow(_ w: NSWindow) {
        guard let host = pendingHost, host !== w else { return }
        pendingHost = nil
        w.tabbingMode = .preferred
        DispatchQueue.main.async {
            if w.tabGroup !== host.tabGroup || host.tabGroup == nil {
                host.addTabbedWindow(w, ordered: .above)
            }
            w.makeKeyAndOrderFront(nil)
            host.tabbingMode = .automatic
            w.tabbingMode = .automatic
        }
    }

    // MARK: - Right-click on the top of the window

    static func installTitlebarMenu() {
        NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            if event.type == .leftMouseDown && !event.modifierFlags.contains(.control) { return event }
            guard let w = event.window, isMainWindow(w),
                  event.locationInWindow.y > w.contentLayoutRect.maxY,
                  let hit = w.contentView?.superview?.hitTest(event.locationInWindow) else { return event }
            // The tab bar: the tab options (with Close Tab for the tab clicked).
            if ancestor(of: hit, named: "NSTabBar") != nil {
                showMenu(for: w, tab: clickedTab(w, hit: hit, event: event), event: event)
                return nil
            }
            if ancestor(of: hit, named: "NSToolbarItemViewer") != nil {
                // The Options and Hide menus open on a right-click too.
                if let popup = ancestor(of: hit, where: { $0 is NSPopUpButton }) as? NSPopUpButton {
                    popup.performClick(nil)
                    return nil
                }
                // Other toolbar items keep their own right-click menus (the path's Show in
                // Finder, the list button's Show/Hide List) or none.
                return event
            }
            // Window buttons keep their own behavior; blank space gets the tab options.
            if isControl(hit) { return event }
            showMenu(for: w, tab: nil, event: event)
            return nil
        }
    }

    private static func className(_ v: NSView) -> String { NSStringFromClass(type(of: v)) }

    private static func ancestor(of view: NSView, named name: String) -> NSView? {
        ancestor(of: view) { className($0) == name }
    }

    private static func ancestor(of view: NSView, where match: (NSView) -> Bool) -> NSView? {
        var v: NSView? = view
        while let c = v {
            if match(c) { return c }
            v = c.superview
        }
        return nil
    }

    /// The tab under the mouse. AppKit draws the tabs inside one NSTabBarTrackView, all the same
    /// width and in `tabbedWindows` order, so the tab is found by position along it.
    private static func clickedTab(_ w: NSWindow, hit: NSView, event: NSEvent) -> NSWindow? {
        var v: NSView? = hit
        while let c = v, className(c) != "NSTabBar" { v = c.superview }
        guard let bar = v,
              let track = bar.subviews.first(where: { className($0).contains("TrackView") }) else { return nil }
        let p = track.convert(event.locationInWindow, from: nil)
        guard track.bounds.contains(p) else { return nil }
        let tabs = w.tabbedWindows ?? [w]
        guard !tabs.isEmpty else { return w }
        let i = min(tabs.count - 1, max(0, Int(p.x / (track.bounds.width / CGFloat(tabs.count)))))
        return tabs[i]
    }

    private static func isControl(_ view: NSView) -> Bool {
        var v: NSView? = view
        while let c = v {
            if c is NSControl || className(c).contains("NewTabButton") { return true }
            if className(c).contains("Titlebar") { return false }
            v = c.superview
        }
        return false
    }

    private static func showMenu(for w: NSWindow, tab: NSWindow?, event: NSEvent) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let tabs = w.tabbedWindows ?? [w]
        if let tab {
            menu.addItem(ClosureMenuItem("Close Tab") { tab.performClose(nil) })
            if tabs.count > 1 {
                menu.addItem(ClosureMenuItem("Close Other Tabs") {
                    for t in tabs where t !== tab { t.performClose(nil) }
                })
            }
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem("New Tab") { newTab(in: w) })
        let toggle = ClosureMenuItem(w.tabGroup?.isTabBarVisible == true ? "Hide Tab Bar" : "Show Tab Bar") {
            w.toggleTabBar(nil)
        }
        // With more than one tab the bar always shows.
        toggle.isEnabled = tabs.count <= 1
        menu.addItem(toggle)
        if let view = w.contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// Tells `WindowTabs` about each window as soon as the SwiftUI content is placed in it.
struct WindowHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HookView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class HookView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { MainActor.assumeIsolated { WindowTabs.windowWillShow(w) } }
        }
    }
}
