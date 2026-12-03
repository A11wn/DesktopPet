import AppKit
import AVFoundation
import CoreImage

final class PetVideoView: NSView {
    let videoLayer = AVPlayerLayer()
    let player = AVPlayer()
    private var output: AVPlayerItemVideoOutput?
    private(set) var pixelBuffer: CVPixelBuffer?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var playbackGeneration = 0
    private var loopSeekPending = false
    private var initialSeekPending = false
    private var pendingEnd = false
    private var segmentStart = CMTime.zero
    private var segmentLoops = true
    private var completionHandler: (() -> Void)?
    private(set) var completedLoops = 0
    private(set) var playbackFinished = false
    var playbackEnabled = true

    // The previous decoded RGBA frame stays fixed in the new canvas while the
    // replacement item warms up. Only the requested interactions cross-fade it.
    private let transitionLayer = CALayer()
    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var transitionBuffer: CVPixelBuffer?
    private var transitionFrame = CGRect.zero
    private var transitionMirrored = false
    private var hasPreparedFrame = false
    private var transitionTimer: Timer?
    private var transitionDuration: Double = 0
    private var transitionElapsed: Double = 0
    private var transitionTickTime: CFTimeInterval = 0
    private var waitingForNewFrame = false
    private(set) var isTransitioning = false
    var geometry: PetVideoGeometry {
        didSet { positionVideoLayer() }
    }
    var mirrored = false {
        didSet { if oldValue != mirrored { positionVideoLayer() } }
    }

