import AppKit
import MetalKit
import AVFoundation
import IOKit.pwr_mgt

let kLabel = "com.user.smokemirrors"

// MARK: - Config (defaults write com.user.smokemirrors <key> <value>)

enum Config {
    static let d = UserDefaults.standard
    static func register() {
        d.register(defaults: [
            "idleMinutes": 10.0,              // 0 = never start automatically
            "audioSource": "auto",            // auto | system | mic | demo | none
            "keepAwakeWithMusic": false,      // hold the display awake while music plays
            "renderScale": 0.5,               // fraction of native pixels to render
            "maxFPS": 60,
            "preferDiscreteGPU": false,
            "mirrorSecondaryScreens": true,
            "respectVideoPlayback": true,     // don't start while something holds display-sleep off
            "sceneBeats": 16,                 // beats between mirror-count changes
            "visual": "tour",                 // tour | journey | part8 | void | phosphenes | rail | smoke | stargate
            "pace": 1.0,                      // chapter lengths: 1.5 unhurried, 1 normal, 0.6 brisk
            "followStructure": true,          // builds, drops and section changes steer the chapters
            "keyColour": true,                // the music's key and chords steer the palette
            "meltDesktop": true,              // open on the desktop and melt it (uses Screen Recording permission)
        ])
    }
    static var idleSeconds: Double { d.double(forKey: "idleMinutes") * 60 }
    static var audioSource: String { d.string(forKey: "audioSource") ?? "auto" }
    static var keepAwake: Bool { d.bool(forKey: "keepAwakeWithMusic") }
    static var renderScale: CGFloat { CGFloat(min(max(d.double(forKey: "renderScale"), 0.2), 1.0)) }
    static var maxFPS: Int { max(15, d.integer(forKey: "maxFPS")) }
    static var mirrorSecondary: Bool { d.bool(forKey: "mirrorSecondaryScreens") }
    static var respectVideo: Bool { d.bool(forKey: "respectVideoPlayback") }
    static var sceneBeats: Int { max(4, d.integer(forKey: "sceneBeats")) }
    static var visual: String {
        let v = d.string(forKey: "visual") ?? "tour"
        return v == "alternate" ? "journey" : v
    }
    static var pace: Double { min(max(d.double(forKey: "pace"), 0.3), 3.0) }
    static var followStructure: Bool { d.bool(forKey: "followStructure") }
    static var keyColour: Bool { d.bool(forKey: "keyColour") }
    static var meltDesktop: Bool { d.bool(forKey: "meltDesktop") }
}

// MARK: - System helpers

