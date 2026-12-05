import AppKit
import IOKit.pwr_mgt
import ScreenSaver
import ServiceManagement

// MARK: - Settings

enum Mode: String { case blank, saver }

enum Settings {
    static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: ["mode": Mode.blank.rawValue, "idleMinutes": 5, "onlyWhenDocked": true, "saverPath": ""])
    }
    static var mode: Mode {
        get { Mode(rawValue: d.string(forKey: "mode") ?? "") ?? .blank }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }
    /// 0 = never activate automatically.
    static var idleMinutes: Int {
        get { d.integer(forKey: "idleMinutes") }
        set { d.set(newValue, forKey: "idleMinutes") }
    }
    static var onlyWhenDocked: Bool {
        get { d.bool(forKey: "onlyWhenDocked") }
        set { d.set(newValue, forKey: "onlyWhenDocked") }
    }
    /// Path of a .saver bundle; empty = the built-in drifting clock.
    static var saverPath: String {
        get { d.string(forKey: "saverPath") ?? "" }
        set { d.set(newValue, forKey: "saverPath") }
    }
}

// MARK: - Display helpers

func displayID(of screen: NSScreen) -> CGDirectDisplayID {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}

func builtinScreen() -> NSScreen? {
    NSScreen.screens.first { CGDisplayIsBuiltin(displayID(of: $0)) != 0 }
}

func secondsSince(_ types: [CGEventType]) -> Double {
    types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
}

let mouseEventTypes: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]
let keyEventTypes: [CGEventType] = [.keyDown, .flagsChanged]

/// True when the frontmost app's front window sits on the given display.
func frontWindowIsOn(_ display: CGDirectDisplayID) -> Bool {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return false }
    let bounds = CGDisplayBounds(display)
    for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
        if let dict = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict) {
            return bounds.contains(CGPoint(x: r.midX, y: r.midY))
        }
    }
    return false
}

/// True when some app (video player, call) is asking to keep the display awake.
func displaySleepIsPrevented() -> Bool {
    var ref: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsStatus(&ref) == kIOReturnSuccess, let dict = ref?.takeRetainedValue() as? [String: Int] else { return false }
    return (dict["PreventUserIdleDisplaySleep"] ?? 0) > 0
}

// MARK: - Screen savers

struct SaverModule {
    let name: String
    let path: String
}

func installedSavers() -> [SaverModule] {
    let dirs = ["/System/Library/Screen Savers", "/Library/Screen Savers", NSHomeDirectory() + "/Library/Screen Savers"]
    var out: [SaverModule] = []
    for dir in dirs {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        for item in items.sorted() where item.hasSuffix(".saver") && item != "Random.saver" {
            out.append(SaverModule(name: (item as NSString).deletingPathExtension, path: dir + "/" + item))
        }
    }
    return out
}

/// Built-in fallback: a dim clock that drifts slowly so no pixel stays lit for long.
final class DriftingClockView: NSView {
    private let label = CATextLayer()
    private var timer: Timer?
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        label.font = NSFont.systemFont(ofSize: 10, weight: .thin)
        label.fontSize = max(48, frame.height / 9)
        label.foregroundColor = NSColor(white: 0.45, alpha: 1).cgColor
        label.alignmentMode = .center
        label.contentsScale = 2
        layer?.addSublayer(label)
        tick(animated: false)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick(animated: true) }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    private func tick(animated: Bool) {
        label.string = formatter.string(from: Date())
        let size = CGSize(width: label.fontSize * 6, height: label.fontSize * 1.3)
        let x = CGFloat.random(in: 0...max(1, bounds.width - size.width))
        let y = CGFloat.random(in: 0...max(1, bounds.height - size.height))
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 18 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        label.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        CATransaction.commit()
    }
}

func makeSaverView(frame: NSRect) -> NSView {
    let path = Settings.saverPath
    if !path.isEmpty, let bundle = Bundle(path: path), bundle.load(),
       let cls = bundle.principalClass as? ScreenSaverView.Type,
       let view = cls.init(frame: frame, isPreview: false) {
        view.startAnimation()
        return view
    }
    return DriftingClockView(frame: frame)
}

// MARK: - Overlay

final class OverlayView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) { onClick?() }
    override func hitTest(_ point: NSPoint) -> NSView? { self } // clicks never reach a hosted saver
}

final class Overlay {
    private var panel: NSPanel?
    private(set) var mode: Mode?
    private(set) var shownAt = Date.distantPast
    var onClick: (() -> Void)?
    var isShown: Bool { panel != nil }

    func show(_ mode: Mode, on screen: NSScreen) {
        hide()
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.backgroundColor = .black
        p.isOpaque = true
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let root = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        root.onClick = { [weak self] in self?.onClick?() }
        if mode == .saver {
            let saver = makeSaverView(frame: root.bounds)
            saver.autoresizingMask = [.width, .height]
            root.addSubview(saver)
        }
        p.contentView = root
        p.setFrame(screen.frame, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.6; p.animator().alphaValue = 1 }
        panel = p
        self.mode = mode
        shownAt = Date()
    }

    func reframe(to screen: NSScreen) {
        panel?.setFrame(screen.frame, display: true)
    }

    func hide() {
        guard let p = panel else { return }
        for case let saver as ScreenSaverView in p.contentView?.subviews ?? [] { saver.stopAnimation() }
        p.orderOut(nil)
        p.contentView = nil
        panel = nil
        mode = nil
    }
}

// MARK: - Menu bar icon

