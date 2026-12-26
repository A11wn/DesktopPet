import AppKit

private enum StatusColors {
    static let paper = NSColor(srgbRed: 1, green: 0.979, blue: 0.947, alpha: 1)
    static let ink = NSColor(srgbRed: 0.27, green: 0.205, blue: 0.18, alpha: 1)
    static let muted = NSColor(srgbRed: 0.41, green: 0.33, blue: 0.29, alpha: 1)
    static let line = NSColor(srgbRed: 0.86, green: 0.80, blue: 0.75, alpha: 1)
    static let blush = NSColor(srgbRed: 0.98, green: 0.91, blue: 0.88, alpha: 1)
    static let berry = NSColor(srgbRed: 0.61, green: 0.30, blue: 0.37, alpha: 1)
}

private final class StatusCanvas: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        StatusColors.paper.setFill()
        dirtyRect.fill()
    }
}

private func statusLabel(_ id: String, _ size: CGFloat, weight: NSFont.Weight = .regular,
                         color: NSColor = StatusColors.ink, text: String = "") -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.identifier = NSUserInterfaceItemIdentifier(id)
    field.font = NSFont.systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

private func statusSymbol(_ name: String, size: CGFloat) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
}

private final class StatusMeter: NSProgressIndicator {
    var fillColor = StatusColors.berry
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        StatusColors.line.withAlphaComponent(0.58).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let fraction = max(0, min(1, (doubleValue - minValue) / max(1, maxValue - minValue)))
        let filled = NSRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
        fillColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: min(radius, filled.width / 2), yRadius: radius).fill()
    }
}

private func statusMeter(_ id: String, title: String, limit: Double) -> StatusMeter {
    let meter = StatusMeter()
    meter.identifier = NSUserInterfaceItemIdentifier(id + "-bar")
    meter.style = .bar
    meter.isIndeterminate = false
    meter.minValue = 0
    meter.maxValue = limit
    meter.setAccessibilityLabel(title)
    return meter
}

private final class StatusActionButton: NSButton {
    var careAction: PetAction?
    var tiled = false

    override func draw(_ dirtyRect: NSRect) {
        if tiled {
            let background: NSColor = isHighlighted ? StatusColors.blush : NSColor.white.withAlphaComponent(0.65)
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            background.setFill()
            outline.fill()
            StatusColors.line.withAlphaComponent(isEnabled ? 0.85 : 0.4).setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
        super.draw(dirtyRect)
    }
}

/// Native, keyboard-accessible contents of the status-item popover. It only
/// renders a supplied snapshot. The delegate owns all mutations and commands.
final class PetStatusCardController: NSViewController {
    var onAction: ((PetAction) -> Void)?
    var onPin: (() -> Void)?
    var onGift: (() -> Void)?
    var onMore: ((NSView) -> Void)?
    var onClose: (() -> Void)?

    private let canvas = StatusCanvas()
    private let scroll = NSScrollView()
    private let avatar = NSImageView()
    private let titleText = statusLabel("status-name", 22, weight: .bold, text: "雪糕")
    private let stage = statusLabel("status-stage", 11, color: StatusColors.muted)
    private let level = statusLabel("status-level", 12, weight: .semibold, color: StatusColors.berry)
    private let activity = statusLabel("status-activity", 11, color: StatusColors.muted)
    private let bubbleBox = NSView()
    private let bubbleMark = NSImageView()
    private let bubbleText = statusLabel("status-bubble", 13, weight: .medium)
    private let affinityCaption = statusLabel("status-affinity-label", 13, weight: .semibold, text: "亲密度")
    private let affinity = statusLabel("status-affinity", 16, weight: .semibold)
    private let affinityMeter = statusMeter("status-affinity", title: "本级亲密度进度", limit: 1)
    private let todayCaption = statusLabel("status-today-label", 13, weight: .semibold, text: "今日互动")
    private let dailyFields: [(field: NSTextField, title: String, count: KeyPath<PetDailyCounts, Int>)] = [
        (statusLabel("status-today-head", 12), "摸头", \.petHead),
        (statusLabel("status-today-feed", 12), "喂食", \.feed),
        (statusLabel("status-today-water", 12), "添水", \.water),
        (statusLabel("status-today-play", 12), "陪玩", \.play)
    ]
    private var quickButtons: [StatusActionButton] = []
    private let pin = StatusActionButton()
    private let gift = StatusActionButton()
    private let more = StatusActionButton()
    private let closeButton = StatusActionButton()
    private let divider = NSBox()
    private static let naturalSize = NSSize(width: 344, height: 351)

