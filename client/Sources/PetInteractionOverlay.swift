import AppKit

/// A small nonactivating ring of controls. Its empty canvas and speech bubbles
/// always pass clicks through; only the visible buttons intercept the pointer.
final class PetInteractionOverlay: NSObject {
    private weak var parent: NSPanel?
    private let panel: PetOverlayPanel
    private let canvas: PetOverlayCanvas
    private let bubble: PetSpeechView
    private let feedback: PetInteractionFeedbackView
    private var buttons: [PetOverlayButton] = []
    private var lifecycle = PetLifecycleState()
    private var currentAction: PetAction = .idle
    private var petFrame = CGRect.zero
    private var ringVisible = false
    private var bubbleDeadline: TimeInterval = 0
    private var showingLevelUp = false
    private var feedbackBegan: TimeInterval?
    private var activeMenu: NSMenu?
    private let invisible: Bool
    var onAction: ((PetAction) -> Void)?
    var onUserInteraction: (() -> Void)?
    private var acceptsInteraction: Bool {
        lifecycle.adoption == .adopted && currentAction != .sleep && currentAction != .wake
    }
    private static let choices: [(action: PetAction?, title: String, symbol: String)] = [
        (.feed, "喂食", "fork.knife"), (.water, "添水", "drop.fill"),
        (.play, "玩球", "tennisball.fill"), (nil, "更多", "ellipsis")
    ]
    private(set) var displayedBubble: String?
    var displayedAffectionDelta: Int? { feedback.isHidden ? nil : feedback.delta }
    var displaysFeedbackHeart: Bool { !feedback.isHidden && feedback.showsHeart }
    var isVisible: Bool { ringVisible && panel.isVisible }
    var actionTitles: [String] { buttons.map(\.title) }
    var actionFrames: [CGRect] { buttons.map { $0.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) } }
    var feedbackFrame: CGRect { feedback.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) }

    init(parent: NSPanel, invisible: Bool = false) {
        self.parent = parent
        self.invisible = invisible
        panel = PetOverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        canvas = PetOverlayCanvas(frame: .zero)
        bubble = PetSpeechView(frame: .zero)
        feedback = PetInteractionFeedbackView(frame: .zero)
        super.init()
        panel.title = "雪糕的小动作"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.contentView = canvas
        if invisible { panel.alphaValue = 0 }
        canvas.autoresizingMask = [.width, .height]
        bubble.isHidden = true
        canvas.addSubview(bubble)
        bubble.identifier = NSUserInterfaceItemIdentifier("desktop-speech-bubble")
        feedback.identifier = NSUserInterfaceItemIdentifier("desktop-interaction-feedback")
        feedback.isHidden = true
        canvas.addSubview(feedback)
        for index in Self.choices.indices {
            let button = PetOverlayButton(frame: CGRect(x: 0, y: 0, width: 64, height: 48))
            button.tag = index
            button.target = self
            button.action = #selector(activate(_:))
            button.isHidden = true
            canvas.addSubview(button)
            buttons.append(button)
        }
        canvas.buttons = buttons
        update(lifecycle: lifecycle, action: .idle)
    }

    func update(lifecycle: PetLifecycleState, action: PetAction) {
        self.lifecycle = lifecycle
        currentAction = action
        for (choice, button) in zip(Self.choices, buttons) {
            button.choice = choice.action
            let required = choice.action?.requiredLevel ?? 0
            let unlocked = lifecycle.highestUnlockedLevel >= required
            button.isEnabled = acceptsInteraction && unlocked
            button.title = unlocked ? choice.title : "\(choice.title) Lv.\(required)"
            button.font = .systemFont(ofSize: unlocked ? 10.5 : 9, weight: .medium)
            button.image = NSImage(systemSymbolName: unlocked ? choice.symbol : "lock.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
            button.toolTip = unlocked ? choice.title : "Lv.\(required) 解锁\(choice.title)"
            button.setAccessibilityLabel(button.toolTip)
        }
        if !acceptsInteraction { suspendForSleep() }
    }

    func show(around petFrame: CGRect) {
        guard acceptsInteraction else { return }
        ringVisible = true
        buttons.forEach { $0.isHidden = false }
        reposition(around: petFrame)
        synchronizeWindow()
    }

    /// Hide the controls without removing a short response bubble already shown.
    func hide() {
        ringVisible = false
        buttons.forEach { $0.isHidden = true }
        reposition(around: petFrame)
        synchronizeWindow()
    }

    func reposition(around petFrame: CGRect) {
        self.petFrame = petFrame
        guard petFrame.width > 0, petFrame.height > 0 else { return }
        let sideX = max(120, petFrame.width / 2 + 40)
        let upperY = petFrame.minY + petFrame.height * 0.76
        let lowerY = petFrame.minY + petFrame.height * 0.30
        let centers = [
            CGPoint(x: petFrame.midX - sideX, y: upperY),
            CGPoint(x: petFrame.midX - sideX, y: lowerY),
            CGPoint(x: petFrame.midX + sideX, y: upperY),
            CGPoint(x: petFrame.midX + sideX, y: lowerY)
        ]
        var screenRects = centers.map { CGRect(x: $0.x - 32, y: $0.y - 24, width: 64, height: 48) }
        let screen = NSScreen.screens.first { $0.visibleFrame.contains(CGPoint(x: petFrame.midX, y: petFrame.midY)) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? petFrame.insetBy(dx: -300, dy: -300)
        // Near a display edge, reflow into a compact cluster above or below the
        // pet. Sliding the whole ring sideways would otherwise cover its body.
        let union = screenRects.dropFirst().reduce(screenRects[0]) { $0.union($1) }
        if !screen.insetBy(dx: 4, dy: 4).contains(union) {
            let clusterWidth: CGFloat = 136
            let clusterHeight: CGFloat = 104
            let clusterX = min(max(petFrame.midX - clusterWidth / 2, screen.minX + 4), screen.maxX - clusterWidth - 4)
            let above = screen.maxY - petFrame.maxY
            let below = petFrame.minY - screen.minY
            let clusterY = above >= clusterHeight + 12 || above >= below
                ? min(petFrame.maxY + 8, screen.maxY - clusterHeight - 4)
                : max(screen.minY + 4, petFrame.minY - clusterHeight - 8)
            screenRects = buttons.indices.map { index in
                CGRect(x: clusterX + CGFloat(index / 2) * 72,
                       y: clusterY + CGFloat(1 - index % 2) * 56, width: 64, height: 48)
            }
        }
        let safe = screen.insetBy(dx: 4, dy: 4)
        let occupied = ringVisible ? screenRects : []
        let bubbleRect = bubbleFrame(size: bubble.preferredSize, around: petFrame, obstacles: occupied, within: safe)
        var effectRect = CGRect(x: petFrame.midX - 42, y: petFrame.maxY - 65, width: 84, height: 70)
        effectRect.origin.x = min(max(effectRect.minX, safe.minX), safe.maxX - effectRect.width)
        effectRect.origin.y = min(max(effectRect.minY, safe.minY), safe.maxY - effectRect.height)
        var frame = petFrame
        if ringVisible { frame = screenRects.reduce(frame) { $0.union($1) } }
        if displayedBubble != nil { frame = frame.union(bubbleRect) }
        if feedbackBegan != nil { frame = frame.union(effectRect) }
        panel.setFrame(frame, display: true)
        for (index, rect) in screenRects.enumerated() {
            buttons[index].frame = rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        bubble.frame = bubbleRect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        feedback.frame = effectRect.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// Prefer the space above the cat, and keep the bubble clear of the ring at screen edges.
    private func bubbleFrame(size: CGSize, around pet: CGRect, obstacles: [CGRect],
                             within screen: CGRect) -> CGRect {
        let occupied = obstacles + [pet]
        let all = occupied.reduce(pet) { $0.union($1) }
        let x = min(max(pet.midX - size.width / 2, screen.minX), screen.maxX - size.width)
        let belowPet = CGRect(x: x, y: pet.minY - size.height - 10, width: size.width, height: size.height)
        let aboveAll = CGRect(x: x, y: all.maxY + 10, width: size.width, height: size.height)
        let belowAll = CGRect(x: x, y: all.minY - size.height - 10, width: size.width, height: size.height)
        let abovePet = CGRect(x: x, y: pet.maxY + 10, width: size.width, height: size.height)
        let y = min(max(pet.midY - size.height / 2, screen.minY), screen.maxY - size.height)
        let sides = [CGRect(x: all.maxX + 10, y: y, width: size.width, height: size.height),
                     CGRect(x: all.minX - size.width - 10, y: y, width: size.width, height: size.height)]
        let candidates = [abovePet, aboveAll, belowPet, belowAll] + sides
        if let rect = candidates.first(where: { candidate in
            screen.contains(candidate) && !occupied.contains { $0.insetBy(dx: -3, dy: -3).intersects(candidate) }
        }) { return rect }
        // Unusually small displays: choose the clamped candidate with the least
        // overlap. Normal macOS displays fit one of the collision-free choices.
        return candidates.map { rect in
            CGRect(x: min(max(rect.minX, screen.minX), screen.maxX - rect.width),
                   y: min(max(rect.minY, screen.minY), screen.maxY - rect.height), width: rect.width, height: rect.height)
        }.min { a, b in
            func area(_ rect: CGRect) -> CGFloat { occupied.reduce(0) { value, item in
                let overlap = item.intersection(rect)
                return value + (overlap.isNull ? 0 : overlap.width * overlap.height)
            } }
            return area(a) < area(b)
        } ?? belowPet
    }

    /// This deliberately includes the gaps of the ring to give the user time to
    /// move from the cat to a button. Click interception is narrower (tick).
    func contains(screenPoint: CGPoint) -> Bool {
        guard ringVisible, panel.isVisible else { return false }
        if activeMenu != nil { return true }
        let rect = buttons.reduce(petFrame) { frame, button in
            frame.union(button.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY))
        }
        return rect.insetBy(dx: -12, dy: -12).contains(screenPoint)
    }

    /// The caller supplies only the delta successfully committed to the save.
    func showInteractionFeedback(for action: PetAction, delta: Int, around petFrame: CGRect) {
        guard acceptsInteraction else { return }
        let showsHeart = action == .pet
        if showsHeart || delta > 0 {
            feedbackBegan = ProcessInfo.processInfo.systemUptime
            feedback.delta = max(0, delta)
            feedback.showsHeart = showsHeart
            feedback.progress = 0
            feedback.isHidden = false
        } else {
            // A second, unscored action must not seem to receive the preceding gain.
            feedbackBegan = nil
            feedback.isHidden = true
        }
        reposition(around: petFrame)
        synchronizeWindow()
    }

    func showBubble(_ text: String, around petFrame: CGRect, duration: TimeInterval = 3, isLevelUp: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard acceptsInteraction, !text.isEmpty, isLevelUp || !showingLevelUp || now >= bubbleDeadline else { return }
        showingLevelUp = isLevelUp
        displayedBubble = text
        bubble.text = text
        bubble.isHidden = false
        bubbleDeadline = now + max(0.5, duration)
        reposition(around: petFrame)
        synchronizeWindow()
    }

    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        var needsLayout = false
        if let began = feedbackBegan {
            let elapsed = max(0, now - began)
            feedback.progress = min(1, elapsed)
            if elapsed >= 1 {
                feedbackBegan = nil
                feedback.isHidden = true
                needsLayout = true
            }
        }
        if displayedBubble != nil && now >= bubbleDeadline {
            displayedBubble = nil
            showingLevelUp = false
            bubble.isHidden = true
            needsLayout = true
        }
        if needsLayout { reposition(around: petFrame) }
        synchronizeWindow()
        guard panel.isVisible, ringVisible else { panel.ignoresMouseEvents = true; return }
        let local = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        // Retain a down/up sequence until the button releases, even if the
        // cursor briefly leaves its rectangle during the press.
        if buttons.contains(where: { $0.isHighlighted }) && NSEvent.pressedMouseButtons & 1 != 0 { return }
        panel.ignoresMouseEvents = !buttons.contains { !$0.isHidden && $0.frame.contains(local) }
    }

    func suspendForSleep() {
        ringVisible = false
        buttons.forEach { $0.isHidden = true }
        displayedBubble = nil
        bubble.isHidden = true
        bubbleDeadline = 0
        showingLevelUp = false
        feedbackBegan = nil
        feedback.isHidden = true
        panel.ignoresMouseEvents = true
        activeMenu?.cancelTrackingWithoutAnimation()
        panel.orderOut(nil)
    }

    func stop() {
        suspendForSleep()
        parent?.removeChildWindow(panel)
        onAction = nil
        onUserInteraction = nil
    }

    private func synchronizeWindow() {
        guard let parent, parent.isVisible, ringVisible || displayedBubble != nil || feedbackBegan != nil else {
            panel.orderOut(nil)
            panel.ignoresMouseEvents = true
            return
        }
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        panel.alphaValue = invisible ? 0 : parent.alphaValue
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    @objc private func activate(_ sender: PetOverlayButton) {
        guard acceptsInteraction, ringVisible, sender.isEnabled else { return }
        onUserInteraction?()
        if let action = sender.choice {
            guard lifecycle.highestUnlockedLevel >= action.requiredLevel else { return }
            onAction?(action)
        } else {
            showMore(from: sender)
        }
    }

    private func showMore(from button: NSButton) {
        let menu = makeMoreMenu()
        activeMenu = menu
        defer { activeMenu = nil }
        menu.popUp(positioning: nil, at: CGPoint(x: button.bounds.maxX / 2, y: 0), in: button)
    }

    func makeMoreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in [PetAction.chase, .affection, .wardrobe, .chat] {
            let unlocked = lifecycle.highestUnlockedLevel >= action.requiredLevel
            let item = NSMenuItem(title: unlocked ? action.title : "\(action.title) · Lv.\(action.requiredLevel) 解锁",
                                  action: #selector(chooseMore(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.isEnabled = unlocked
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseMore(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = PetAction(rawValue: raw),
              acceptsInteraction, lifecycle.highestUnlockedLevel >= action.requiredLevel else { return }
        onUserInteraction?()
        onAction?(action)
    }
}

private final class PetOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PetOverlayCanvas: NSView {
    var buttons: [NSButton] = []
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let button = buttons.first(where: { !$0.isHidden && $0.frame.contains(point) }) else { return nil }
        return button
    }
}

private final class PetOverlayButton: NSButton {
    var choice: PetAction?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageAbove
        contentTintColor = NSColor(calibratedRed: 0.36, green: 0.29, blue: 0.24, alpha: 1)
        setButtonType(.momentaryPushIn)
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15)
        NSColor(calibratedRed: isHighlighted ? 0.94 : 1.0, green: isHighlighted ? 0.88 : 0.97,
                blue: isHighlighted ? 0.79 : 0.91, alpha: isEnabled ? 0.97 : 0.91).setFill()
        shape.fill()
        NSColor(calibratedRed: 0.76, green: 0.67, blue: 0.55, alpha: 0.42).setStroke()
        shape.lineWidth = 0.75
        shape.stroke()
        super.draw(dirtyRect)
    }
}

/// Transient drawing is driven by the existing desktop tick, with no timer or
/// click target. Its containing frame reserves the entire upward flight path.
private final class PetInteractionFeedbackView: NSView {
    var delta = 0
    var showsHeart = false
    var progress: Double = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let opacity = min(1, progress / 0.08) * min(1, max(0, (1 - progress) / 0.40))
        let rise = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : CGFloat(progress) * 24
        let heart = showsHeart ? "♥" : nil
        let points = delta > 0 ? "+\(delta)" : nil
        let label = [heart, points].compactMap { $0 }.joined(separator: " ")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.63, green: 0.26, blue: 0.34, alpha: opacity),
            .strokeColor: NSColor.white.withAlphaComponent(opacity * 0.85),
            .strokeWidth: -2
        ]
        let width = (label as NSString).size(withAttributes: attributes).width
        (label as NSString).draw(at: CGPoint(x: (bounds.width - width) / 2, y: 39 - rise), withAttributes: attributes)
    }
}

private final class PetSpeechView: NSView {
    private let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    private let textAttributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor(calibratedRed: 0.31, green: 0.26, blue: 0.22, alpha: 1),
                .paragraphStyle: paragraph]
    }()
    var text = "" { didSet { needsDisplay = true; setAccessibilityLabel(text) } }
    var preferredSize: CGSize {
        let textRect = (text as NSString).boundingRect(with: CGSize(width: 210, height: 200),
            options: drawingOptions, attributes: textAttributes, context: nil)
        return CGSize(width: min(238, max(100, ceil(textRect.width) + 28)),
                      height: max(38, ceil(textRect.height) + 22))
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
        NSColor(calibratedRed: 1, green: 0.98, blue: 0.94, alpha: 0.98).setFill()
        shape.fill()
        NSColor(calibratedRed: 0.77, green: 0.69, blue: 0.58, alpha: 0.45).setStroke()
        shape.lineWidth = 0.75
        shape.stroke()
        (text as NSString).draw(with: bounds.insetBy(dx: 12, dy: 10), options: drawingOptions,
                                attributes: textAttributes, context: nil)
    }
}