enum Sys {
    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    static func screenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
    static func someoneWantsDisplayAwake() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let d = status?.takeRetainedValue() as? [String: Any] else { return false }
        return ((d["PreventUserIdleDisplaySleep"] as? Int) ?? 0) > 0
    }
    /// Lets a background (non-frontmost) app hide the cursor. Private CGS property; no-op if unavailable.
    static func allowBackgroundCursorControl() {
        typealias DefConn = @convention(c) () -> Int32
        typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let h = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let c = dlsym(h, "_CGSDefaultConnection"), let s = dlsym(h, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(c, to: DefConn.self)()
        _ = unsafeBitCast(s, to: SetProp.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

final class SaverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Saver: the full-screen show

final class Saver {
    private(set) var gpu: GPU?
    let conductor = Conductor()
    private(set) var trip = false
    private var hud: NSTextField?
    private var windows: [NSWindow] = []
    private var renderers: [Renderer] = []
    private var source: AudioSource?
    private var session = 0
    private var cursorHidden = false
    private var prevApp: NSRunningApplication?
    private var assertion: IOPMAssertionID = 0
    private var lastMusic: Double = 0
    private(set) var shownAt: Double = 0
    private(set) var audioStatus = "off"
    private(set) var isPreparing = false
    var isShowing: Bool { !windows.isEmpty }

    func prepareGPU() {
        if gpu != nil { return }
        do { gpu = try GPU(preferDiscrete: Config.d.bool(forKey: "preferDiscreteGPU")) }
        catch { NSLog("SmokeMirrors: GPU/shader setup failed: \(error)") }
    }

    /// Takes a still of each screen first (to melt), then puts the show up and calls `ready`.
    func show(trip: Bool = false, melt: Bool = true, ready: (() -> Void)? = nil) {
        guard !isShowing, !isPreparing else { return }
        prepareGPU()
        guard let gpu else { return }
        guard melt && Config.meltDesktop && CGPreflightScreenCaptureAccess() else {
            present(trip: trip, gpu: gpu, desktops: [:]); ready?(); return
        }
        isPreparing = true
        let token = session
        let idle0 = Sys.idleSeconds()
        DesktopGrab.capture(screens: NSScreen.screens, scale: Config.renderScale, device: gpu.device, timeout: 1.2) {
            [weak self] desktops in
            guard let self else { return }
            self.isPreparing = false
            guard self.session == token else { return }                       // cancelled meanwhile
            if !trip && Sys.idleSeconds() + 0.05 < idle0 { return }           // they came back while we looked
            self.present(trip: trip, gpu: gpu, desktops: desktops)
            ready?()
        }
    }

    private func present(trip: Bool, gpu: GPU, desktops: [CGDirectDisplayID: MTLTexture]) {
        self.trip = trip
        session += 1
        conductor.sectionBeats = Config.sceneBeats
        conductor.visual = Config.visual
        conductor.pace = Config.pace
        conductor.followStructure = Config.followStructure
        conductor.keyColour = Config.keyColour
        conductor.onChapterChange = { [weak self] name in self?.flashHUD(name) }
        conductor.onEvent = { msg in if !msg.hasPrefix("chord") { NSLog("SmokeMirrors: heard %@", msg) } }
        shownAt = CACurrentMediaTime()
        lastMusic = shownAt
        prevApp = NSWorkspace.shared.frontmostApplication
        conductor.reset(now: shownAt, melt: !desktops.isEmpty)
        if !desktops.isEmpty { NSLog("SmokeMirrors: opening on the desktop (%d screen(s))", desktops.count) }

        for (i, screen) in NSScreen.screens.enumerated() {
            let w = SaverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.backgroundColor = .black
            w.isOpaque = true
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.acceptsMouseMovedEvents = true
            let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: gpu.device)
            view.colorPixelFormat = .bgra8Unorm
            view.framebufferOnly = true
            view.autoResizeDrawable = false
            let s = screen.backingScaleFactor * Config.renderScale
            view.drawableSize = CGSize(width: (screen.frame.width * s).rounded(), height: (screen.frame.height * s).rounded())
            view.preferredFramesPerSecond = Config.maxFPS
            let r = Renderer(gpu: gpu, conductor: conductor, mirror: Config.mirrorSecondary && i % 2 == 1)
            if let id = screen.displayID { r.desktop = desktops[id] }
            view.delegate = r
            w.contentView = view
            if i == 0 && trip {
                let label = NSTextField(labelWithString: "")
                label.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
                label.textColor = NSColor(white: 1, alpha: 0.85)
                label.shadow = { let s = NSShadow(); s.shadowBlurRadius = 6; s.shadowColor = .black; return s }()
                label.frame = NSRect(x: 28, y: 22, width: screen.frame.width - 56, height: 24)
                label.alphaValue = 0
                view.addSubview(label)
                hud = label
            }
            w.orderFrontRegardless()
            windows.append(w)
            renderers.append(r)
        }
        NSApp.activate()
        windows.first?.makeKey()
        hideCursor()
        startAudio()
        if trip {
            setKeepAwake(true)
            flashHUD("Trip Mode:  → next chapter   ↓ evolve pattern   Tab smoke   ↑ shift colour   Esc or click to exit")
        }
    }

    private var hudToken = 0
    private func flashHUD(_ text: String) {
        guard let hud else { return }
        hudToken += 1
        let token = hudToken
        hud.stringValue = text
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; hud.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.hudToken == token else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = 1.2; hud.animator().alphaValue = 0 }
        }
    }

    func hide() {
        if isPreparing { session += 1; isPreparing = false }       // a start that hasn't shown yet: cancel it
        guard isShowing else { return }
        session += 1
        let secs = CACurrentMediaTime() - shownAt
        let fps = Double(renderers.first?.frames ?? 0) / max(secs, 0.001)
        NSLog("SmokeMirrors: session ended after %.0fs, %.1f fps on %d screen(s), audio: %@",
              secs, fps, windows.count, audioStatus)
        for w in windows {
            (w.contentView as? MTKView)?.isPaused = true
            w.orderOut(nil)
            w.contentView = nil
        }
        windows.removeAll()
        renderers.removeAll()
        hud = nil
        trip = false
        source?.stop()
        source = nil
        audioStatus = "off"
        showCursor()
        setKeepAwake(false)
        if let prev = prevApp, !prev.isTerminated {
            NSApp.yieldActivation(to: prev)
            prev.activate(options: [])
        }
        prevApp = nil
    }

    func rebuild() { if isShowing { let t = trip; hide(); show(trip: t, melt: false) } }

    private func hideCursor() {
        guard !cursorHidden else { return }
        Sys.allowBackgroundCursorControl()
        CGDisplayHideCursor(CGMainDisplayID())
        cursorHidden = true
    }

    private func showCursor() {
        guard cursorHidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        cursorHidden = false
    }

    private func startAudio() {
        let pref = Config.audioSource
        let ring = conductor.ring
        var chain: [AudioSource] = []
        switch pref {
        case "system": chain = [SystemAudioSource(ring: ring)]
        case "mic": chain = [MicSource(ring: ring)]
        case "demo": chain = [DemoSource(ring: ring)]
        case "none": chain = []
        default: chain = [SystemAudioSource(ring: ring), MicSource(ring: ring)]
        }
        let mySession = session
        func attempt(_ i: Int) {
            guard i < chain.count else { audioStatus = chain.isEmpty ? "off" : "no input (permission?)"; return }
            let src = chain[i]
            src.start { [weak self] ok in
                guard let self else { return }
                if self.session != mySession { if ok { src.stop() }; return }
                if ok { self.source = src; self.audioStatus = src.name; NSLog("SmokeMirrors: audio from %@", src.name) }
                else { attempt(i + 1) }
            }
        }
        attempt(0)
    }

    /// Called ~1x/s while showing.
    func maintenance() {
        guard isShowing else { return }
        let now = CACurrentMediaTime()
        if conductor.u.present > 0.5 { lastMusic = now }
        setKeepAwake(trip || (Config.keepAwake && now - lastMusic < 90))
    }

    private func setKeepAwake(_ on: Bool) {
        if on && assertion == 0 {
            IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Smoke & Mirrors is showing" as CFString, &assertion)
        } else if !on && assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let saver = Saver()
    var statusItem: NSStatusItem?
    var idleTimer: Timer?
    var exitTimer: Timer?
    var maintTimer: Timer?
    var armed = true
    var lastIdle: Double = 0
    var systemSaverRunning = false
    var eventMonitor: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        Config.register()
        saver.prepareGPU()
        setupStatusItem()
        observeSystem()
        requestPermissionIfNeeded()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.idleTick() }
        idleTimer?.tolerance = 0.2
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .mouseMoved, .flagsChanged]
        ) { [weak self] e in
            guard let self, self.saver.isShowing else { return e }
            if CACurrentMediaTime() - self.saver.shownAt < 1.0 { return nil }
            if self.saver.trip {
                switch e.type {
                case .keyDown:
                    switch e.keyCode {
                    case 53, 12: self.stop()                                  // Esc, Q
                    case 124, 49: self.saver.conductor.skip()                 // →, Space
                    case 126: self.saver.conductor.shiftHue()                 // ↑
                    case 125: self.saver.conductor.nextPattern()              // ↓
                    case 48, 1: self.saver.conductor.toggleScene()            // Tab, S
                    default: break
                    }
                case .leftMouseDown, .rightMouseDown, .otherMouseDown: self.stop()
                default: break
                }
                return nil
            }
            self.stop()
            return nil
        }
        let a = CommandLine.arguments
        if a.contains("--preview") { start(trip: a.contains("--trip")) }
        if let i = a.firstIndex(of: "--preview-seconds"), i + 1 < a.count, let secs = Double(a[i + 1]) {
            start(trip: a.contains("--trip"))
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { self.stop(); NSApp.terminate(nil) }
        }
    }

    // MARK: idle logic

    func canAutoStart() -> Bool {
        if systemSaverRunning || Sys.screenLocked() || CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        if Config.respectVideo && Sys.someoneWantsDisplayAwake() { return false }
        return true
    }

    func idleTick() {
        guard !saver.isShowing && !saver.isPreparing else { return }
        let threshold = Config.idleSeconds
        let idle = Sys.idleSeconds()
        if threshold <= 0 || idle < threshold { armed = true; return }
        if armed && canAutoStart() { armed = false; start() }
    }

    func start(trip: Bool = false) {
        guard !saver.isShowing && !saver.isPreparing else { return }
        saver.show(trip: trip) { [weak self] in
            guard let self, self.saver.isShowing else { return }
            self.lastIdle = Sys.idleSeconds()
            self.exitTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.exitTick() }
            self.maintTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.saver.maintenance() }
        }
    }

    func stop() {
        exitTimer?.invalidate(); exitTimer = nil
        maintTimer?.invalidate(); maintTimer = nil
        saver.hide()
    }

    /// Any input (even when we're not frontmost) resets the HID idle clock; that's our exit signal.
    func exitTick() {
        if saver.trip {
            // Trip Mode ignores mouse movement. Exit on Esc or a click, polled so it works even if we never became active.
            if CACurrentMediaTime() - saver.shownAt > 1.0
                && (CGEventSource.buttonState(.combinedSessionState, button: .left)
                    || CGEventSource.keyState(.combinedSessionState, key: 53)) { stop() }
            return
        }
        let idle = Sys.idleSeconds()
        if CACurrentMediaTime() - saver.shownAt > 1.0 && idle + 0.02 < lastIdle { stop() }
        lastIdle = idle
    }

    func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.stop() }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.stop() }
        dnc.addObserver(forName: .init("com.apple.screensaver.didstart"), object: nil, queue: .main) { [weak self] _ in
            self?.systemSaverRunning = true; self?.stop()
        }
        dnc.addObserver(forName: .init("com.apple.screensaver.didstop"), object: nil, queue: .main) { [weak self] _ in
            self?.systemSaverRunning = false
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.saver.rebuild() }
    }

    func requestPermissionIfNeeded() {
        let pref = Config.audioSource
        // macOS only shows the prompt once per app identity, so asking on every launch is harmless
        if (pref == "auto" || pref == "system") && !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
        if pref == "mic" && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
    }

    // MARK: menu bar

    func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Smoke & Mirrors") {
            img.isTemplate = true
            item.button?.image = img
        } else {
            item.button?.title = "SM"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector?, rep: Any? = nil, on: Bool = false) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        mi.target = self
        mi.representedObject = rep
        mi.state = on ? .on : .off
        menu.addItem(mi)
        return mi
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        _ = add(menu, "Start Smoke & Mirrors Now", #selector(startNow))
        _ = add(menu, "Trip Mode (Esc to exit, → next)", #selector(startTrip))
        menu.addItem(.separator())

        let idleMenu = NSMenu()
        let cur = Config.d.double(forKey: "idleMinutes")
        for m in [1.0, 2, 3, 5, 10, 15, 20, 30] {
            _ = add(idleMenu, "\(Int(m)) min", #selector(setIdle(_:)), rep: m, on: cur == m)
        }
        idleMenu.addItem(.separator())
        _ = add(idleMenu, "Never (manual only)", #selector(setIdle(_:)), rep: 0.0, on: cur == 0)
        let idleItem = NSMenuItem(title: "Start After Idle", action: nil, keyEquivalent: "")
        idleItem.submenu = idleMenu
        menu.addItem(idleItem)

        let srcMenu = NSMenu()
        let src = Config.audioSource
        for (key, title) in [("auto", "Auto (system audio, else mic)"), ("system", "System Audio"),
                             ("mic", "Microphone"), ("demo", "Demo Beat"), ("none", "None")] {
            _ = add(srcMenu, title, #selector(setSource(_:)), rep: key, on: src == key)
        }
        let srcItem = NSMenuItem(title: "Audio Source", action: nil, keyEquivalent: "")
        srcItem.submenu = srcMenu
        menu.addItem(srcItem)

        let visMenu = NSMenu()
        for (key, title) in [("tour", "Grand Tour (everything)"), ("journey", "Journey (2001)"),
                             ("part8", "Trinity (Part 8)"), ("void", "The Void"), ("phosphenes", "Phosphenes"),
                             ("rail", "Rail"), ("smoke", "Smoke & Mirrors"), ("stargate", "Star Gate Only")] {
            _ = add(visMenu, title, #selector(setVisual(_:)), rep: key, on: Config.visual == key)
        }
        let visItem = NSMenuItem(title: "Visual", action: nil, keyEquivalent: "")
        visItem.submenu = visMenu
        menu.addItem(visItem)

        let paceMenu = NSMenu()
        for (val, title) in [(1.5, "Unhurried"), (1.0, "Normal"), (0.6, "Brisk")] {
            _ = add(paceMenu, title, #selector(setPace(_:)), rep: val, on: abs(Config.pace - val) < 0.01)
        }
        let paceItem = NSMenuItem(title: "Pacing", action: nil, keyEquivalent: "")
        paceItem.submenu = paceMenu
        menu.addItem(paceItem)

        let lenMenu = NSMenu()
        for (beats, title) in [(8, "Short (8 beats)"), (16, "Medium (16 beats)"), (32, "Long (32 beats)")] {
            _ = add(lenMenu, title, #selector(setSceneBeats(_:)), rep: beats, on: Config.sceneBeats == beats)
        }
        let lenItem = NSMenuItem(title: "Smoke: Mirror Change Every", action: nil, keyEquivalent: "")
        lenItem.submenu = lenMenu
        menu.addItem(lenItem)

        menu.addItem(.separator())
        _ = add(menu, "Follow Song Structure (builds & drops)", #selector(toggleStructure), on: Config.followStructure)
        _ = add(menu, "Colour Follows the Music's Key", #selector(toggleKeyColour), on: Config.keyColour)
        _ = add(menu, "Start by Melting the Desktop", #selector(toggleMelt), on: Config.meltDesktop)
        menu.addItem(.separator())
        _ = add(menu, "Keep Display Awake While Music Plays", #selector(toggleKeepAwake), on: Config.keepAwake)
        _ = add(menu, "Mirror Secondary Screens", #selector(toggleMirror), on: Config.mirrorSecondary)
        menu.addItem(.separator())

        if CGPreflightScreenCaptureAccess() {
            add(menu, "System audio: allowed", nil).isEnabled = false
        } else {
            _ = add(menu, "System audio: not allowed. Grant Access…", #selector(grantScreen))
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: add(menu, "Microphone: allowed", nil).isEnabled = false
        default: _ = add(menu, "Microphone: not allowed. Grant Access…", #selector(grantMic))
        }
        _ = add(menu, "Restart (after granting access)", #selector(restart))
        menu.addItem(.separator())
        _ = add(menu, "Quit Smoke & Mirrors", #selector(quit))
    }

    @objc func startNow() {
        // let the menu close and the click settle first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.start() }
    }
    @objc func startTrip() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.start(trip: true) }
    }
    @objc func setVisual(_ s: NSMenuItem) { Config.d.set(s.representedObject as? String ?? "tour", forKey: "visual") }
    @objc func setPace(_ s: NSMenuItem) { Config.d.set(s.representedObject as? Double ?? 1.0, forKey: "pace") }
    @objc func setSceneBeats(_ s: NSMenuItem) { Config.d.set(s.representedObject as? Int ?? 16, forKey: "sceneBeats") }
    @objc func setIdle(_ s: NSMenuItem) { Config.d.set(s.representedObject as? Double ?? 10, forKey: "idleMinutes") }
    @objc func setSource(_ s: NSMenuItem) {
        Config.d.set(s.representedObject as? String ?? "auto", forKey: "audioSource")
        requestPermissionIfNeeded()
    }
    @objc func toggleStructure() { Config.d.set(!Config.followStructure, forKey: "followStructure") }
    @objc func toggleKeyColour() { Config.d.set(!Config.keyColour, forKey: "keyColour") }
    @objc func toggleMelt() { Config.d.set(!Config.meltDesktop, forKey: "meltDesktop") }
    @objc func toggleKeepAwake() { Config.d.set(!Config.keepAwake, forKey: "keepAwakeWithMusic") }
    @objc func toggleMirror() { Config.d.set(!Config.mirrorSecondary, forKey: "mirrorSecondaryScreens") }
    @objc func grantScreen() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    @objc func grantMic() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }
    @objc func restart() {
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == kLabel {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "-k", "gui/\(getuid())/\(kLabel)"]
            try? p.run()
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "sleep 1; open \"$0\"", Bundle.main.bundlePath]
            try? p.run()
            NSApp.terminate(nil)
        }
    }
    @objc func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ n: Notification) { saver.hide() }
}

// MARK: - Entry

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot") {
    let dir = i + 1 < args.count ? args[i + 1] : "snapshots"
    var w = 1536, h = 960
    if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
        let parts = args[j + 1].split(separator: "x").compactMap { Int($0) }
        if parts.count == 2 { w = parts[0]; h = parts[1] }
    }
    exit(runSnapshot(dir: dir, width: w, height: h, preferDiscrete: args.contains("--discrete"), silent: args.contains("--silent")))
}

// Launched outside the LaunchAgent (Finder, or macOS's "Quit & Reopen" after a permission grant)?
// Hand off to the agent so there's exactly one supervised instance. Dev runs pass arguments and skip this.
if args.count == 1, ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] != kLabel,
   FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/\(kLabel).plist") {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["kickstart", "gui/\(getuid())/\(kLabel)"]
    try? p.run()
    p.waitUntilExit()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