    override func loadView() {
        scroll.appearance = NSAppearance(named: .aqua)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = canvas
        scroll.frame = NSRect(origin: .zero, size: Self.naturalSize)
        view = scroll
        preferredContentSize = Self.naturalSize

        avatar.image = statusSymbol("pawprint.fill", size: 24)
        avatar.contentTintColor = StatusColors.berry
        avatar.wantsLayer = true
        avatar.layer?.backgroundColor = StatusColors.blush.cgColor
        avatar.layer?.cornerRadius = 15
        avatar.setAccessibilityElement(false)
        activity.alignment = .right
        affinity.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        affinity.alignment = .right
        affinity.setAccessibilityLabel("亲密度")
        bubbleBox.wantsLayer = true
        bubbleBox.layer?.cornerRadius = 11
        bubbleBox.layer?.backgroundColor = StatusColors.blush.cgColor
        bubbleMark.image = statusSymbol("text.bubble", size: 16)
        bubbleMark.contentTintColor = StatusColors.berry
        bubbleMark.setAccessibilityElement(false)
        bubbleText.maximumNumberOfLines = 2
        bubbleText.usesSingleLineMode = false
        bubbleText.lineBreakMode = .byWordWrapping
        divider.boxType = .separator
        for item in [avatar, titleText, stage, level, activity, bubbleBox, bubbleMark, bubbleText,
                     affinityCaption, affinity, affinityMeter, todayCaption, divider] { canvas.addSubview(item) }
        for entry in dailyFields {
            entry.field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            entry.field.textColor = StatusColors.muted
            canvas.addSubview(entry.field)
        }
        dailyFields.last?.field.toolTip = "玩球和追光标共用一次计分机会"
        configure(button: closeButton, id: "status-close", title: "", symbol: "xmark", selector: #selector(closeCard))
        closeButton.imagePosition = .imageOnly
        closeButton.toolTip = "关闭"
        closeButton.setAccessibilityLabel("关闭")
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.keyEquivalentModifierMask = []
        for id in ["status-feed", "status-give-water", "status-play"] {
            let button = StatusActionButton()
            button.tiled = true
            configure(button: button, id: id, title: "", symbol: "pawprint", selector: #selector(chooseAction(_:)))
            quickButtons.append(button)
        }
        configure(button: pin, id: "status-pin", title: "置顶陪伴", symbol: "pin", selector: #selector(togglePin))
        configure(button: gift, id: "status-gift", title: "查看礼盒", symbol: "gift.fill", selector: #selector(openGift))
        gift.isHidden = true
        configure(button: more, id: "status-more", title: "更多", symbol: "ellipsis.circle", selector: #selector(showMore))
        let order = quickButtons + [pin, gift, more, closeButton]
        for (i, button) in order.enumerated() { button.nextKeyView = order[(i + 1) % order.count] }
        layoutContent(width: Self.naturalSize.width)
    }

    private func configure(button: StatusActionButton, id: String, title: String, symbol: String, selector: Selector) {
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setButtonType(.momentaryPushIn)
        button.isBordered = false
        button.title = title
        button.image = statusSymbol(symbol, size: button.tiled ? 17 : 13)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.contentTintColor = StatusColors.ink
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.target = self
        button.action = selector
        canvas.addSubview(button)
    }

    /// A short visible screen uses the same sheet with vertical scrolling.
    func fit(visibleSize: CGSize?) {
        _ = view
        preferredContentSize = visibleSize.map { available in
            NSSize(width: min(Self.naturalSize.width, max(1, available.width - 24)),
                   height: min(Self.naturalSize.height, max(1, available.height - 24)))
        } ?? Self.naturalSize
        view.setFrameSize(preferredContentSize)
        let readableWidth = max(282, preferredContentSize.width)
        scroll.hasHorizontalScroller = readableWidth > preferredContentSize.width
        layoutContent(width: readableWidth)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func layoutContent(width: CGFloat) {
        let pad: CGFloat = 18
        let inner = width - pad * 2
        canvas.frame.size = NSSize(width: width, height: Self.naturalSize.height)
        avatar.frame = CGRect(x: pad, y: 17, width: 43, height: 43)
        titleText.frame = CGRect(x: pad + 52, y: 14, width: 50, height: 29)
        closeButton.frame = CGRect(x: width - pad - 24, y: 13, width: 26, height: 26)
        level.frame = CGRect(x: pad + 105, y: 22, width: closeButton.frame.minX - (pad + 109), height: 20)
        activity.frame = CGRect(x: width - pad - 92, y: 43, width: 92, height: 18)
        stage.frame = CGRect(x: pad + 52, y: 44, width: activity.frame.minX - (pad + 56), height: 20)
        bubbleBox.frame = CGRect(x: pad, y: 76, width: inner, height: 45)
        bubbleMark.frame = CGRect(x: pad + 10, y: 89, width: 19, height: 19)
        let bubbleHeight = min(37, bubbleText.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: inner - 47, height: 37)).height ?? 18)
        bubbleText.frame = CGRect(x: pad + 36, y: 76 + (45 - bubbleHeight) / 2, width: inner - 47, height: bubbleHeight)
        affinityCaption.frame = CGRect(x: pad, y: 139, width: 65, height: 21)
        affinity.frame = CGRect(x: width - pad - 127, y: 136, width: 127, height: 24)
        affinityMeter.frame = CGRect(x: pad, y: 166, width: inner, height: 7)
        todayCaption.frame = CGRect(x: pad, y: 189, width: inner, height: 20)
        let columnWidth = inner / CGFloat(dailyFields.count)
        for (index, entry) in dailyFields.enumerated() {
            entry.field.frame = CGRect(x: pad + CGFloat(index) * columnWidth, y: 214, width: columnWidth, height: 21)
        }
        let gap: CGFloat = 7
        let count = CGFloat(quickButtons.count)
        let buttonWidth = (inner - (count - 1) * gap) / count
        for (index, button) in quickButtons.enumerated() {
            button.frame = CGRect(x: pad + CGFloat(index) * (buttonWidth + gap), y: 249, width: buttonWidth, height: 42)
        }
        divider.frame = CGRect(x: pad, y: 305, width: inner, height: 1)
        pin.frame = CGRect(x: pad - 3, y: 312, width: 85, height: 28)
        gift.frame = CGRect(x: (width - 80) / 2, y: 312, width: 80, height: 28)
        more.frame = CGRect(x: width - pad - 58, y: 312, width: 60, height: 28)
    }

    func update(snapshot: PetStatusSnapshot, pinned: Bool, bubble: String? = nil, giftEnabled: Bool = true) {
        _ = view
        stage.stringValue = snapshot.stageText
        stage.toolTip = snapshot.stageText
        level.stringValue = snapshot.levelText
        activity.stringValue = snapshot.activityText
        var message = bubble ?? snapshot.bubble
        if snapshot.pendingGiftCount > 0 && !message.contains("礼盒") {
            message += " 还有 \(snapshot.pendingGiftCount) 份礼盒待拆！"
        }
        bubbleText.stringValue = message
        bubbleText.toolTip = bubbleText.stringValue
        bubbleText.setAccessibilityLabel(bubbleText.stringValue)
        affinity.stringValue = snapshot.affinityText
        affinityMeter.doubleValue = snapshot.affinityProgress
        affinityMeter.needsDisplay = true
        for entry in dailyFields {
            let count = snapshot.todayCounts[keyPath: entry.count]
            let limit = PetDailyCounts.limits[keyPath: entry.count]
            entry.field.stringValue = "\(entry.title) \(count)/\(limit)"
            entry.field.setAccessibilityLabel("今日\(entry.title)已计分 \(count) 次，每日上限 \(limit) 次")
        }
        for (button, command) in zip(quickButtons, snapshot.quickActions) {
            button.careAction = command.action
            button.title = command.title
            button.image = statusSymbol(command.symbolName, size: 17)
            button.toolTip = command.hint
            button.setAccessibilityLabel(command.title)
            button.setAccessibilityHelp(command.hint)
            button.isEnabled = command.enabled
        }
        pin.isEnabled = snapshot.adoption == .adopted
        pin.title = pinned ? "回到桌面" : "置顶陪伴"
        pin.image = statusSymbol(pinned ? "pin.slash" : "pin", size: 13)
        pin.toolTip = pinned ? "回到桌面底层" : "将雪糕置顶陪伴"
        gift.isHidden = snapshot.pendingGiftCount == 0
        gift.isEnabled = giftEnabled
        layoutContent(width: canvas.bounds.width)
    }

    @objc private func chooseAction(_ sender: StatusActionButton) {
        if sender.isEnabled, let action = sender.careAction { onAction?(action) }
    }
    @objc private func closeCard() { onClose?() }
    @objc private func openGift() { if !gift.isHidden && gift.isEnabled { onGift?() } }
    @objc private func showMore() { onMore?(more) }
    @objc private func togglePin() { if pin.isEnabled { onPin?() } }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}
