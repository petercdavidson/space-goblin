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
            // A toolbar item. (Its anchors are also looked for in the whole title bar, in case a
            // macOS version names the item's view differently.)
            let viewer = ancestor(of: hit, named: "NSToolbarItemViewer")
            let anchor = ContextMenuAnchor.find(in: viewer ?? frame(of: hit), at: event.locationInWindow)
            if viewer != nil || anchor != nil {
                // The Options and Hide/Show menus open on a right-click too, the same as a left
                // click. Opened after this event is done, so the menu's tracking loop doesn't run
                // inside the event monitor.
                if let popup = popUpButton(around: hit, in: viewer, at: event.locationInWindow) {
                    DispatchQueue.main.async { popup.performClick(nil) }
                    return nil
                }
                if let anchor, anchor.clickInstead {
                    // No pop-up button to click (macOS versions build toolbar menus differently),
                    // so click it: whatever a left click does, a right click does too.
                    DispatchQueue.main.async { leftClick(at: event.locationInWindow, in: w) }
                    return nil
                }
                // SwiftUI's .contextMenu doesn't work in the toolbar (AppKit shows its own
                // "Icon and Text / Icon Only" menu instead), so items mark their menus with
                // `.toolbarContextMenu`. Items without one get no menu.
                if let anchor, let menu = anchor.makeMenu?(), let view = w.contentView {
                    DispatchQueue.main.async { NSMenu.popUpContextMenu(menu, with: event, for: view) }
                }
                return nil
            }
            // Window buttons keep their own behavior; blank space gets the tab options.
            if isControl(hit) { return event }
            showMenu(for: w, tab: nil, event: event)
            return nil
        }
    }

    private static func className(_ v: NSView) -> String { NSStringFromClass(type(of: v)) }

    /// The window's frame view (the top of the view tree, title bar included).
    private static func frame(of view: NSView) -> NSView {
        var v = view
        while let s = v.superview { v = s }
        return v
    }

    /// The pop-up button that was right-clicked: one the click landed in, or one under the mouse
    /// inside the same toolbar item.
    private static func popUpButton(around hit: NSView, in viewer: NSView?, at point: NSPoint) -> NSPopUpButton? {
        if let p = ancestor(of: hit, where: { $0 is NSPopUpButton }) as? NSPopUpButton { return p }
        guard let viewer else { return nil }
        var found: NSPopUpButton?
        func visit(_ v: NSView) {
            if found != nil || v.isHiddenOrHasHiddenAncestor { return }
            if let p = v as? NSPopUpButton, p.bounds.contains(p.convert(point, from: nil)) { found = p; return }
            v.subviews.forEach(visit)
        }
        visit(viewer)
        return found
    }

    /// A left click (down and up) at `point` in `w`, for toolbar menus a right click should open.
    private static func leftClick(at point: NSPoint, in w: NSWindow) {
        func make(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = make(.leftMouseDown), let up = make(.leftMouseUp) else { return }
        // The up waits in the queue: a control that tracks the mouse after the down reads it
        // there (leaving its menu open, as after a quick click); otherwise it arrives next.
        NSApp.postEvent(up, atStart: false)
        w.sendEvent(down)
    }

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

/// A right-click menu for a SwiftUI view in the toolbar, where `.contextMenu` doesn't work:
/// `WindowTabs`' event monitor finds the anchor under the mouse and shows its menu.
final class ContextMenuAnchor: NSView {
    var makeMenu: (() -> NSMenu?)?
    /// A right click does what a left click does (for the toolbar's menus).
    var clickInstead = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The smallest anchor under `point` (window coordinates) inside `container`.
    static func find(in container: NSView, at point: NSPoint) -> ContextMenuAnchor? {
        var best: ContextMenuAnchor?
        func visit(_ v: NSView) {
            if let a = v as? ContextMenuAnchor, !a.isHiddenOrHasHiddenAncestor,
               a.bounds.contains(a.convert(point, from: nil)),
               best == nil || a.bounds.width * a.bounds.height < best!.bounds.width * best!.bounds.height {
                best = a
            }
            v.subviews.forEach(visit)
        }
        visit(container)
        return best
    }
}

private struct ContextMenuAnchorView: NSViewRepresentable {
    var makeMenu: (() -> NSMenu?)?
    var clickInstead = false
    func makeNSView(context: Context) -> ContextMenuAnchor { ContextMenuAnchor() }
    func updateNSView(_ v: ContextMenuAnchor, context: Context) {
        v.makeMenu = makeMenu
        v.clickInstead = clickInstead
    }
}

extension View {
    /// The right-click menu for a view in the toolbar (see `ContextMenuAnchor`).
    func toolbarContextMenu(_ items: @escaping () -> [NSMenuItem]) -> some View {
        background(ContextMenuAnchorView {
            let menu = NSMenu()
            menu.autoenablesItems = false
            items().forEach(menu.addItem)
            return menu.items.isEmpty ? nil : menu
        })
    }

    /// A right click on this toolbar menu opens it, the same as a left click.
    func toolbarMenuOpensOnRightClick() -> some View {
        background(ContextMenuAnchorView(makeMenu: nil, clickInstead: true))
    }
}
