import AppKit
import QuartzCore

/// An invitation to open a gift is always initiated by the user. Heartbeats
/// only update the status item; they never open a window over another app.
final class PetGiftInbox {
    private(set) var isOpen = false
    var onStateChange: (() -> Void)?

    func show(using client: PetSyncClient, store: PetLifecycleStore) {
        guard !isOpen else { return }
        isOpen = true
        onStateChange?()
        load(using: client, store: store)
    }

    private func load(using client: PetSyncClient, store: PetLifecycleStore) {
        client.fetchPendingGifts { [weak self] result in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            switch result {
            case .failure(let error):
                self.offerRetry(error, using: client, store: store)
            case .success(let gifts):
                guard !gifts.isEmpty else {
                    let alert = self.alert("暂时没有待拆礼盒", symbol: "gift")
                    let balances = store.state.giftRewardBalances
                    if !balances.isEmpty {
                        let lines = balances.keys.sorted().map { "\($0) × \(balances[$0, default: 0])" }
                        self.addCard(lines.joined(separator: "\n"), label: "已收到的礼盒物品", to: alert)
                        alert.informativeText = "已收到的礼盒物品"
                    }
                    alert.addButton(withTitle: "完成")
                    alert.runModal()
                    self.close()
                    return
                }
                guard let gift = self.choose(from: gifts) else { self.close(); return }
                self.preview(gift, using: client, store: store)
            }
        }
    }

    private func choose(from gifts: [PetGift]) -> PetGift? {
        if gifts.count == 1 { return gifts[0] }
        let alert = alert("选择待拆礼盒", symbol: "gift.fill")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 315, height: 28), pullsDown: false)
        picker.autoenablesItems = false
        for gift in gifts {
            picker.menu?.addItem(withTitle: gift.title, action: nil, keyEquivalent: "")
        }
        picker.selectItem(at: 0)
        picker.setAccessibilityLabel("待拆礼盒")
        alert.accessoryView = picker
        alert.addButton(withTitle: "查看礼盒")
        alert.addButton(withTitle: "稍后")
        guard alert.runModal() == .alertFirstButtonReturn, gifts.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return gifts[picker.indexOfSelectedItem]
    }

    private func preview(_ gift: PetGift, using client: PetSyncClient, store: PetLifecycleStore) {
        let alert = alert(gift.title, symbol: "gift.fill")
        let rewards = gift.rewards.map { "\($0.itemId) × \($0.quantity)" }
        let detail = [gift.message, rewards.joined(separator: "\n")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !detail.isEmpty { addCard(detail, label: "礼盒内容", to: alert) }
        alert.addButton(withTitle: "拆开礼盒")
        alert.addButton(withTitle: "稍后")
        guard alert.runModal() == .alertFirstButtonReturn else { close(); return }
        client.claimGift(gift) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.showReceipt(gift, store: store)
            case .failure(let error):
                if store.state.giftReceipts[gift.giftId] != nil {
                    self.showReceipt(gift, store: store, awaitingConfirmation: true)
                } else {
                    self.offerRetry(error, using: client, store: store)
                }
            }
        }
    }

    private func showReceipt(_ gift: PetGift, store: PetLifecycleStore, awaitingConfirmation: Bool = false) {
        let alert = alert("已拆开「\(gift.title)」", symbol: "envelope.open.fill")
        let balances = store.state.giftRewardBalances
        var detail = [gift.message]
        let earned = Dictionary(grouping: gift.rewards, by: \.itemId)
        for item in earned.keys.sorted() {
            let quantity = earned[item, default: []].reduce(0) { $0 + $1.quantity }
            detail.append("\(item) +\(quantity)　现有 \(balances[item, default: 0])")
        }
        if awaitingConfirmation { alert.informativeText = "已保存到这台 Mac，联网后会自动确认领取。" }
        let text = detail.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !text.isEmpty { addCard(text, label: "雪糕留言与已收奖励", to: alert, reveal: true) }
        alert.addButton(withTitle: "收好")
        alert.runModal()
        close()
    }

    private func offerRetry(_ error: Error, using client: PetSyncClient, store: PetLifecycleStore) {
        let alert = alert("礼盒暂时无法打开", symbol: "gift")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "重试")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn { load(using: client, store: store) }
        else { close() }
    }

    private func close() {
        isOpen = false
        onStateChange?()
    }

    private func alert(_ title: String, symbol: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.systemPink]))
        return alert
    }

    private func addCard(_ text: String, label: String, to alert: NSAlert, reveal: Bool = false) {
        let card = GiftNoteCard(frame: .zero)
        card.reveal = reveal
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 14)
        field.isSelectable = true
        field.setAccessibilityLabel(label)
        field.setAccessibilityValue(text)
        let width: CGFloat = 316
        let height = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 36)
        let page = NSView(frame: NSRect(x: 0, y: 0, width: width + 20, height: height + 20))
        field.frame = NSRect(x: 10, y: 10, width: width, height: height)
        page.addSubview(field)
        card.frame = NSRect(x: 0, y: 0, width: page.frame.width, height: min(page.frame.height, 190))
        card.drawsBackground = true
        card.backgroundColor = .controlBackgroundColor
        card.hasVerticalScroller = height + 20 > card.frame.height
        card.scrollerStyle = .overlay
        card.documentView = page
        card.contentView.scroll(to: NSPoint(x: 0, y: max(0, page.frame.height - card.frame.height)))
        card.reflectScrolledClipView(card.contentView)
        alert.accessoryView = card
    }
}

private final class GiftNoteCard: NSScrollView {
    var reveal = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, reveal, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        reveal = false
        wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.35
        layer?.add(fade, forKey: "openGift")
    }
}
