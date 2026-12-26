import AppKit

/// Accepts a gesture once, commits its care result, and plays the selected shot.
/// Observer callbacks describe activity without participating in settlement.
final class PetBehaviorController {
    private weak var lifecycle: PetLifecycleController?
    private let desktop: DesktopPetController
    private let catalog: AnimationCatalog
    private let folder: URL
    let overlay: PetInteractionOverlay
    private var model = PetBehaviorState()
    var activeAction: PetAction { model.action }
    var onPresentationChange: (() -> Void)?
    private var lastPresentedAction: PetAction = .idle
    private var lastPresentedBubble: String?
    private(set) var sleepPhase = "awake"
    var onInteraction: ((PetAction) -> Void)?
    var inNapCycle: Bool { activeAction == .sleep || activeAction == .wake }
    private var schedule = PetNapSchedule()
    private var sleepTaps = PetSleepTapSequence()
    var idleDurationProvider: () -> TimeInterval = { Double.random(in: PetNapSchedule.idleRange) } {
        didSet { schedule = PetNapSchedule(idleDurationProvider: idleDurationProvider) }
    }
    var uptimeProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime } {
        didSet { lastTick = uptimeProvider() }
    }
    var napDurationProvider: () -> TimeInterval = { Double.random(in: PetNapSchedule.napRange) }
    private var stage: GrowthStage
    private var adopted: Bool
    private var generation = 0
    private var lastTick: TimeInterval?
    private var activeClock: TimeInterval = 0
    private var nextWander: TimeInterval = 22
    private var nextBubble: TimeInterval = 100
    private var actionBegan: TimeInterval = 0
    private var destination: CGPoint?
    private var hoverBegan: TimeInterval?
    private var hoverLastSeen: TimeInterval = 0
    private var grabbedOffset = CGPoint.zero
    private var groundBeforeLift = CGPoint.zero
    private var liftOrigin = CGPoint.zero
    private var liftCursor = CGPoint.zero
    private var pickupElapsed: TimeInterval = 0
    var autonomousEnabled = true
    var mouseLocationProvider: () -> CGPoint = { NSEvent.mouseLocation }

    init(lifecycle: PetLifecycleController, catalog: AnimationCatalog, folder: URL, invisible: Bool) {
        self.lifecycle = lifecycle
        desktop = lifecycle.desktop
        self.catalog = catalog
        self.folder = folder
        stage = lifecycle.state.displayedStage
        adopted = lifecycle.state.adoption == .adopted
        overlay = PetInteractionOverlay(parent: desktop.panel, invisible: invisible)
        overlay.onAction = { [weak self] in self?.perform($0) }
        overlay.onUserInteraction = { [weak self] in self?.noteInteraction() }
        lastTick = uptimeProvider()
        desktop.onTick = { [weak self] _ in
            guard let self else { return }
            self.tick(now: self.uptimeProvider())
        }
        desktop.onActivityChanged = { [weak self] active in
            guard let self else { return }
            self.lastTick = active ? self.uptimeProvider() : nil
            self.lifecycle?.checkpoint()
            if !active {
                self.sleepTaps = PetSleepTapSequence()
                self.overlay.hide()
                self.hoverBegan = nil
            }
            self.onPresentationChange?()
        }
        desktop.onFrameChanged = { [weak self] in
            guard let self else { return }
            self.overlay.reposition(around: self.desktop.panel.frame)
        }
        desktop.video.onDragStart = { [weak self] in self?.beginLift(at: $0) }
        desktop.video.onDragMove = { [weak self] in self?.moveLift(to: $0) }
        desktop.video.onDragEnd = { [weak self] in self?.endLift() }
        refreshOverlay()
    }

    func refreshLifecycle() {
        guard let lifecycle else { return }
        let wasAdopted = adopted
        let changed = stage != lifecycle.state.displayedStage || adopted != (lifecycle.state.adoption == .adopted)
        stage = lifecycle.state.displayedStage
        adopted = lifecycle.state.adoption == .adopted
        if changed && adopted {
            desktop.video.finishDragging()
            if inNapCycle {
                // A synchronized skin change may replace the footage while the
                // same nap continues. Older clip completions must be ignored.
                generation += 1
                if activeAction == .wake { playWake() }
                else if sleepPhase == "sleeping" { playSleepLoop() }
                else { playEntering() }
            } else {
                if !wasAdopted { noteInteraction() }
                returnToIdle(smooth: false)
            }
        }
        refreshOverlay()
    }

    /// A replacement save can move from any activity back to either carrier
    /// phase. No delayed completion from the previous pet may switch its clip.
    func resetAfterInheritance() {
        guard let lifecycle else { return }
        desktop.video.finishDragging()
        generation += 1
        model.complete()
        sleepPhase = "awake"
        sleepTaps = PetSleepTapSequence()
        schedule = PetNapSchedule(idleDurationProvider: idleDurationProvider)
        lastTick = uptimeProvider()
        hoverBegan = nil
        destination = nil
        nextWander = activeClock + Double.random(in: 18...35)
        stage = lifecycle.state.displayedStage
        adopted = lifecycle.state.adoption == .adopted
        overlay.suspendForSleep()
        refreshOverlay()
    }

    @discardableResult
    func perform(_ action: PetAction, userInitiated: Bool = true) -> Bool {
        guard let lifecycle, adopted, desktop.canReceivePointerInput else { return false }
        guard !userInitiated || (action != .sleep && action != .wake) else { return false }
        if inNapCycle && !(sleepPhase == "sleeping" && action == .wake) { return false }
        guard action.isUnlocked(in: lifecycle.state) else {
            say("Lv.\(action.requiredLevel) 就可以\(action.title)啦")
            return false
        }
        if action == .wardrobe || action == .chat {
            guard activeAction != .lift else { return false }
            say(action == .wardrobe ? "新衣柜与抽奖池正在打包路上～" : "悄悄话还在准备，先陪人待一会儿～")
            if userInitiated { noteInteraction() }
            return true
        }
        guard model.request(action, lifecycle: lifecycle.state) else { return false }
        let previousUnlock = lifecycle.state.highestUnlockedLevel
        var careDelta = 0
        do {
            if userInitiated, let interaction = action.careInteraction {
                careDelta = try lifecycle.recordInteraction(interaction)
            }
        } catch {
            returnToIdle(smooth: false)
            lifecycle.onError?(error.localizedDescription)
            return false
        }
        // A scored action may change stage, which loads the new idle shot.
        // Restore its accepted intent without charging a second time.
        if activeAction != action {
            guard model.request(action, lifecycle: lifecycle.state) else { return false }
        }
        generation += 1
        let token = generation
        actionBegan = activeClock
        if userInitiated {
            if action == .pet { restartIdleTimer() } else { noteInteraction() }
        }
        hoverBegan = nil
        overlay.hide()
        switch action {
        case .idle: returnToIdle(smooth: false)
        case .sleep: playEntering()
        case .wake: playWake()
        case .walk, .chase:
            sleepPhase = "awake"
            // Switching from wandering to chasing uses the same walking loop.
            if desktop.currentShot.id != action.shotID(for: stage) { play(action, loops: true) }
            if action == .walk {
                chooseDestination()
            } else {
                trackCursor(at: mouseLocationProvider())
            }
        case .lift: break // The gesture path supplies a neck anchor and stable loop.
        default:
            sleepPhase = "awake"
            let smooth = action == .pet || (action == .affection && stage == .kitten)
            let originalGround = desktop.groundAnchor
            play(action, loops: false, smooth: smooth, completion: { [weak self] in
                guard let self, self.generation == token else { return }
                self.returnToIdle(smooth: smooth, groundAnchor: originalGround,
                                  preservingGesture: action == .pet && self.desktop.video.isPressing)
            })
            if action == .affection && stage == .kitten { say("蹭蹭人～") }
        }
        if action.careInteraction != nil { onInteraction?(action) }
        refreshOverlay()
        if userInitiated, action.careInteraction != nil {
            overlay.showInteractionFeedback(for: action, delta: careDelta, around: desktop.panel.frame)
            // The committed delta excludes any midnight decay that preceded this action.
            let settledScore = lifecycle.state.intimacy - careDelta
            if !showLevelUp(from: settledScore, previousUnlock: previousUnlock) {
                switch action {
                case .pet: say(careDelta > 0 ? "咪喜欢被摸摸" : "还想再贴贴～")
                case .feed: say("喵呜，好香～")
                case .water: say("咕嘟，咕嘟～")
                case .play: say("小球滚到哪里去啦？")
                case .chase: say("来追人的小光标啦")
                default: break
                }
            }
        }
        return true
    }

    @discardableResult
    func showLevelUp(from previousScore: Int, previousUnlock: Int) -> Bool {
        guard let state = lifecycle?.state,
              let message = PetBehaviorState.levelUpMessage(from: previousScore, previousUnlock: previousUnlock,
                                                           to: state) else { return false }
        overlay.showBubble(message, around: desktop.panel.frame, duration: 6, isLevelUp: true)
        notifyPresentationChange()
        return true
    }

    /// A menu action or drag breaks consecutive body taps.
    func noteInteraction() {
        sleepTaps = PetSleepTapSequence()
        guard adopted, !inNapCycle else { return }
        restartIdleTimer()
    }

    private func restartIdleTimer() {
        schedule.recordInteraction()
        lastTick = uptimeProvider()
    }

    /// The video has already checked both alpha hit testing and click-vs-drag.
    func handleBodyClick(onHead: Bool, timestamp: TimeInterval?) {
        guard adopted, desktop.canReceivePointerInput else { return }
        if inNapCycle {
            if sleepPhase == "sleeping" { _ = perform(.wake, userInitiated: false) }
            return
        }
        switch activeAction {
        case .idle, .walk, .pet:
            if sleepTaps.acceptTap(at: timestamp ?? uptimeProvider()) {
                _ = perform(.sleep, userInitiated: false)
                return
            }
        default:
            sleepTaps = PetSleepTapSequence()
        }
        // A head-pat clip can refuse a replay. The tap has already counted.
        if !onHead || !perform(.pet) { restartIdleTimer() }
    }

    private func playEntering() {
        guard let shot = shot(for: .sleep) else { return }
        sleepTaps = PetSleepTapSequence()
        sleepPhase = "entering"
        let token = generation
        overlay.suspendForSleep()
        lifecycle?.updateInteraction()
        play(.sleep, loops: false, end: AnimationPlaybackProfile.forShot(shot).sleepStart) { [weak self] in
            guard let self, self.generation == token, self.activeAction == .sleep else { return }
            self.sleepPhase = "sleeping"
            self.schedule.beginNap(duration: self.napDurationProvider())
            self.lastTick = self.uptimeProvider()
            self.playSleepLoop()
            self.lifecycle?.updateInteraction()
            self.onPresentationChange?()
        }
    }

    private func playSleepLoop() {
        guard let shot = shot(for: .sleep) else { return }
        let profile = AnimationPlaybackProfile.forShot(shot)
        // A press begun during entry cannot become a wake click on release.
        play(.sleep, loops: true, start: profile.sleepStart ?? 4, end: profile.wakeStart ?? 6)
    }

    private func playWake() {
        guard let shot = shot(for: .wake) else { return }
        let token = generation
        sleepPhase = "waking"
        overlay.suspendForSleep()
        lifecycle?.updateInteraction()
        play(.wake, loops: false, start: AnimationPlaybackProfile.forShot(shot).wakeStart ?? 6) { [weak self] in
            guard let self, self.generation == token, self.activeAction == .wake else { return }
            self.schedule.finishNap()
            self.lastTick = self.uptimeProvider()
            self.returnToIdle(smooth: false)
            self.lifecycle?.updateInteraction()
        }
    }

    private func shot(for action: PetAction) -> AnimationCatalog.Shot? {
        guard let id = action.shotID(for: stage) else { return nil }
        return catalog.shots.first { $0.id == id }
    }

    private func play(_ action: PetAction, loops: Bool, start: Double? = nil, end: Double? = nil,
                      smooth: Bool = false, preservingGesture: Bool = false,
                      groundAnchor: CGPoint? = nil, completion: (() -> Void)? = nil) {
        guard let shot = shot(for: action) else { lifecycle?.onError?("雪糕的动作资源不完整，请重新构建应用。"); return }
        let profile = AnimationPlaybackProfile.forShot(shot)
        let segment = [.walk, .chase, .lift].contains(action)
        desktop.present(shot: shot, url: folder.appendingPathComponent(shot.file), loops: loops,
            start: start ?? (segment ? profile.loopStart : 0), end: end ?? (segment ? profile.loopEnd : nil),
            transitionDuration: smooth ? 0.24 : 0, preservingGesture: preservingGesture,
            groundAnchor: groundAnchor, onCompletion: completion)
    }

    private func returnToIdle(smooth: Bool, groundAnchor: CGPoint? = nil, preservingGesture: Bool = false) {
        generation += 1
        model.complete()
        sleepPhase = "awake"
        destination = nil
        play(.idle, loops: true, smooth: smooth, preservingGesture: preservingGesture, groundAnchor: groundAnchor)
        nextWander = activeClock + Double.random(in: 18...35)
        refreshOverlay()
        desktop.savePosition()
    }

    private func beginLift(at cursor: CGPoint) {
        guard let lifecycle, adopted, desktop.canReceivePointerInput, !inNapCycle,
              model.request(.lift, lifecycle: lifecycle.state), let shot = shot(for: .lift) else { return }
        generation += 1
        noteInteraction()
        groundBeforeLift = desktop.groundAnchor
        let previousNeck = desktop.neckAnchor
        overlay.hide()
        hoverBegan = nil
        let profile = AnimationPlaybackProfile.forShot(shot)
        let neck = CGPoint(x: profile.neck.x * profile.scale,
                           y: (shot.size[1] - profile.neck.y) * profile.scale)
        let liftedGround = CGPoint(x: previousNeck.x + (profile.foot.x - profile.neck.x) * profile.scale,
                                   y: previousNeck.y + (profile.neck.y - profile.foot.y) * profile.scale)
        play(.lift, loops: true, smooth: true, preservingGesture: true, groundAnchor: liftedGround)
        // Blend the initial grab offset out during pickup; after 0.24s the neck
        // follows the pointer exactly (except screen-edge clamping).
        grabbedOffset = CGPoint(x: cursor.x - desktop.panel.frame.minX - neck.x,
                                y: cursor.y - desktop.panel.frame.minY - neck.y)
        liftOrigin = desktop.panel.frame.origin
        liftCursor = cursor
        pickupElapsed = 0
        sleepPhase = "awake"
        refreshOverlay()
    }

    private func moveLift(to cursor: CGPoint) {
        guard activeAction == .lift, let shot = shot(for: .lift) else { return }
        liftCursor = cursor
        let p = AnimationPlaybackProfile.forShot(shot)
        let neck = CGPoint(x: p.neck.x * p.scale, y: (shot.size[1] - p.neck.y) * p.scale)
        let remaining = CGFloat(max(0, 1 - pickupElapsed / 0.24))
        desktop.move(to: CGPoint(x: cursor.x - grabbedOffset.x * remaining - neck.x,
                                 y: cursor.y - grabbedOffset.y * remaining - neck.y), preferredPoint: cursor)
    }

    private func endLift() {
        guard activeAction == .lift else { desktop.savePosition(); return }
        noteInteraction()
        let delta = CGPoint(x: desktop.panel.frame.minX - liftOrigin.x, y: desktop.panel.frame.minY - liftOrigin.y)
        let anchor = CGPoint(x: groundBeforeLift.x + delta.x, y: groundBeforeLift.y + delta.y)
        returnToIdle(smooth: true, groundAnchor: anchor, preservingGesture: true)
    }

    private func chooseDestination() {
        destination = nil
        let frame = desktop.motionFrame
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) })?.visibleFrame else { return }
        let left = max(0, frame.minX - screen.minX)
        let right = max(0, screen.maxX - frame.maxX)
        let goRight = left < 1 || (right >= 1 && Bool.random())
        let distance = min(CGFloat.random(in: 45...220), goRight ? right : left)
        let targetX = frame.minX + (goRight ? distance : -distance)
        destination = CGPoint(x: targetX, y: frame.minY)
        // S04/S12/S21 face left in the source. Keep this orientation for the whole leg.
        desktop.video.mirrored = targetX > frame.minX
    }

    private func trackCursor(at cursor: CGPoint) {
        let frame = desktop.motionFrame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) })?.visibleFrame,
              screen.contains(cursor) else {
            destination = nil
            return
        }
        let desired = CGRect(x: cursor.x - frame.width / 2, y: cursor.y - frame.height / 2,
                             width: frame.width, height: frame.height)
        destination = desired.origin
        let reachableX = WindowPlacement.constrained(desired, to: [screen]).minX
        desktop.video.mirrored = PetMovement.chaseMirrored(dx: reachableX - frame.minX,
                                                           currentlyMirrored: desktop.video.mirrored)
    }

    private func tick(now: TimeInterval) {
        overlay.tick(now: now)
        notifyPresentationChange()
        let effectiveElapsed = lastTick.map { max(0, now - $0) } ?? 0
        let elapsed = min(0.1, effectiveElapsed) // movement interpolation only
        lastTick = now
        guard let lifecycle, adopted, desktop.video.playbackEnabled else { return }
        if inNapCycle {
            hoverBegan = nil
            if sleepPhase == "sleeping" && desktop.video.player.timeControlStatus == .playing {
                schedule.advanceNap(by: effectiveElapsed)
                if schedule.shouldWake { _ = perform(.wake, userInitiated: false) }
            }
            return
        }
        activeClock += effectiveElapsed
        schedule.advanceAwake(by: effectiveElapsed)
        if autonomousEnabled, schedule.shouldFallAsleep, [.idle, .walk].contains(activeAction),
           !desktop.video.isPressing {
            _ = perform(.sleep, userInitiated: false)
            return
        }
        if activeAction == .lift {
            pickupElapsed += elapsed
            moveLift(to: liftCursor)
        }
        let cursor = mouseLocationProvider()
        let point = desktop.video.convert(desktop.panel.convertPoint(fromScreen: cursor), from: nil)
        var overBody = false
        if desktop.video.bounds.contains(point) {
            desktop.video.refreshAlpha()
            overBody = desktop.video.containsPet(at: point)
        }
        let hovering = overBody || (overlay.isVisible && overlay.contains(screenPoint: cursor))
        if hovering && !desktop.video.isPressing && activeAction != .chase {
            if hoverBegan == nil { hoverBegan = now }
            hoverLastSeen = now
            if activeAction == .walk { returnToIdle(smooth: false) }
            if now - (hoverBegan ?? now) >= 0.35 { overlay.show(around: desktop.panel.frame) }
        } else {
            hoverBegan = nil
            if now - hoverLastSeen > 0.65 { overlay.hide() }
        }
        if activeAction == .walk && desktop.video.isPressing { return }
        if activeAction == .walk || activeAction == .chase {
            if activeAction == .chase { trackCursor(at: cursor) }
            if let target = destination {
                let frame = desktop.motionFrame
                let distance = hypot(target.x - frame.minX, target.y - frame.minY)
                if distance > (activeAction == .chase ? 28 : 1) {
                    let next = PetMovement.step(from: frame, to: target, speed: activeAction == .chase ? 75 : 24,
                                                delta: elapsed, screens: NSScreen.screens.map(\.visibleFrame))
                    desktop.move(to: next.origin)
                } else if activeAction == .walk { returnToIdle(smooth: false) }
            }
            if activeClock - actionBegan > (activeAction == .chase ? 15 : 12) { returnToIdle(smooth: false) }
        }
        guard autonomousEnabled, activeAction == .idle, !hovering, !desktop.video.isPressing,
              !desktop.video.isTransitioning else { return }
        if activeClock >= nextWander {
            nextWander = activeClock + Double.random(in: 18...35)
            if Bool.random() { _ = perform(.walk, userInitiated: false) }
        }
        if activeClock >= nextBubble {
            if PetBehaviorState.bubblesAllowed(lifecycle.state) {
                say(["咪在这里陪着人！", "忙完了，记得伸个懒腰呀！", "有人在，今天也很安心！", "偷偷看人一眼～"].randomElement()!)
            }
            nextBubble = activeClock + Double.random(in: 100...180)
        }
    }

    private func say(_ text: String) {
        overlay.showBubble(text, around: desktop.panel.frame, duration: 3.5)
        notifyPresentationChange()
    }

    private func notifyPresentationChange() {
        guard activeAction != lastPresentedAction || overlay.displayedBubble != lastPresentedBubble else { return }
        lastPresentedAction = activeAction
        lastPresentedBubble = overlay.displayedBubble
        onPresentationChange?()
    }

    private func refreshOverlay() {
        guard let lifecycle else { return }
        overlay.update(lifecycle: lifecycle.state, action: activeAction)
        notifyPresentationChange()
    }

    func stop() {
        generation += 1
        overlay.stop()
        desktop.onTick = nil
        desktop.onActivityChanged = nil
        desktop.onFrameChanged = nil
        desktop.video.onDragStart = nil
        desktop.video.onDragMove = nil
        desktop.video.onDragEnd = nil
    }
}
