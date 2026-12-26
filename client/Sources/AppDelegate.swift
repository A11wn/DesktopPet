import AppKit
import AVFoundation
import UniformTypeIdentifiers
import Darwin
import Sparkle

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate, SPUStandardUserDriverDelegate {
    private var instanceGate: PetInstanceGate?
    private var pendingReveal = false
    private var statusItem: NSStatusItem?
    private let statusCard = PetStatusCardController()
    private var cardClickMonitor: Any?
    private let statusPopover = NSPopover()
    private let commandMenu = NSMenu()
    private var displayedSymbol: String?
    private var pendingGiftCount = 0
    private let giftInbox = PetGiftInbox()
    private var giftMenuItem: NSMenuItem?
    private var updaterController: SPUStandardUpdaterController?
    private var checkForUpdatesItem: NSMenuItem?
    private var automaticChecksItem: NSMenuItem?
    private var availableUpdateVersion: String?
    private var loginItem: PetLoginItem?
    private var loginMenuItem: NSMenuItem?
    private var loginSettingsItem: NSMenuItem?
    private var loginInfoItem: NSMenuItem?
    private var statusTestPath: String? {
        guard Bundle.main.bundleIdentifier == "invalid.example.DesktopPet.status-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetStatusReportPath") as? String
    }
    private var pet: DesktopPetController?
    private var lifecycle: PetLifecycleController?
    private var lifecycleCheck: LifecycleRuntimeCheck?
    private var behaviorCheck: BehaviorRuntimeCheck?
    private var behaviorTestPath: String? {
        guard Bundle.main.bundleIdentifier == "invalid.example.DesktopPet.behavior-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetBehaviorReportPath") as? String
    }
    private var smokeTimer: Timer?
    private var diagnosticsTimer: Timer?
    private var syncTimer: Timer?
    private var syncClient: PetSyncClient?
    private let cloudPairing = PetCloudPairing()
    private var connecting = false
    private var syncing = false
    private var lastSync: Date?
    private var cloudAction: NSMenuItem?
    private var cloudStatus: NSMenuItem?
    private var cloudPauseItem: NSMenuItem?
    private var deviceId: String?
    private var syncIssue: String?
    private var diagnosticSaveDirectory: URL?
    private var diagnosticEvents: [[String: Any]] = []
    private var failure: String?
    private var catalog: AnimationCatalog?
    private var pinItem: NSMenuItem!
    private var hideItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private let adoptionHint = NSMenuItem()
    private let adoptionSeparator = NSMenuItem.separator()
    private var lifecycleTestPath: String? {
        guard Bundle.main.bundleIdentifier == "invalid.example.DesktopPet.lifecycle-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetLifecycleReportPath") as? String
    }
    private var smokePath: String? {
        if let path = Bundle.main.object(forInfoDictionaryKey: "DesktopPetSmokeReportPath") as? String { return path }
        guard let index = CommandLine.arguments.firstIndex(of: "--smoke-report"), CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return CommandLine.arguments[index + 1]
    }

    private func claimVisibleSession() throws -> Bool {
        guard let id = Bundle.main.bundleIdentifier, smokePath == nil, statusTestPath == nil,
              behaviorTestPath == nil, lifecycleTestPath == nil, id != "invalid.example.DesktopPet.t29-rehearsal" else { return true }
        let daily = "invalid.example.DesktopPet"
        let visibleIDs = [daily, daily + ".interaction", daily + ".t28-desktop"]
        let group = visibleIDs.contains(id) ? daily : id
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let url = support.appendingPathComponent(group).appendingPathComponent("visible-session.lock")
        instanceGate = try PetInstanceGate.acquire(at: url) { [weak self] in self?.revealExistingPet() }
        guard instanceGate != nil else { return false }

        // Pre-fix copies do not participate in the lock. Respect one that was
        // already running during a local upgrade, without opening its save.
        for peerID in (visibleIDs.contains(id) ? visibleIDs : [id]) {
            for peer in NSRunningApplication.runningApplications(withBundleIdentifier: peerID)
                where peer.processIdentifier != ProcessInfo.processInfo.processIdentifier && !peer.isTerminated {
                guard let location = peer.bundleURL, let bundle = Bundle(url: location),
                      bundle.object(forInfoDictionaryKey: "DesktopPetInstanceProtocol") == nil else { continue }
                peer.unhide()
                peer.activate(options: [.activateAllWindows])
                return false
            }
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        revealExistingPet()
        return false
    }

    private func revealExistingPet() {
        guard let pet else { pendingReveal = true; return }
        guard instanceGate != nil else { return }
        pendingReveal = false
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        pet.reveal()
        updateMenu()
        recordInteraction("reopen")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            guard try claimVisibleSession() else { NSApp.terminate(nil); return }
            guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
            let folder = resources.appendingPathComponent("Animations")
            let catalog = try AnimationCatalog.load(from: folder)
            self.catalog = catalog
            if let path = behaviorTestPath {
                behaviorCheck = BehaviorRuntimeCheck(catalog: catalog, folder: folder, reportURL: URL(fileURLWithPath: path))
                behaviorCheck?.start()
                return
            }
            if let path = lifecycleTestPath {
                lifecycleCheck = LifecycleRuntimeCheck(catalog: catalog, folder: folder, reportURL: URL(fileURLWithPath: path))
                lifecycleCheck?.start()
                return
            }
            if smokePath != nil {
                guard let idle = catalog.shots.first(where: { $0.id == "S03" }) else { throw CocoaError(.fileReadCorruptFile) }
                pet = DesktopPetController(shot: idle, url: folder.appendingPathComponent(idle.file), preferences: nil, invisible: true)
            } else {
                let production = Bundle.main.bundleIdentifier == "invalid.example.DesktopPet"
                let saveURL: URL
                if production { saveURL = try PetLifecycleStore.defaultURL() }
                else {
                    let directory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("DesktopPet-diagnostic-" + UUID().uuidString, isDirectory: true)
                    diagnosticSaveDirectory = directory
                    saveURL = directory.appendingPathComponent("lifecycle.json")
                }
                let existingInstallation = FileManager.default.fileExists(atPath: saveURL.path)
                let store = try PetLifecycleStore(url: saveURL)
                lifecycle = try PetLifecycleController(store: store, catalog: catalog, folder: folder,
                    preferences: production ? .standard : nil, invisible: statusTestPath != nil)
                pet = lifecycle?.desktop
                lifecycle?.onChange = { [weak self] in self?.updateMenu() }
                lifecycle?.behavior?.onPresentationChange = { [weak self] in self?.updateMenu() }
                lifecycle?.onError = { [weak self] message in self?.showError(message) }
                if production {
                    updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
                    let item = PetLoginItem()
                    item.applyInitialDefault(preserveCurrentSetting: existingInstallation ||
                        PetLoginItem.isDevelopmentBuild(Bundle.main.bundleURL))
                    loginItem = item
                }
            }
            pet?.video.onPlaybackError = { [weak self] message in self?.showError(message) }
            if smokePath != nil { runSmokeCheck() } else { configureMenu() }
            if lifecycle != nil, Bundle.main.bundleIdentifier == "invalid.example.DesktopPet" { startDeviceSync() }
            if let path = statusTestPath, let lifecycle, let statusItem {
                StatusRuntimeCheck(lifecycle: lifecycle, statusItem: statusItem, card: statusCard,
                    popover: statusPopover, commands: commandMenu,
                    setGiftCount: { [weak self] count in self?.updateGiftCount(count) },
                    reportURL: URL(fileURLWithPath: path)).start()
            }
            if Bundle.main.object(forInfoDictionaryKey: "DesktopPetInteractionReportPath") is String {
                recordInteraction("launch")
                diagnosticsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.writeInteractionReport() }
            }
            if pendingReveal { revealExistingPet() }
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func startDeviceSync() {
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.synchronizeDevice() }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
        synchronizeDevice()
    }

    private func synchronizeDevice(invitation: String? = nil) {
        guard !cloudPairing.isPaused, let lifecycle, !connecting, !syncing else { return }
        if let syncClient {
            sendHeartbeat(using: syncClient, lifecycle: lifecycle)
            return
        }
        do {
            let id = try deviceId ?? PetDeviceIdentity().loadOrCreate()
            deviceId = id
            if let owner = lifecycle.state.eventDeviceID,
               UUID(uuidString: owner) != UUID(uuidString: id) { throw PetSyncError.otherDevice }
            if lifecycle.state.eventDeviceID == nil {
                try lifecycle.store.transaction { $0.eventDeviceID = id }
            }
            connecting = true
            updateMenu()
            cloudPairing.connect(deviceId: id, invitation: invitation) { [weak self, weak lifecycle] result in
                guard let self, let lifecycle else { return }
                self.connecting = false
                do {
                    if let configuration = try result.get() {
                        let client = PetSyncClient(configuration: configuration, deviceId: id, store: lifecycle.store)
                        client.onAppearance = { [weak lifecycle] mode, version in
                            try lifecycle?.applySynchronizedAppearance(mode, revision: version)
                        }
                        client.onInheritanceApplied = { [weak lifecycle] in lifecycle?.refreshAfterInheritance() }
                        client.onError = { [weak self] error in self?.noteSyncIssue(error.localizedDescription) }
                        client.onPendingGifts = { [weak self] gifts in self?.updateGiftCount(gifts.count) }
                        self.syncClient = client
                        self.sendHeartbeat(using: client, lifecycle: lifecycle)
                    }
                } catch { self.showCloudIssue(error, showAlert: invitation != nil) }
                self.updateMenu()
            }
        } catch { showCloudIssue(error, showAlert: invitation != nil) }
    }

    private func sendHeartbeat(using client: PetSyncClient, lifecycle: PetLifecycleController) {
        syncing = true
        updateMenu()
        let mode: PetRuntimeMode = lifecycle.behavior?.activeAction == .sleep ? .sleeping :
                                   (lifecycle.desktop.pinned ? .pinned : .desktop)
        client.synchronize(mode: mode) { [weak self] success in
            guard let self else { return }
            self.syncing = false
            if success {
                self.lastSync = Date()
                self.noteSyncIssue(nil)
            }
            self.updateMenu()
        }
    }

    private func showCloudIssue(_ error: Error, showAlert: Bool) {
        if cloudPairing.hasAutomaticRegistration && !showAlert && (error is URLError || error as? PetPairingError == .invitationRejected) {
            noteSyncIssue("等待连接，稍后自动重试")
            return
        }
        noteSyncIssue(error.localizedDescription)
        if showAlert {
            let alert = NSAlert()
            alert.messageText = "云存档尚未连接"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func manageCloudSave() {
        guard !cloudPairing.isPaused, !connecting, !syncing else { return }
        if syncClient != nil || cloudPairing.hasAutomaticRegistration { synchronizeDevice(); return }
        statusPopover.performClose(nil)
        let alert = NSAlert()
        alert.messageText = "为这台 Mac 启用云存档"
        alert.informativeText = "输入管理员签发的一次性邀请码。启用后，雪糕会把这台 Mac 的养成进度和待同步互动发送到雪糕云服务，以便恢复存档和接收外观设置。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        field.placeholderString = "一次性邀请码"
        field.setAccessibilityLabel("一次性邀请码")
        alert.accessoryView = field
        alert.addButton(withTitle: "启用云存档")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "使用邀请文件…")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            synchronizeDevice(invitation: field.stringValue)
        case .alertThirdButtonReturn:
            let picker = NSOpenPanel()
            picker.title = "选择管理员为这台 Mac 签发的邀请文件"
            picker.prompt = "启用云存档"
            picker.allowedContentTypes = [.plainText]
            guard picker.runModal() == .OK, let url = picker.url else { return }
            do {
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let data = try input.read(upToCount: 256) ?? Data()
                guard data.count < 256, let invitation = String(data: data, encoding: .utf8) else {
                    throw PetPairingError.invalidInvitation
                }
                synchronizeDevice(invitation: invitation)
            } catch { showCloudIssue(error, showAlert: true) }
        default: break
        }
    }

    @objc private func toggleCloudSync() {
        guard !connecting, !syncing, !giftInbox.isOpen else { return }
        cloudPairing.isPaused.toggle()
        syncClient = nil
        syncIssue = nil
        updateGiftCount(0)
        if !cloudPairing.isPaused { synchronizeDevice() }
    }

    private func noteSyncIssue(_ issue: String?) {
        guard issue != syncIssue else { return }
        syncIssue = issue
        updateMenu()
    }

    private func updateGiftCount(_ count: Int) {
        pendingGiftCount = max(0, count)
        updateMenu()
    }

    @objc private func showGiftInbox() {
        guard let syncClient, let store = lifecycle?.store, !giftInbox.isOpen else { return }
        statusPopover.performClose(nil)
        giftInbox.show(using: syncClient, store: store)
    }

    private func configureMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        button.target = self
        button.action = #selector(statusButtonPressed(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("雪糕状态")
        button.setAccessibilityHelp("打开雪糕的状态卡片，右键打开更多操作")
        statusPopover.behavior = .transient
        statusPopover.delegate = self
        statusPopover.contentViewController = statusCard
        statusCard.onClose = { [weak self] in
            self?.lifecycle?.behavior?.noteInteraction()
            self?.statusPopover.performClose(nil)
        }
        statusCard.onPin = { [weak self] in self?.togglePin() }
        statusCard.onGift = { [weak self] in self?.showGiftInbox() }
        giftInbox.onStateChange = { [weak self] in self?.updateMenu() }
        statusCard.onAction = { [weak self] action in self?.performQuickAction(action) }
        statusCard.onMore = { [weak self] view in self?.openCommands(from: view) }
        let menu = commandMenu
        menu.delegate = self
        menu.autoenablesItems = false
        adoptionHint.isEnabled = false
        menu.addItem(adoptionHint)
        menu.addItem(adoptionSeparator)
        pinItem = add("置顶陪伴", action: #selector(togglePin), to: menu)
        hideItem = add("隐藏雪糕", action: #selector(toggleHidden), to: menu)
        pauseItem = add("暂停动画", action: #selector(togglePaused), to: menu)
        _ = add("让雪糕回到屏幕中央", action: #selector(recenter), to: menu)
        if Bundle.main.bundleIdentifier == "invalid.example.DesktopPet" {
            giftMenuItem = add("查看礼盒…", action: #selector(showGiftInbox), to: menu)
            let submenu = NSMenu(title: "云存档")
            submenu.autoenablesItems = false
            let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            status.isEnabled = false
            let details = NSMenuItem(title: "同步雪糕的养成进度和互动记录", action: nil, keyEquivalent: "")
            details.isEnabled = false
            submenu.addItem(details)
            submenu.addItem(status)
            cloudStatus = status
            cloudAction = add("启用云存档…", action: #selector(manageCloudSave), to: submenu)
            cloudPauseItem = add("暂停云同步", action: #selector(toggleCloudSync), to: submenu)
            menu.addItem(withTitle: "云存档", action: nil, keyEquivalent: "").submenu = submenu
        }
        if updaterController != nil {
            menu.addItem(.separator())
            checkForUpdatesItem = add("检查更新…", action: #selector(checkForUpdates(_:)), to: menu)
            automaticChecksItem = add("自动检查更新", action: #selector(toggleAutomaticUpdateChecks), to: menu)
        }
        if loginItem != nil {
            menu.addItem(.separator())
            loginMenuItem = add("登录时打开雪糕", action: #selector(toggleLogin), to: menu)
            loginSettingsItem = add("打开系统登录项设置…", action: #selector(openLoginSettings), to: menu)
            let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            loginInfoItem = info
            refreshLoginItems()
        }
        menu.addItem(.separator())
        _ = add("退出雪糕", action: #selector(quit), key: "q", to: menu)
        pet?.video.menu = menu
        updateMenu()
    }

    @objc private func statusButtonPressed(_ button: NSStatusBarButton) {
        lifecycle?.behavior?.noteInteraction()
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp ||
            (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true) {
            statusPopover.performClose(nil)
            openCommands(from: button)
            return
        }
        if statusPopover.isShown {
            statusPopover.performClose(nil)
        } else {
            updateMenu()
            statusCard.fit(visibleSize: button.window?.screen?.visibleFrame.size)
            statusPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            button.highlight(true)
        }
    }

    func popoverDidShow(_ notification: Notification) {
        guard cardClickMonitor == nil else { return }
        cardClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, let window = self.statusCard.view.window, event.window === window {
                self.lifecycle?.behavior?.noteInteraction()
            }
            return event
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let cardClickMonitor { NSEvent.removeMonitor(cardClickMonitor); self.cardClickMonitor = nil }
        statusItem?.button?.highlight(false)
    }

    private func openCommands(from view: NSView) {
        updateMenu()
        refreshLoginItems()
        commandMenu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: view.bounds.minY), in: view)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateMenu()
        refreshLoginItems()
    }

    func menuWillOpen(_ menu: NSMenu) {
        lifecycle?.behavior?.noteInteraction()
    }

    private func statusSnapshot() -> PetStatusSnapshot? {
        guard let lifecycle, let pet else { return nil }
        return PetStatusSnapshot(state: lifecycle.state, action: lifecycle.behavior?.activeAction ?? .idle,
            isEnteringSleep: lifecycle.behavior?.sleepPhase == "entering",
            hidden: pet.hidden, paused: pet.paused, pendingGiftCount: pendingGiftCount,
            playbackAvailable: pet.video.playbackEnabled)
    }

    private func performQuickAction(_ action: PetAction) {
        // A nap can begin between rendering and the mouse-up event.
        guard statusSnapshot()?.quickActions.contains(where: { $0.action == action && $0.enabled }) == true else {
            updateMenu()
            return
        }
        _ = lifecycle?.behavior?.perform(action)
        updateMenu()
    }

    private func refreshLoginItems() {
        guard let loginItem, let loginMenuItem, let loginSettingsItem else { return }
        let status = loginItem.status
        switch status {
        case .on:
            loginMenuItem.title = "登录时打开雪糕"
            loginMenuItem.state = .on
        case .off:
            loginMenuItem.title = loginItem.lastError == nil ? "登录时打开雪糕" : "重试注册登录项"
            loginMenuItem.state = .off
        case .requiresApproval:
            loginMenuItem.title = "取消待批准的登录项"
            loginMenuItem.state = .mixed
        case .unavailable:
            loginMenuItem.title = "重试注册登录项"
            loginMenuItem.state = .off
        }
        loginMenuItem.toolTip = loginItem.lastError
        let info = loginItem.lastError ?? (status == .unavailable ? "系统尚未识别这个应用的登录项" : nil)
        loginInfoItem?.title = info ?? ""
        loginInfoItem?.isHidden = info == nil
        loginSettingsItem.isHidden = status != .requiresApproval && status != .unavailable && loginItem.lastError == nil
        loginSettingsItem.title = status == .requiresApproval ? "前往系统设置允许登录时打开…" : "打开系统登录项设置…"
    }

    @objc private func toggleLogin() {
        guard let loginItem else { return }
        lifecycle?.behavior?.noteInteraction()
        let status = loginItem.status
        loginItem.setEnabled(status == .off || status == .unavailable)
        refreshLoginItems()
    }

    @objc private func openLoginSettings() {
        lifecycle?.behavior?.noteInteraction()
        loginItem?.openSettings()
    }

    private func add(_ title: String, action: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func togglePin() {
        guard lifecycle?.state.adoption == .adopted, let pet else { return }
        lifecycle?.behavior?.noteInteraction()
        pet.setPinned(!pet.pinned); updateMenu(); recordInteraction("toggle_pin")
    }
    @objc private func toggleHidden() {
        lifecycle?.behavior?.noteInteraction()
        if let pet { pet.setHidden(!pet.hidden); updateMenu(); recordInteraction("toggle_hidden") }
    }
    @objc private func togglePaused() {
        lifecycle?.behavior?.noteInteraction()
        if let pet { pet.setPaused(!pet.paused); updateMenu(); recordInteraction("toggle_paused") }
    }
    @objc private func recenter() {
        lifecycle?.behavior?.noteInteraction()
        pet?.recenter(); updateMenu(); recordInteraction("recenter")
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func checkForUpdates(_ sender: NSMenuItem) {
        guard let controller = updaterController, controller.updater.canCheckForUpdates else { return }
        statusPopover.performClose(nil)
        controller.checkForUpdates(sender)
    }

    @objc private func toggleAutomaticUpdateChecks() {
        guard let updater = updaterController?.updater else { return }
        updater.automaticallyChecksForUpdates.toggle()
        updateMenu()
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !handleShowingUpdate {
            availableUpdateVersion = update.displayVersionString
            updateMenu()
        }
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableUpdateVersion = nil
        updateMenu()
    }

    private func updateMenu() {
        guard pinItem != nil else { return }
        if let updater = updaterController?.updater {
            checkForUpdatesItem?.isEnabled = updater.canCheckForUpdates
            checkForUpdatesItem?.title = availableUpdateVersion.map { "更新到 \($0)…" } ?? "检查更新…"
            automaticChecksItem?.state = updater.automaticallyChecksForUpdates ? .on : .off
        }
        if let state = lifecycle?.state {
            switch state.adoption {
            case .waiting:
                adoptionHint.title = cloudPairing.hasAutomaticRegistration && !cloudPairing.isPaused
                    ? "点击猫包，认识小雪糕。养成和互动会自动存档，可在「云存档」暂停。"
                    : "点击猫包，认识小雪糕"
            case .opening:
                adoptionHint.title = "雪糕正在走出猫包"
            case .adopted:
                adoptionHint.title = state.intimacy == 0 ? "第一次见面，摸摸她的头吧" : ""
            }
            adoptionHint.isHidden = adoptionHint.title.isEmpty
            adoptionSeparator.isHidden = adoptionHint.isHidden
            pinItem.isEnabled = state.adoption == .adopted
        }
        cloudAction?.isEnabled = !connecting && !syncing
        let paused = cloudPairing.isPaused
        let automatic = cloudPairing.hasAutomaticRegistration
        cloudAction?.isHidden = paused || (automatic && syncClient == nil)
        cloudPauseItem?.isHidden = !paused && !automatic && syncClient == nil
        cloudPauseItem?.isEnabled = !connecting && !syncing && !giftInbox.isOpen
        cloudPauseItem?.title = paused ? "恢复云同步" : "暂停云同步"
        giftMenuItem?.isHidden = syncClient == nil
        giftMenuItem?.isEnabled = !giftInbox.isOpen
        giftMenuItem?.title = pendingGiftCount > 0 ? "查看礼盒（\(pendingGiftCount) 份待拆）…" : "查看礼盒…"
        cloudAction?.title = syncClient == nil ? "启用云存档…" : "立即同步"
        if paused { cloudStatus?.title = "已暂停，仅在本机保存" }
        else if connecting { cloudStatus?.title = "正在连接云存档…" }
        else if syncing { cloudStatus?.title = "正在同步…" }
        else if let syncIssue { cloudStatus?.title = syncIssue }
        else if let lastSync {
            let time = DateFormatter.localizedString(from: lastSync, dateStyle: .none, timeStyle: .short)
            let pending = lifecycle?.state.pendingEvents.count ?? 0
            cloudStatus?.title = pending > 0 ? "上次同步 " + time + "，还有 \(pending) 条互动待传" : "上次同步 " + time
        } else if syncClient != nil { cloudStatus?.title = "已配对，等待同步" }
        else { cloudStatus?.title = automatic ? "等待自动连接" : "仅在本机保存" }
        pinItem.state = pet?.pinned == true ? .on : .off
        pinItem.title = pet?.pinned == true ? "回到桌面底层" : "置顶陪伴"
        hideItem.title = pet?.hidden == true ? "显示雪糕" : "隐藏雪糕"
        pauseItem.title = pet?.paused == true ? "继续动画" : "暂停动画"
        if let snapshot = statusSnapshot(), let button = statusItem?.button {
            let updateReminder = availableUpdateVersion.map { "雪糕 \($0) 可更新" }
            let symbol = updateReminder != nil && snapshot.pendingGiftCount == 0 ? "arrow.down.circle.fill" : snapshot.symbolName
            if displayedSymbol != symbol {
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                    ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil)
                image?.isTemplate = true
                button.image = image
                displayedSymbol = symbol
            }
            let statusDescription = [snapshot.toolTip, updateReminder].compactMap { $0 }.joined(separator: "\n")
            button.toolTip = [statusDescription, syncIssue].compactMap { $0 }.joined(separator: "\n")
            button.setAccessibilityValue(statusDescription)
            let feedback = snapshot.pendingGiftCount == 0 && pet?.video.playbackEnabled == true
                ? lifecycle?.behavior?.overlay.displayedBubble : nil
            statusCard.update(snapshot: snapshot, pinned: pet?.pinned == true, bubble: feedback,
                              giftEnabled: !giftInbox.isOpen)
        }
    }

    /// Enabled only in a separately signed verification bundle. No reporting,
    /// timers or files are created by the normal shipping app.
    private func recordInteraction(_ action: String) {
        guard Bundle.main.object(forInfoDictionaryKey: "DesktopPetInteractionReportPath") is String,
              let pet else { return }
        diagnosticEvents.append(["action": action, "time": Date().timeIntervalSince1970,
            "pinned": pet.pinned, "hidden": pet.hidden, "paused": pet.paused])
        writeInteractionReport()
    }

    private func writeInteractionReport() {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "DesktopPetInteractionReportPath") as? String,
              let pet else { return }
        let frame = pet.panel.frame
        let windows = NSWindow.windowNumbers(options: [.allApplications]) ?? []
        writeReport(["events": diagnosticEvents, "pinned": pet.pinned, "hidden": pet.hidden,
            "paused": pet.paused, "dragging": pet.video.dragging,
            "frame": [frame.minX, frame.minY, frame.width, frame.height],
            "level": pet.panel.level.rawValue, "window_number": pet.panel.windowNumber,
            "on_active_space": pet.panel.isOnActiveSpace,
            "visible": pet.panel.isVisible, "occlusion_visible": pet.panel.occlusionState.contains(.visible),
            "is_key": pet.panel.isKeyWindow, "app_active": NSApp.isActive,
            "ignores_mouse": pet.panel.ignoresMouseEvents,
            "frontmost_bundle": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            "on_screen_window_order": windows,
            "screens": NSScreen.screens.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] },
            "loops": pet.video.completedLoops, "timestamp": Date().timeIntervalSince1970], to: path)
    }

    private func showError(_ message: String) {
        failure = message
        if let path = statusTestPath ?? behaviorTestPath ?? lifecycleTestPath ?? smokePath {
            writeReport(["passed": false, "error": message], to: path)
            NSApp.terminate(nil)
        } else {
            let alert = NSAlert()
            alert.messageText = "雪糕暂时无法继续"
            alert.informativeText = message
            alert.addButton(withTitle: "退出")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    /// Opt-in integration check of the actual app bundle and AVPlayerLayer.
    /// Does not create adoption/growth data or pretend to test physical input.
    private func runSmokeCheck() {
        let started = Date()
        let duration = max(5, Bundle.main.object(forInfoDictionaryKey: "DesktopPetSmokeDuration") as? Double ?? 5)
        var baseline: (time: Date, cpu: Double, memory: Int64)?
        smokeTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let pet = self.pet, let path = self.smokePath else { return }
            let ready = pet.video.videoLayer.isReadyForDisplay
            let elapsed = Date().timeIntervalSince(started)
            if ready && elapsed >= 5 && baseline == nil {
                let usage = self.resourceUsage()
                baseline = (Date(), usage.cpu, usage.memory)
            }
            guard (ready && pet.video.completedLoops >= 1 && elapsed >= duration) || elapsed > duration + 25 else { return }
            self.smokeTimer?.invalidate()
            pet.video.refreshAlpha()
            let bounds = pet.video.bounds
            let cornerPasses = [CGPoint(x: 1, y: 1), CGPoint(x: bounds.maxX - 1, y: 1), CGPoint(x: 1, y: bounds.maxY - 1), CGPoint(x: bounds.maxX - 1, y: bounds.maxY - 1)].allSatisfy { !pet.video.containsPet(at: $0) }
            let opaqueSample = (1..<20).contains { x in
                (1..<20).contains { y in pet.video.containsPet(at: CGPoint(x: bounds.width * CGFloat(x) / 20, y: bounds.height * CGFloat(y) / 20)) }
            }
            let desktopLevel = pet.panel.level.rawValue
            let desktopSpaces = pet.panel.collectionBehavior.contains(.canJoinAllSpaces)
                && pet.panel.collectionBehavior.contains(.fullScreenNone)
            pet.setPinned(true)
            let pinPasses = pet.panel.level == .floating
            let pinnedSpaces = pet.panel.collectionBehavior.contains(.canJoinAllSpaces)
                && pet.panel.collectionBehavior.contains(.fullScreenAuxiliary)
                && pet.panel.collectionBehavior.contains(.canJoinAllApplications)
            pet.setPinned(false)
            let restorePasses = pet.panel.level.rawValue == desktopLevel && desktopLevel < NSWindow.Level.normal.rawValue
            pet.setPaused(true)
            let pausePasses = pet.video.player.rate == 0
            pet.setHidden(true)
            let hidePasses = !pet.panel.isVisible && pet.video.player.rate == 0 && pet.panel.ignoresMouseEvents
            pet.setPinned(true)
            let hiddenPinPasses = !pet.panel.isVisible
            pet.setPinned(false)
            pet.setHidden(false)
            let pausedShowPasses = !pet.video.playbackEnabled && pet.video.player.rate == 0
            pet.setPaused(false)
            let center = NSWorkspace.shared.notificationCenter
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            let partialWakePasses = !pet.video.playbackEnabled && pet.video.player.rate == 0
            center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            let fullWakePasses = pet.video.playbackEnabled
            pet.setPaused(true)
            center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            let manualPausePasses = !pet.video.playbackEnabled && pet.video.player.rate == 0
            pet.setPaused(false)
            center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
            let sessionPausePasses = !pet.video.playbackEnabled && pet.panel.ignoresMouseEvents
            center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
            let sessionResumePasses = pet.video.playbackEnabled
            let checks: [String: Bool] = ["video_ready": ready, "completed_idle_repeat": pet.video.completedLoops >= 1,
                "transparent_corners_pass_through": cornerPasses, "opaque_body_is_hittable": opaqueSample,
                "pin_switch": pinPasses, "desktop_level_restored": restorePasses, "pause": pausePasses,
                "hide_pauses_video": hidePasses, "show_restores_window": pet.panel.isVisible,
                "desktop_spaces_policy": desktopSpaces, "pinned_fullscreen_policy": pinnedSpaces,
                "pin_does_not_unhide": hiddenPinPasses, "show_preserves_manual_pause": pausedShowPasses,
                "partial_wake_stays_paused": partialWakePasses, "full_wake_resumes": fullWakePasses,
                "wake_preserves_manual_pause": manualPausePasses, "inactive_session_pauses": sessionPausePasses,
                "active_session_resumes": sessionResumePasses,
                "nonactivating_window": !pet.panel.canBecomeKey && !pet.panel.canBecomeMain,
                "no_player_error": self.failure == nil && pet.video.player.error == nil && pet.video.player.currentItem?.error == nil]
            let usage = self.resourceUsage()
            let sampleSeconds = baseline.map { Date().timeIntervalSince($0.time) } ?? 0
            let resources: [String: Any] = ["peak_rss_bytes": usage.memory,
                "baseline_peak_rss_bytes": baseline?.memory ?? usage.memory,
                "cpu_sample_seconds": sampleSeconds,
                "average_cpu_percent_one_core": sampleSeconds > 0.5 ? (usage.cpu - (baseline?.cpu ?? usage.cpu)) / sampleSeconds * 100 : 0]
            self.writeReport(["passed": checks.values.allSatisfy { $0 }, "checks": checks,
                "asset_count": self.catalog?.shots.count ?? 0, "desktop_window_level": desktopLevel,
                "completed_loops": pet.video.completedLoops, "duration_seconds": Date().timeIntervalSince(started),
                "resources": resources,
                "scope": "T13 native runtime and notification regression checks. Spaces flags are configuration checks; physical drag and fullscreen are recorded separately. No T15 animation transition acceptance."], to: path)
            NSApp.terminate(nil)
        }
    }

    private func resourceUsage() -> (cpu: Double, memory: Int64) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        return (cpu, Int64(usage.ru_maxrss))
    }

    private func writeReport(_ report: [String: Any], to path: String) {
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch { fputs("Cannot write smoke report: \(error)\n", stderr) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let cardClickMonitor { NSEvent.removeMonitor(cardClickMonitor); self.cardClickMonitor = nil }
        smokeTimer?.invalidate()
        syncTimer?.invalidate()
        recordInteraction("quit")
        diagnosticsTimer?.invalidate()
        statusPopover.performClose(nil)
        lifecycle?.behavior?.onPresentationChange = nil
        lifecycle?.onChange = nil
        if let lifecycle { lifecycle.stop() } else { pet?.stop() }
        if let diagnosticSaveDirectory { try? FileManager.default.removeItem(at: diagnosticSaveDirectory) }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}
