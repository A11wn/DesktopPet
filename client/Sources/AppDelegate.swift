import AppKit
import AVFoundation
import Darwin

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private let statusCard = PetStatusCardController()
    private var cardClickMonitor: Any?
    private let statusPopover = NSPopover()
    private let commandMenu = NSMenu()
    private var displayedSymbol: String?
    private var pendingGiftCount = 0
    private var loginItem: PetLoginItem?
    private var loginMenuItem: NSMenuItem?
    private var loginSettingsItem: NSMenuItem?
    private var loginInfoItem: NSMenuItem?
    private var statusTestPath: String? {
        guard Bundle.main.bundleIdentifier == "com.allwn.DesktopPet.status-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetStatusReportPath") as? String
    }
    private var pet: DesktopPetController?
    private var lifecycle: PetLifecycleController?
    private var lifecycleCheck: LifecycleRuntimeCheck?
    private var behaviorCheck: BehaviorRuntimeCheck?
    private var behaviorTestPath: String? {
        guard Bundle.main.bundleIdentifier == "com.allwn.DesktopPet.behavior-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetBehaviorReportPath") as? String
    }
    private var smokeTimer: Timer?
    private var diagnosticsTimer: Timer?
    private var syncTimer: Timer?
    private var syncClient: PetSyncClient?
    private var syncConfigured = false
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
        guard Bundle.main.bundleIdentifier == "com.allwn.DesktopPet.lifecycle-smoke" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "DesktopPetLifecycleReportPath") as? String
    }
    private var smokePath: String? {
        if let path = Bundle.main.object(forInfoDictionaryKey: "DesktopPetSmokeReportPath") as? String { return path }
        guard let index = CommandLine.arguments.firstIndex(of: "--smoke-report"), CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return CommandLine.arguments[index + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // LaunchServices may start another copy from a different build folder.
        // Elect the oldest instance before creating either a window or menu item.
        if let identifier = Bundle.main.bundleIdentifier {
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .filter { !$0.isTerminated }
            let first = instances.min {
                let lhs = $0.launchDate ?? .distantFuture, rhs = $1.launchDate ?? .distantFuture
                return lhs == rhs ? $0.processIdentifier < $1.processIdentifier : lhs < rhs
            }
            if let first, first.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                NSApp.terminate(nil)
                return
            }
        }
        do {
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
                let production = Bundle.main.bundleIdentifier == "com.allwn.DesktopPet"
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
                    let item = PetLoginItem()
                    item.applyInitialDefault(preserveCurrentSetting: existingInstallation ||
                        PetLoginItem.isDevelopmentBuild(Bundle.main.bundleURL))
                    loginItem = item
                }
            }
            pet?.video.onPlaybackError = { [weak self] message in self?.showError(message) }
            if smokePath != nil { runSmokeCheck() } else { configureMenu() }
            if lifecycle != nil, Bundle.main.bundleIdentifier == "com.allwn.DesktopPet" { startDeviceSync() }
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

    private func synchronizeDevice() {
        guard let lifecycle else { return }
        do {
            if !syncConfigured {
                let id = try deviceId ?? PetDeviceIdentity().loadOrCreate()
                deviceId = id
                if let owner = lifecycle.state.eventDeviceID, UUID(uuidString: owner) != UUID(uuidString: id) {
                    noteSyncIssue("此存档属于另一台设备，已暂停同步。")
                    return
                }
                if lifecycle.state.eventDeviceID == nil {
                    try lifecycle.store.transaction { $0.eventDeviceID = id }
                }
                if let configuration = try PetSyncConfiguration.configured() {
                    let client = PetSyncClient(configuration: configuration, deviceId: id, store: lifecycle.store)
                    client.onAppearance = { [weak lifecycle] mode, version in
                        try lifecycle?.applySynchronizedAppearance(mode, revision: version)
                    }
                    client.onError = { [weak self] error in self?.noteSyncIssue(error.localizedDescription) }
                    client.onPendingGifts = { [weak self] gifts in self?.updateGiftCount(gifts.count) }
                    syncClient = client
                } else {
                    syncTimer?.invalidate()
                    syncTimer = nil
                }
                syncConfigured = true
            }
            if let syncClient {
                let mode: PetRuntimeMode = lifecycle.behavior?.activeAction == .sleep ? .sleeping :
                                          (lifecycle.desktop.pinned ? .pinned : .desktop)
                syncClient.synchronize(mode: mode) { [weak self] success in
                    if success { self?.noteSyncIssue(nil) }
                }
            } else { noteSyncIssue(nil) }
        } catch { noteSyncIssue(error.localizedDescription) }
    }

    private func noteSyncIssue(_ issue: String?) {
        guard issue != syncIssue else { return }
        if let issue { NSLog("雪糕设备同步：%@", issue) }
        syncIssue = issue
        updateMenu()
    }

    private func updateGiftCount(_ count: Int) {
        pendingGiftCount = max(0, count)
        updateMenu()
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

    private func updateMenu() {
        guard pinItem != nil else { return }
        if let state = lifecycle?.state {
            switch state.adoption {
            case .waiting:
                adoptionHint.title = "点击猫包，认识小雪糕"
            case .opening:
                adoptionHint.title = "雪糕正在走出猫包"
            case .adopted:
                adoptionHint.title = state.intimacy == 0 ? "第一次见面，摸摸她的头吧" : ""
            }
            adoptionHint.isHidden = adoptionHint.title.isEmpty
            adoptionSeparator.isHidden = adoptionHint.isHidden
            pinItem.isEnabled = state.adoption == .adopted
        }
        pinItem.state = pet?.pinned == true ? .on : .off
        pinItem.title = pet?.pinned == true ? "回到桌面底层" : "置顶陪伴"
        hideItem.title = pet?.hidden == true ? "显示雪糕" : "隐藏雪糕"
        pauseItem.title = pet?.paused == true ? "继续动画" : "暂停动画"
        if let snapshot = statusSnapshot(), let button = statusItem?.button {
            if displayedSymbol != snapshot.symbolName {
                let image = NSImage(systemSymbolName: snapshot.symbolName, accessibilityDescription: nil)
                    ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil)
                image?.isTemplate = true
                button.image = image
                displayedSymbol = snapshot.symbolName
            }
            button.toolTip = [snapshot.toolTip, syncIssue].compactMap { $0 }.joined(separator: "\n")
            button.setAccessibilityValue(snapshot.toolTip)
            let feedback = snapshot.pendingGiftCount == 0 && pet?.video.playbackEnabled == true
                ? lifecycle?.behavior?.overlay.displayedBubble : nil
            statusCard.update(snapshot: snapshot, pinned: pet?.pinned == true, bubble: feedback)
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