    private(set) var isPressing = false
    private(set) var dragging = false
    private var dragOffset = CGPoint.zero
    private var pressOrigin = CGPoint.zero
    private var pressMoved = false
    private var releasedWithoutMouseUpSince: TimeInterval?
    private let dragThreshold: CGFloat = 4
    var allowsDragging = true {
        didSet { if oldValue && !allowsDragging { finishDragging() } }
    }
    var onClick: ((CGPoint, TimeInterval) -> Void)?
    var onDragStart: ((CGPoint) -> Void)?
    var onDragMove: ((CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    var onPlaybackError: ((String) -> Void)?

    init(frame: NSRect, geometry: PetVideoGeometry) {
        self.geometry = geometry
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspect
        layer?.addSublayer(videoLayer)
        positionVideoLayer()
        transitionLayer.contentsGravity = .resizeAspect
        transitionLayer.isHidden = true
        layer?.addSublayer(transitionLayer)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("雪糕，可以按住拖动")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func positionVideoLayer() {
        let native = geometry.nativeFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.bounds = CGRect(origin: .zero, size: native.size)
        videoLayer.anchorPoint = CGPoint(x: (geometry.foot.x - native.minX) / native.width, y: 0.5)
        videoLayer.position = CGPoint(x: geometry.foot.x, y: native.midY)
        videoLayer.transform = CATransform3DMakeScale(mirrored ? -1 : 1, 1, 1)
        CATransaction.commit()
    }

    /// Keep the outgoing frame at its screen location, even if it is itself
    /// held from a previous clip and the next panel has different padding.
    func captureTransitionFrame(offset: CGPoint) {
        refreshAlpha()
        let useSnapshot = isTransitioning && (pixelBuffer == nil || videoLayer.opacity < transitionLayer.opacity)
        let buffer = useSnapshot ? transitionBuffer : pixelBuffer
        guard let buffer else { hasPreparedFrame = false; return }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = imageContext.createCGImage(image, from: image.extent) else {
            hasPreparedFrame = false
            return
        }
        let frame = (useSnapshot ? transitionFrame : geometry.frame(mirrored: mirrored))
            .offsetBy(dx: offset.x, dy: offset.y)
        if !useSnapshot { transitionMirrored = mirrored }
        transitionBuffer = buffer
        transitionFrame = frame
        hasPreparedFrame = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transitionLayer.contents = cgImage
        transitionLayer.transform = CATransform3DIdentity
        transitionLayer.frame = frame
        transitionLayer.transform = CATransform3DMakeScale(transitionMirrored ? -1 : 1, 1, 1)
        CATransaction.commit()
    }

    func load(url: URL, loops: Bool = true, start: Double = 0, end: Double? = nil,
              transitionDuration: Double = 0, preservingGesture: Bool = false,
              onCompletion: (() -> Void)? = nil) {
        if !preservingGesture { finishDragging() }
        playbackGeneration += 1
        let generation = playbackGeneration
        player.pause()
        transitionTimer?.invalidate()
        transitionTimer = nil
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        endObserver = nil
        statusObservation = nil

        // A zero-duration change still holds the old decoded frame until the new
        // video is ready, then switches directly without a blank frame.
        let showSnapshot = hasPreparedFrame
        hasPreparedFrame = false
        pixelBuffer = nil
        completedLoops = 0
        playbackFinished = false
        loopSeekPending = false
        initialSeekPending = true
        pendingEnd = false
        segmentLoops = loops
        completionHandler = onCompletion
        segmentStart = CMTime(seconds: start.isFinite ? max(0, start) : 0, preferredTimescale: 600)
        self.transitionDuration = transitionDuration.isFinite ? max(0, transitionDuration) : 0
        transitionElapsed = 0
        waitingForNewFrame = showSnapshot
        isTransitioning = showSnapshot
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transitionLayer.isHidden = !showSnapshot
        transitionLayer.opacity = 1
        videoLayer.opacity = showSnapshot ? 0 : 1
        CATransaction.commit()

        let item = AVPlayerItem(url: url)
        if let end, end.isFinite, end > segmentStart.seconds {
            item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
        }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        self.output = output
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self, weak item] _ in
                guard let self, let item, self.playbackGeneration == generation,
                      self.player.currentItem === item, !self.playbackFinished,
                      !self.loopSeekPending, !self.initialSeekPending else { return }
                // A queued end notification must not finish an action while the
                // user has hidden/paused the app or the screen is sleeping.
                if !self.playbackEnabled { self.pendingEnd = true; return }
                self.finishSegment(item: item, generation: generation)
            }
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item, self.playbackGeneration == generation,
                      self.player.currentItem === item else { return }
                if item.status == .failed {
                    self.clearTransition()
                    self.onPlaybackError?(item.error?.localizedDescription ?? "动画播放失败")
                } else if item.status == .readyToPlay && self.initialSeekPending {
                    self.seekToSegmentStart(item: item, generation: generation, initial: true)
                }
            }
        }
        player.replaceCurrentItem(with: item)
        if showSnapshot { startTransitionTimer(generation: generation) }
    }

    private func seekToSegmentStart(item: AVPlayerItem, generation: Int, initial: Bool) {
        player.seek(to: segmentStart, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] done in
            DispatchQueue.main.async {
                guard let self, let item, self.playbackGeneration == generation,
                      self.player.currentItem === item else { return }
                if initial { self.initialSeekPending = false } else { self.loopSeekPending = false }
                if done && self.playbackEnabled && !self.playbackFinished { self.player.play() }
            }
        }
    }

    private func finishSegment(item: AVPlayerItem, generation: Int) {
        guard playbackGeneration == generation, player.currentItem === item,
              !playbackFinished, !loopSeekPending else { return }
        pendingEnd = false
        completedLoops += 1
        guard segmentLoops else {
            playbackFinished = true
            player.pause()
            completionHandler?()
            return
        }
        loopSeekPending = true
        seekToSegmentStart(item: item, generation: generation, initial: false)
    }

    /// All visibility, user pause and system sleep paths should use this method.
    /// It freezes both the video clock and the short transition clock.
    func setPlaybackEnabled(_ enabled: Bool) {
        playbackEnabled = enabled
        transitionTickTime = CACurrentMediaTime()
        guard enabled else { player.pause(); return }
        if pendingEnd, let item = player.currentItem {
            finishSegment(item: item, generation: playbackGeneration)
        } else if !playbackFinished && !initialSeekPending && !loopSeekPending {
            player.play()
        }
    }

    private func startTransitionTimer(generation: Int) {
        transitionTickTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, self.playbackGeneration == generation else { return }
            let now = CACurrentMediaTime()
            let delta = min(0.1, max(0, now - self.transitionTickTime))
            self.transitionTickTime = now
            self.refreshAlpha()
            guard self.playbackEnabled else { return }
            if self.waitingForNewFrame {
                guard !self.initialSeekPending, self.pixelBuffer != nil,
                      self.videoLayer.isReadyForDisplay else { return }
                self.waitingForNewFrame = false
                self.transitionElapsed = 0
            } else {
                self.transitionElapsed += delta
            }
            let progress = self.transitionDuration > 0
                ? min(1, self.transitionElapsed / self.transitionDuration) : 1
            let eased = progress * progress * (3 - 2 * progress)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.videoLayer.opacity = Float(eased)
            self.transitionLayer.opacity = Float(1 - eased)
            CATransaction.commit()
            if progress >= 1 { self.clearTransition() }
        }
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
    }

    private func clearTransition() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        isTransitioning = false
        waitingForNewFrame = false
        hasPreparedFrame = false
        transitionBuffer = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transitionLayer.isHidden = true
        transitionLayer.contents = nil
        videoLayer.opacity = 1
        CATransaction.commit()
    }

    /// Read the decoded alpha so transparent canvas pixels never trap desktop clicks.
    /// This only reads this app's video, not the screen or other apps.
    func refreshAlpha() {
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time), let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            pixelBuffer = buffer
        }
    }

    func containsPet(at point: CGPoint) -> Bool {
        let current = alpha(at: point, buffer: pixelBuffer, frame: geometry.frame(mirrored: mirrored),
                            mirrored: mirrored) * videoLayer.opacity
        guard isTransitioning else { return current > 24 }
        // The old pose is drawn on top during a crossfade. A tap on its visible
        // silhouette still belongs to the cat while the new pose is warming up.
        let previous = alpha(at: point, buffer: transitionBuffer, frame: transitionFrame,
                             mirrored: transitionMirrored) * transitionLayer.opacity
        return previous + current * (1 - previous / 255) > 24
    }

    func isHead(at point: CGPoint) -> Bool {
        let frame = isTransitioning && transitionLayer.opacity > videoLayer.opacity
            ? transitionFrame : geometry.frame(mirrored: mirrored)
        return CGRect(x: frame.minX + frame.width * 0.20, y: frame.minY + frame.height * 0.48,
                      width: frame.width * 0.60, height: frame.height * 0.50).contains(point)
    }

    private func alpha(at point: CGPoint, buffer: CVPixelBuffer?, frame: CGRect, mirrored: Bool) -> Float {
        guard let buffer, let pixel = VideoHitGeometry.pixel(at: point, bounds: frame,
                  width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                  mirrored: mirrored) else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        return Float(base.load(fromByteOffset: pixel.y * CVPixelBufferGetBytesPerRow(buffer) + pixel.x * 4 + 3, as: UInt8.self))
    }

    override func mouseDown(with event: NSEvent) {
        finishDragging()
        refreshAlpha()
        guard let window, containsPet(at: convert(event.locationInWindow, from: nil)) else { return }
        isPressing = true
        let cursor = window.convertPoint(toScreen: event.locationInWindow)
        pressOrigin = cursor
        pressMoved = false
        dragOffset = CGPoint(x: cursor.x - window.frame.minX, y: cursor.y - window.frame.minY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPressing, let window else { return }
        let cursor = window.convertPoint(toScreen: event.locationInWindow)
        if distanceFromPress(cursor) >= dragThreshold { pressMoved = true }
        guard pressMoved, allowsDragging else { return }
        if !dragging {
            dragging = true
            onDragStart?(cursor)
        }
        // The action callback may replace the canvas while preserving the gesture.
        guard isPressing, dragging else { return }
        if let onDragMove { onDragMove(cursor) }
        else {
            let desired = CGRect(origin: CGPoint(x: cursor.x - dragOffset.x, y: cursor.y - dragOffset.y), size: window.frame.size)
            window.setFrame(WindowPlacement.constrained(desired, to: NSScreen.screens.map(\.visibleFrame), preferredPoint: cursor), display: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressing, let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let cursor = window.convertPoint(toScreen: event.locationInWindow)
        refreshAlpha()
        let clicked = !pressMoved && !dragging && distanceFromPress(cursor) < dragThreshold && containsPet(at: point)
        finishDragging()
        if clicked { onClick?(point, event.timestamp) }
    }

    private func distanceFromPress(_ point: CGPoint) -> CGFloat {
        hypot(point.x - pressOrigin.x, point.y - pressOrigin.y)
    }

    func cancelLostMouseUp(at now: TimeInterval) {
        guard isPressing else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            releasedWithoutMouseUpSince = nil
            return
        }
        // Hardware can report release before AppKit dispatches the queued
        // mouseUp. Allow it to deliver the click before cancelling a lost up.
        if let releasedAt = releasedWithoutMouseUpSince {
            if now - releasedAt >= 0.5 { finishDragging() }
        } else {
            releasedWithoutMouseUpSince = now
        }
    }

    /// Cancel a gesture after hiding, a Space change or an interrupted mouse
    /// sequence. Cancellation must never open a carrier or count as a head pat.
    func finishDragging() {
        let wasDragging = dragging
        releasedWithoutMouseUpSince = nil
        isPressing = false
        dragging = false
        pressMoved = false
        if wasDragging { onDragEnd?() }
    }

    func stop() {
        playbackGeneration += 1
        playbackFinished = true
        loopSeekPending = false
        initialSeekPending = false
        pendingEnd = false
        // Teardown must not invoke a drag-end action which would load a new item.
        isPressing = false
        dragging = false
        pressMoved = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        endObserver = nil
        pixelBuffer = nil
        output = nil
        completionHandler = nil
        clearTransition()
    }
}