/// The app icon's PenTile grid as a menu bar glyph: big dots with small ones between,
/// fading downward. When the display is blanked, every dot is drawn dim ("pixels off").
func menuBarIcon(dimmed: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ alpha: CGFloat) {
            NSColor.black.withAlphaComponent(dimmed ? 0.3 : alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
        }
        let bigAlpha: [CGFloat] = [1.0, 0.62, 0.3]
        let smallAlpha: [CGFloat] = [0.8, 0.45]
        for row in 0..<3 {
            for col in 0..<3 {
                dot(3 + CGFloat(col) * 6, 3 + CGFloat(row) * 6, (row + col) % 2 == 0 ? 1.9 : 2.3, bigAlpha[row])
            }
        }
        for row in 0..<2 {
            for col in 0..<2 {
                dot(6 + CGFloat(col) * 6, 6 + CGFloat(row) * 6, 1.1, smallAlpha[row])
            }
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "PROLED Guard"
    return image
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let overlay = Overlay()
    private var lastActivity = Date()
    private var lastMouse = NSEvent.mouseLocation

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        overlay.onClick = { [weak self] in self?.wake() }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let args = CommandLine.arguments
        if args.contains("--blank-now") { activate(.blank) }
        if args.contains("--saver-now") { activate(.saver) }
    }

    // MARK: Activation

    private func activate(_ mode: Mode) {
        guard let screen = builtinScreen() else { return }
        overlay.show(mode, on: screen)
        lastMouse = NSEvent.mouseLocation
        updateIcon()
    }

    private func wake() {
        overlay.hide()
        lastActivity = Date()
        updateIcon()
    }

    private func updateIcon() {
        statusItem.button?.image = menuBarIcon(dimmed: overlay.isShown)
    }

    @objc private func screensChanged() {
        guard overlay.isShown else { return }
        if let screen = builtinScreen() { overlay.reframe(to: screen) } else { wake() }
    }

    /// Once a second: track activity on the built-in display, wake or activate as needed.
    private func tick() {
        guard let screen = builtinScreen() else {
            if overlay.isShown { wake() }
            return
        }
        let mouse = NSEvent.mouseLocation
        let cursorOn = screen.frame.contains(mouse)
        let mouseMovedOn = cursorOn && hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y) > 2
        lastMouse = mouse
        let mouseActiveOn = mouseMovedOn || (cursorOn && secondsSince(mouseEventTypes) < 1.5)
        let typingOn = secondsSince(keyEventTypes) < 1.5 && frontWindowIsOn(displayID(of: screen))

        if overlay.isShown {
            // Short grace period so the click that started it doesn't end it.
            if Date().timeIntervalSince(overlay.shownAt) > 1.5 && (mouseMovedOn || typingOn) { wake() }
            return
        }

        let docked = NSScreen.screens.count > 1
        if mouseActiveOn || typingOn { lastActivity = Date() }
        // On its own, the laptop screen should stay on for video playback and calls.
        if !docked && displaySleepIsPrevented() { lastActivity = Date() }

        let minutes = Settings.idleMinutes
        guard minutes > 0, docked || !Settings.onlyWhenDocked else { return }
        if Date().timeIntervalSince(lastActivity) >= Double(minutes) * 60 { activate(Settings.mode) }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status: String
        if builtinScreen() == nil { status = "No built-in display found" }
        else if overlay.mode == .blank { status = "Built-in display is blanked" }
        else if overlay.mode == .saver { status = "Screen saver is running" }
        else { status = "Built-in display is on" }
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        menu.addItem(.separator())

        if overlay.isShown {
            add(menu, "Wake Built-in Display", #selector(wakeNow))
        } else {
            add(menu, "Blank Built-in Display Now", #selector(blankNow)).isEnabled = builtinScreen() != nil
            add(menu, "Start Screen Saver Now", #selector(saverNow)).isEnabled = builtinScreen() != nil
        }
        menu.addItem(.separator())

        let after = NSMenu()
        for m in [0, 1, 2, 5, 10, 15, 30] {
            let item = add(after, m == 0 ? "Never" : "\(m) minute\(m == 1 ? "" : "s")", #selector(setIdle(_:)))
            item.tag = m
            item.state = Settings.idleMinutes == m ? .on : .off
        }
        submenu(menu, "Activate After Inactivity", after)

        let action = NSMenu()
        add(action, "Blank the Display", #selector(setModeBlank)).state = Settings.mode == .blank ? .on : .off
        add(action, "Show Screen Saver", #selector(setModeSaver)).state = Settings.mode == .saver ? .on : .off
        submenu(menu, "When Inactive", action)

        let savers = NSMenu()
        add(savers, "Drifting Clock", #selector(setSaver(_:))).state = Settings.saverPath.isEmpty ? .on : .off
        for s in installedSavers() {
            let item = add(savers, s.name, #selector(setSaver(_:)))
            item.representedObject = s.path
            item.state = Settings.saverPath == s.path ? .on : .off
        }
        submenu(menu, "Screen Saver", savers)

        add(menu, "Only When an External Display Is Connected", #selector(toggleDocked)).state = Settings.onlyWhenDocked ? .on : .off
        add(menu, "Open at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Quit PROLED Guard", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func submenu(_ menu: NSMenu, _ title: String, _ sub: NSMenu) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.submenu = sub
    }

    @objc private func blankNow() { activate(.blank) }
    @objc private func saverNow() { activate(.saver) }
    @objc private func wakeNow() { wake() }
    @objc private func setIdle(_ sender: NSMenuItem) { Settings.idleMinutes = sender.tag; lastActivity = Date() }
    @objc private func setModeBlank() { Settings.mode = .blank }
    @objc private func setModeSaver() { Settings.mode = .saver }
    @objc private func setSaver(_ sender: NSMenuItem) { Settings.saverPath = sender.representedObject as? String ?? "" }
    @objc private func toggleDocked() { Settings.onlyWhenDocked.toggle() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change the login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
