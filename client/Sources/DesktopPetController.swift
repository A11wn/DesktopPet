import AppKit

final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func accessibilityPerformRaise() -> Bool {
        // Support assistive pointing tools without promoting the desktop level
        // or stealing the keyboard focus from the user's current application.
        if isVisible { orderFrontRegardless() }
        return true
    }
}

final class DesktopPetController: NSObject {
    let panel: PetPanel
    let video: PetVideoView
    private(set) var currentShot: AnimationCatalog.Shot
    private var hitTimer: Timer?
    private var revealTimer: Timer?
    private(set) var pinned = false
    private(set) var hidden = false
    private(set) var paused = false
    private var observers: [NSObjectProtocol] = []
    private let preferences: UserDefaults?
    var onTick: ((TimeInterval) -> Void)?
    var onActivityChanged: ((Bool) -> Void)?
    var onFrameChanged: (() -> Void)?
    private var requestedOrigin = CGPoint.zero
    var motionFrame: CGRect { CGRect(origin: requestedOrigin, size: panel.frame.size) }
    private var systemSleeping = false
    private var screenSleeping = false
    private var sessionInactive = false
    private var suspended: Bool { systemSleeping || screenSleeping || sessionInactive }
    var canReceivePointerInput: Bool { !hidden && !suspended }

