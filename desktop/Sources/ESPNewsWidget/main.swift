//
//  main.swift — the window the widget lives in.
//
//  The desktop counterpart to the ESP32 display: same digest, same backend,
//  same scores, but a 344x354 glass widget on the wallpaper instead of a
//  172x640 panel on the desk.
//
//  Three decisions worth knowing about:
//
//  * Accessory activation policy — no Dock icon, no app switcher entry. A
//    widget that steals a Dock slot is a small app, not a widget.
//  * An NSPanel rather than a plain NSWindow, so it can sit across Spaces and
//    not vanish when the app deactivates. Where it sits in the window stack
//    is PanelController's business, not this file's.
//  * The app *does* activate on click. A .nonactivatingPanel would feel
//    lighter, but then the main menu is never the active menu and Cmd-Q
//    silently does nothing — with no chrome at all, that leaves no way out.
//

import AppKit
import SwiftUI

// MARK: - Configuration

/// Where the FastAPI backend lives.
///
/// Defaults to loopback on 8010 rather than 8000: port 8000 is taken by
/// Docker on this machine, which is why esp-serve is run with --port 8010.
/// Override with ESP_NEWS_BASE_URL, or persistently with
/// `defaults write com.willtobin.esp-news-widget baseURL http://…`.
private func resolveBaseURL() -> URL {
    let fallback = URL(string: "http://127.0.0.1:8010")!

    if let env = ProcessInfo.processInfo.environment["ESP_NEWS_BASE_URL"],
       let url = URL(string: env) {
        return url
    }
    if let stored = UserDefaults.standard.string(forKey: "baseURL"),
       let url = URL(string: stored) {
        return url
    }
    return fallback
}

// MARK: - Panel