    init(shot: AnimationCatalog.Shot, url: URL, preferences: UserDefaults?,
         prominentlyPlaced: Bool = false, initiallyPinned: Bool = false, invisible: Bool = false) {
        self.preferences = preferences
        let shot = Self.calibrated(shot)
        currentShot = shot
        let geometry = Self.videoGeometry(for: shot)
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var frame = CGRect(x: screen.midX - geometry.panelSize.width / 2, y: screen.minY + 24,
                           width: geometry.panelSize.width, height: geometry.panelSize.height)
        if prominentlyPlaced {
            frame.origin.y = screen.midY - frame.height / 2
        } else if let position = preferences?.array(forKey: "petWindowOrigin") as? [Double], position.count == 2, position.allSatisfy(\.isFinite) {
            frame.origin = CGPoint(x: position[0], y: position[1])
        }
        frame = WindowPlacement.constrained(WindowPlacement.pixelAligned(frame), to: NSScreen.screens.map(\.visibleFrame))
        requestedOrigin = frame.origin
        panel = PetPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        video = PetVideoView(frame: CGRect(origin: .zero, size: frame.size), geometry: geometry)
        super.init()
        panel.title = "雪糕"
        panel.setAccessibilitySubrole(.standardWindow)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        if invisible { panel.alphaValue = 0 }
        panel.contentView = video
        video.autoresizingMask = [.width, .height]
        video.onDragEnd = { [weak self] in self?.savePosition() }
        setPinned(initiallyPinned)
        panel.orderFrontRegardless()
        video.load(url: url)
        updatePlayback()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.constrainToScreens() })
        let workspaceEvents: [(Notification.Name, ReferenceWritableKeyPath<DesktopPetController, Bool>, Bool)] = [
            (NSWorkspace.willSleepNotification, \.systemSleeping, true),
            (NSWorkspace.didWakeNotification, \.systemSleeping, false),
            (NSWorkspace.screensDidSleepNotification, \.screenSleeping, true),
            (NSWorkspace.screensDidWakeNotification, \.screenSleeping, false),
            (NSWorkspace.sessionDidResignActiveNotification, \.sessionInactive, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, \.sessionInactive, false)
        ]
        for (name, flag, value) in workspaceEvents {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self[keyPath: flag] = value
                self.updatePlayback()
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.video.finishDragging()
            self.updateHitTesting()
        })
    }

    /// Keep the accepted footage's ground anchor fixed when the body/canvas changes.
    func present(shot: AnimationCatalog.Shot, url: URL, loops: Bool = true,
                 start: Double = 0, end: Double? = nil, transitionDuration: Double = 0,
                 preservingGesture: Bool = false, groundAnchor: CGPoint? = nil,
                 onCompletion: (() -> Void)? = nil) {
        if !preservingGesture { video.finishDragging() }
        let shot = Self.calibrated(shot)
        let geometry = Self.videoGeometry(for: shot)
        let oldFrame = panel.frame
        var desired = WindowPlacement.replacingCanvas(oldFrame, oldFoot: video.geometry.foot,
                                                       newSize: geometry.panelSize, newFoot: geometry.foot)
        if let anchor = groundAnchor { desired.origin = CGPoint(x: anchor.x - geometry.foot.x, y: anchor.y - geometry.foot.y) }
        let frame = WindowPlacement.constrained(WindowPlacement.pixelAligned(desired), to: NSScreen.screens.map(\.visibleFrame))
        video.captureTransitionFrame(offset: CGPoint(x: oldFrame.minX - frame.minX, y: oldFrame.minY - frame.minY))
        video.geometry = geometry
        video.mirrored = false
        currentShot = shot
        panel.setFrame(frame, display: true)
        requestedOrigin = panel.frame.origin
        video.load(url: url, loops: loops, start: start, end: end,
                   transitionDuration: transitionDuration, preservingGesture: preservingGesture, onCompletion: onCompletion)
        updatePlayback()
        onFrameChanged?()
        if !preservingGesture { savePosition() }
    }

    private static func calibrated(_ shot: AnimationCatalog.Shot) -> AnimationCatalog.Shot {
        let profile = AnimationPlaybackProfile.forShot(shot)
        return AnimationCatalog.Shot(id: shot.id, file: shot.file, name: shot.name, stage: shot.stage,
            sha256: shot.sha256, size: shot.size, foot: [profile.foot.x, profile.foot.y], scale: profile.scale,
            geometryStatus: shot.geometryStatus, duration: shot.duration)
    }

    private static func videoGeometry(for shot: AnimationCatalog.Shot) -> PetVideoGeometry {
        PetVideoGeometry(canvas: shot.canvasSize, footOffset: shot.footOffset,
                         supportsMirroring: ["S04", "S12", "S21"].contains(shot.id))
    }

    var groundAnchor: CGPoint {
        CGPoint(x: panel.frame.minX + video.geometry.foot.x, y: panel.frame.minY + video.geometry.foot.y)
    }

    var neckAnchor: CGPoint {
        let profile = AnimationPlaybackProfile.forShot(currentShot)
        let local = CGPoint(x: profile.neck.x * profile.scale, y: (currentShot.size[1] - profile.neck.y) * profile.scale)
        let displayed = video.geometry.displayedPoint(local, mirrored: video.mirrored)
        return CGPoint(x: panel.frame.minX + displayed.x, y: panel.frame.minY + displayed.y)
    }

    func move(to origin: CGPoint, preferredPoint: CGPoint? = nil) {
        let desired = WindowPlacement.constrained(CGRect(origin: origin, size: panel.frame.size),
            to: NSScreen.screens.map(\.visibleFrame), preferredPoint: preferredPoint)
        requestedOrigin = desired.origin
        panel.setFrame(WindowPlacement.pixelAligned(desired), display: true)
        onFrameChanged?()
    }

    func setPinned(_ value: Bool) {
        pinned = value
        updateWindowLevel()
    }

    private func updateWindowLevel() {
        let raised = pinned || revealTimer != nil
        panel.level = raised ? .floating : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = raised
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications, .fullScreenDisallowsTiling]
            : [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone, .fullScreenDisallowsTiling]
        if !hidden { panel.orderFrontRegardless() }
        onFrameChanged?()
    }

    /// Make the existing cat findable above the user's windows without changing
    /// its saved position, adopting again, or turning on the pin preference.
    func reveal() {
        let screens = NSScreen.screens
        if !screens.isEmpty && !screens.contains(where: { $0.visibleFrame.contains(panel.frame) }) {
            constrainToScreens()
        }
        revealTimer?.invalidate()
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            self?.revealTimer = nil
            self?.updateWindowLevel()
        }
        revealTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateWindowLevel()
        setHidden(false)
    }

    func setHidden(_ value: Bool) {
        hidden = value
        if value { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        updatePlayback()
    }

    func setPaused(_ value: Bool) { paused = value; updatePlayback() }
    private func updatePlayback() {
        let enabled = !(hidden || paused || suspended)
        let wasEnabled = video.playbackEnabled
        video.setPlaybackEnabled(enabled)
        if enabled != wasEnabled { onActivityChanged?(enabled) }
        if hidden || suspended {
            video.finishDragging()
            panel.ignoresMouseEvents = true
            hitTimer?.invalidate()
            hitTimer = nil
        } else if hitTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.updateHitTesting() }
            timer.tolerance = 0.005
            RunLoop.main.add(timer, forMode: .common)
            hitTimer = timer
            updateHitTesting()
        }
    }

    func recenter() {
        guard let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: screen.midX - panel.frame.width / 2, y: screen.minY + 24))
        requestedOrigin = panel.frame.origin
        setHidden(false)
        savePosition()
        onFrameChanged?()
    }

    private func constrainToScreens() {
        video.finishDragging()
        panel.setFrame(WindowPlacement.constrained(panel.frame, to: NSScreen.screens.map(\.visibleFrame)), display: true)
        requestedOrigin = panel.frame.origin
        savePosition()
        onFrameChanged?()
    }

    func savePosition() {
        preferences?.set([Double(panel.frame.minX), Double(panel.frame.minY)], forKey: "petWindowOrigin")
    }

    private func updateHitTesting() {
        guard !hidden, !suspended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        onTick?(now)
        video.cancelLostMouseUp(at: now)
        if video.isPressing { return }
        let point = video.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        guard video.bounds.contains(point) else { panel.ignoresMouseEvents = true; return }
        // Avoid copying decoded frames while the pointer is elsewhere.
        video.refreshAlpha()
        panel.ignoresMouseEvents = !video.containsPet(at: point)
    }

    func stop() {
        revealTimer?.invalidate()
        revealTimer = nil
        onTick = nil
        onActivityChanged = nil
        onFrameChanged = nil
        hitTimer?.invalidate()
        hitTimer = nil
        video.stop()
        panel.orderOut(nil)
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }
}