/// A borderless panel that can still take key input.
///
/// `canBecomeKey` has to be overridden: AppKit will not make a chrome-less
/// window key on its own, and without this the arrow keys and Escape never
/// reach SwiftUI. It still only applies in floating placement — a window at
/// the wallpaper layer never becomes key at all, which is why the deck has
/// on-screen buttons.
final class NewsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// A hosting view that lets clicks through to SwiftUI.
///
/// Two separate things conspire to eat every click in a widget like this, and
/// both have to be undone. They look identical from the outside — the thing
/// drags around the desktop perfectly and not one button inside it works —
/// which is why fixing only the first one appears to do nothing at all.
///
/// **First mouse.** An accessory app at the wallpaper layer is never the
/// active application, so every click on it is a "first mouse" click, and
/// AppKit's default is to swallow that click to activate the app rather than
/// deliver it to the view.
///
/// **Window dragging.** `NSHostingView.mouseDownCanMoveWindow` is `true`, and
/// a hit test anywhere in the content returns the hosting view itself — there
/// are no per-control subviews, because SwiftUI routes events internally. So
/// with `isMovableByWindowBackground` set, AppKit takes *every* mouse-down in
/// the entire widget as the start of a window drag and consumes it before
/// SwiftUI sees anything. Overriding this to `false` is what makes the deck
/// clickable; dragging is reimplemented as a gesture in PanelController.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var mouseDownCanMoveWindow: Bool { false }

    required init(rootView: Content) { super.init(rootView: rootView) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: - Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var panel: NewsPanel!
    private var statusItem: NSStatusItem?
    private let store = DigestStore(baseURL: resolveBaseURL())
    private let learn = LearnStore(baseURL: resolveBaseURL())
    private let controller = PanelController()

    // The size of a large stock widget: two small ones wide with the gap
    // between them, so it lines up with Weather and Calendar on the desktop.
    private static let defaultSize = NSSize(width: 344, height: 354)
    private static let minSize     = NSSize(width: 300, height: 330)
    // Bumped when the glass widget replaced the deck: the deck's saved frame
    // would otherwise restore a 261x347 window around a 344x354 UI.
    private static let autosave         = "ESPNewsGlass"
    private static let previousAutosave = "ESPNewsDeck"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The watchdog LaunchAgent (desktop/Makefile) can relaunch this app
        // within seconds of it dying — and a person who notices it missing
        // and reopens it from Spotlight or the Dock has no way to know that
        // already happened. Two copies must never coexist, but the two
        // outcomes are not symmetric: the supervised copy is the only one
        // launchd's KeepAlive is watching (unconditionally now — see the
        // plist), so it must always be the survivor. An unsupervised copy
        // left running instead is a dead end: nothing is watching it, so
        // the next time *it* dies, nothing brings it back. getppid() can't
        // tell the two apart (a reparented ad-hoc launch shows the same
        // PPID=1/launchd a real LaunchAgent child does), so the LaunchAgent
        // plist sets ESP_NEWS_WIDGET_SUPERVISED instead.
        let isSupervised = ProcessInfo.processInfo.environment["ESP_NEWS_WIDGET_SUPERVISED"] == "1"
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing = others.first {
                if isSupervised {
                    existing.forceTerminate()
                } else {
                    existing.activate()
                    NSApp.terminate(nil)
                    return
                }
            }
        }

        NSApp.setActivationPolicy(.accessory)
        buildMenu()
        buildStatusItem()
        buildPanel()
    }

    // Quitting is the only way out — there is no Dock icon to click to get
    // the panel back, so closing it and leaving the process running would
    // strand the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: Panel

    private func buildPanel() {
        // Borderless, not a titled window with its chrome hidden.
        //
        // Hiding the title bar is not the same as not having one. With
        // .fullSizeContentView the content view does get the whole frame
        // either way — that part is fine — but a .titled window still reports
        // `safeAreaInsets.top == 32` to whatever is inside it, hidden title
        // bar or not, and SwiftUI dutifully lays out below it. Borderless
        // reports 0. (Both measured; neither is documented.)
        //
        // With an opaque window background the inset is invisible: the widget
        // just starts a little lower than its frame. Against a transparent
        // window it is a bite out of the top. .ignoresSafeArea() is not the
        // fix — it pushes the header up into the strip AppKit still treats as
        // title bar, where it is simply not drawn. Nothing here wants a title
        // bar at all, so the honest fix is not to ask for one.
        panel = NewsPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        // Deliberately off. It is the obvious way to make a chrome-less
        // window draggable and it silently costs you every click in the
        // widget — see ClickThroughHostingView. RootView drags it instead.
        panel.isMovableByWindowBackground = false

        panel.hidesOnDeactivate = false
        panel.minSize = Self.minSize
        panel.isReleasedWhenClosed = false

        // The window draws nothing; RootView paints its own rounded shell.
        // AppKit's window corner radius is the small one it uses for
        // documents, and on a desktop already showing Calendar and Weather at
        // a much rounder radius, that difference is most of what separates
        // "widget" from "a window someone left open".
        panel.isOpaque = false
        panel.backgroundColor = .clear

        // Level and collection behaviour come from the placement — see
        // PanelController. Desktop is the default.
        controller.panel = panel
        controller.apply()

        panel.contentView = ClickThroughHostingView(
            rootView: RootView(store: store, learn: learn, controller: controller)
        )
        // Hover highlighting needs these even when the app is not active.
        panel.acceptsMouseMovedEvents = true

        // Restores position and size across launches; only the first run
        // needs placing, and the top-right corner is where a glanceable
        // panel belongs.
        panel.setFrameAutosaveName(Self.autosave)
        if panel.frame.size == .zero || !panel.setFrameUsingName(Self.autosave) {
            // First launch of the glass widget. If the deck had a saved frame,
            // keep its top-left corner and take the new size, so the widget
            // stays where it was left on the desktop.
            if panel.setFrameUsingName(Self.previousAutosave) {
                let old = panel.frame
                let frame = NSRect(
                    x: old.minX,
                    y: old.maxY - Self.defaultSize.height,
                    width: Self.defaultSize.width,
                    height: Self.defaultSize.height
                )
                panel.setFrame(frame, display: true)
                panel.saveFrame(usingName: Self.autosave)
            } else {
                positionTopRight()
            }
        }

        // A desktop widget appearing must not steal focus from whatever you
        // are typing in — orderFront, not makeKeyAndOrderFront. Floating mode
        // is an explicit "show me this now", so it may take focus.
        if controller.placement == .floating {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            panel.orderFront(nil)
        }
    }

    private func positionTopRight() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let margin: CGFloat = 20
        let origin = NSPoint(
            x: visible.maxX - Self.defaultSize.width - margin,
            y: visible.maxY - Self.defaultSize.height - margin
        )
        panel.setFrame(NSRect(origin: origin, size: Self.defaultSize), display: true)
    }

    // MARK: Menu
    //
    // An accessory app still needs a main menu: it is what makes Cmd-Q and
    // Cmd-R work at all. Nothing here is ever seen, since there is no menu
    // bar entry for a .accessory app.

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Refresh Digest",
                        action: #selector(refresh),
                        keyEquivalent: "r")
        appMenu.addItem(withTitle: "Reload From Backend",
                        action: #selector(reload),
                        keyEquivalent: "l")
        appMenu.addItem(withTitle: "Toggle Desktop / Floating",
                        action: #selector(togglePlacement),
                        keyEquivalent: "d")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ESP News",
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        NSApp.mainMenu = main
        // The items target this delegate rather than the responder chain, so
        // they work whether or not the panel is key.
        appMenu.items.forEach { $0.target = ($0.action == #selector(NSApplication.terminate(_:))) ? nil : self }
    }

    // MARK: Status item
    //
    // The only chrome this app has. Everything else lives either in a main
    // menu no one can see — an .accessory app has no menu bar entry — or in a
    // right-click on the widget's own header, which you have to know about.
    // With the panel at the desktop layer and hidden behind windows most of
    // the time, "how do I get at it" otherwise has no answer.

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "newspaper",
            accessibilityDescription: "ESP News"
        )
        // Template mode is what makes it follow the menu bar's own light and
        // dark appearance instead of staying one colour and vanishing in one
        // of them.
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self          // states are refreshed in menuNeedsUpdate
        item.menu = menu
        statusItem = item
    }

    /// Rebuilt on every open rather than kept in sync.
    ///
    /// Login-item state can be changed behind the app's back in System
    /// Settings, and placement can be changed from the header's context menu,
    /// so anything cached here drifts. Rebuilding a six-item menu costs
    /// nothing and cannot be wrong.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let visible = panel?.isVisible ?? false
        add(menu, visible ? "Hide Panel" : "Show Panel", #selector(togglePanel))

        menu.addItem(.separator())
        add(menu, "Refresh Digest", #selector(refresh), key: "r")
        add(menu, "Reload From Backend", #selector(reload))

        menu.addItem(.separator())
        for placement in PanelController.Placement.allCases {
            let entry = add(menu, placement.title, #selector(choosePlacement(_:)))
            entry.representedObject = placement.rawValue
            entry.state = (controller.placement == placement) ? .on : .off
        }

        menu.addItem(.separator())
        let login = add(menu, "Open at Login", #selector(toggleLoginItem))
        login.state = LoginItem.isEnabled ? .on : .off
        // Unbundled builds cannot register — see LoginItem. Showing the item
        // greyed rather than hiding it is the honest thing: it says the
        // feature exists and this build cannot do it.
        login.isEnabled = LoginItem.available

        menu.addItem(.separator())
        add(menu, "Quit ESP News", #selector(NSApplication.terminate(_:)), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String,
                     _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        // nil target for terminate so it walks the responder chain to NSApp;
        // everything else is handled here whether or not the panel is key.
        item.target = (action == #selector(NSApplication.terminate(_:))) ? nil : self
        menu.addItem(item)
        return item
    }

    @objc private func togglePanel() {
        guard let panel else { return }
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFront(nil) }
    }

    @objc private func choosePlacement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let placement = PanelController.Placement(rawValue: raw) else { return }
        controller.placement = placement
    }

    @objc private func toggleLoginItem() {
        LoginItem.set(!LoginItem.isEnabled)
    }

    @objc private func refresh() { Task { await store.rebuild() } }
    @objc private func reload()  { Task { await store.load() } }
    @objc private func togglePlacement() { controller.toggle() }
}

// MARK: - Entry point

// Top-level code is not implicitly main-actor isolated here, but it does run
// on the main thread — which is exactly what assumeIsolated asserts.
MainActor.assumeIsolated {
    let args = CommandLine.arguments

    // --snapshot <dir> [--offline] renders the views to PNG and exits without
    // ever showing a window. See Snapshot.swift.
    if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
        let ok = Snapshot.run(directory: args[i + 1],
                              offline: args.contains("--offline"),
                              baseURL: resolveBaseURL())
        exit(ok ? 0 : 1)
    }

    // --learn-check drives a whole session against a running backend and
    // prints each step, then exits.
    //
    // Snapshots prove the layout and cannot prove the wire types: a renamed
    // JSON field decodes to nothing and shows up as an empty screen at the one
    // moment it costs fifteen minutes of typing. This walks every /learn
    // endpoint against the real thing, so that failure surfaces here instead.
    // It does spend one real grading call.
    //
    //     swift run ESPNewsWidget --learn-check [http://127.0.0.1:8010]
    if let i = args.firstIndex(of: "--learn-check") {
        let raw = (i + 1 < args.count && !args[i + 1].hasPrefix("--")) ? args[i + 1] : nil
        let base = raw.flatMap(URL.init(string:)) ?? resolveBaseURL()
        LearnCheck.run(baseURL: base)   // never returns
    }

    // --login-item [on|off|status] reads or sets the Open at Login state and
    // exits, without ever showing a panel.
    //
    // The menu item is still the normal way to do this. This exists because
    // SMAppService can only register `Bundle.main` — an app registers itself,
    // and there is no system command that can do it on another app's behalf —
    // so setting it up from a script or a fresh install otherwise means
    // launching the widget and clicking through a menu.
    //
    // Run the copy you actually want registered: launching the executable
    // inside a bundle is enough for Bundle.main to resolve to that .app, and
    // whichever path you run is the one that starts at login.
    if let i = args.firstIndex(of: "--login-item") {
        let verb = (i + 1 < args.count && !args[i + 1].hasPrefix("--")) ? args[i + 1] : "status"
        guard LoginItem.available else {
            let message = "login-item: unavailable — this is not a bundled build, so "
                + "there is nothing for SMAppService to register. Use the installed .app.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
        switch verb {
        case "on":     _ = LoginItem.set(true)
        case "off":    _ = LoginItem.set(false)
        case "status": break
        default:
            FileHandle.standardError.write(Data("login-item: expected on, off, or status\n".utf8))
            exit(2)
        }
        let enabled = LoginItem.isEnabled
        print("login item: \(enabled ? "enabled" : "disabled") (\(Bundle.main.bundleURL.path))")
        // Non-zero when the state asked for was not the state achieved —
        // registration can fail, and a silent success would be a lie.
        exit(verb == "status" || enabled == (verb == "on") ? 0 : 1)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
