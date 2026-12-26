import AppKit

/// Runs only from the status-smoke bundle, using its temporary lifecycle,
/// the app's installed status item and the same AppKit targets as normal clicks.
final class StatusRuntimeCheck {
    private let lifecycle: PetLifecycleController
    private let statusItem: NSStatusItem
    private let card: PetStatusCardController
    private let popover: NSPopover
    private let commands: NSMenu
    private let setGiftCount: (Int) -> Void
    private let reportURL: URL
    private var checks: [String: Bool] = [:]
    private var errors: [String] = []

    init(lifecycle: PetLifecycleController, statusItem: NSStatusItem, card: PetStatusCardController,
         popover: NSPopover, commands: NSMenu, setGiftCount: @escaping (Int) -> Void, reportURL: URL) {
        self.lifecycle = lifecycle
        self.statusItem = statusItem
        self.card = card
        self.popover = popover
        self.commands = commands
        self.setGiftCount = setGiftCount
        self.reportURL = reportURL
    }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.run() }
    }

    private func run() {
        guard Bundle.main.bundleIdentifier == "invalid.example.DesktopPet.status-smoke",
              lifecycle.desktop.panel.alphaValue == 0 else {
            errors.append("Expected the isolated, invisible status diagnostic.")
            finish()
            return
        }
        do {
            popover.animates = false
            lifecycle.behavior?.autonomousEnabled = false
            lifecycle.behavior?.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
            lifecycle.onError = { [weak self] in self?.errors.append($0) }
            let unopened = lifecycle.state
            check("isolated_save_starts_with_carrier", unopened.adoption == .waiting && unopened.eventDeviceID == nil)
            check("cat_context_menu_reuses_commands", lifecycle.desktop.video.menu === commands)
            check("diagnostic_menu_has_no_system_login_actions", menuCommand("toggleLogin") == nil && menuCommand("openLoginSettings") == nil)
            check("status_button_has_its_own_click_action", statusItem.button?.action != nil && statusItem.menu == nil)
            check("popover_uses_native_card", popover.contentViewController === card)
            clickStatusItem()
            check("status_button_opens_card", popover.isShown && card.view.window != nil)
            check("carrier_explains_adoption", field("bubble").contains("猫包"))
            check("unopened_level_zero_has_first_point_goal", field("level") == "Lv.0 初次见面" && field("affinity") == "0 / 1")
            check("carrier_disables_all_care_buttons", ["feed", "give-water", "play"].allSatisfy { button($0)?.isEnabled == false })
            press("close")
            check("card_close_button_dismisses_popover", !popover.isShown)
            for _ in 0..<2 {
                clickStatusItem()
                check("status_button_reopens_same_card", popover.isShown && popover.contentViewController === card)
                clickStatusItem()
                check("second_status_click_dismisses_card", !popover.isShown)
            }
            check("opening_and_closing_never_mutates_save", unopened == lifecycle.state)
            clickStatusItem()
            try loadGrowthFixture()
            try verifyProjection()
            verifyAlertsAndButtons()
            try lifecycle.updateIntimacy(99)
            verifyMemoryHouseHidden()
            try lifecycle.updateIntimacy(100)
            verifyMemoryHouseHidden()
            try lifecycle.updateIntimacy(605)
            try lifecycle.updateIntimacy(20)
            check("adult_progress_stops_at_level_six_with_fixed_kitten_appearance", field("affinity") == "600 / 816" &&
                  field("level") == "Lv.6 形影不离" && affinityMeter?.doubleValue == 0 &&
                  field("stage") == "幼年期" && lifecycle.state.actualStage == .adult)
            verifyMemoryHouseHidden()
            verifyCommands()
            verifySleepingCard()
            try lifecycle.updateIntimacy(816)
            check("maximum_level_displays_final_target_and_full_bar", field("level") == "Lv.7 专属偏爱" &&
                  field("affinity") == "816 / 816" && affinityMeter?.doubleValue == 1)
            check("diagnostic_keeps_identity_unbound", lifecycle.state.eventDeviceID == nil)
        } catch { errors.append(error.localizedDescription) }
        finish()
    }

    private func loadGrowthFixture() throws {
        var state = PetLifecycleState()
        state.beginAdoption()
        state.completeAdoption()
        _ = state.recordInteraction(.petHead)
        state.applySynchronizedAppearance(.kitten, revision: 1)
        try lifecycle.store.transaction { $0 = state }
        lifecycle.desktop.setPinned(false)
        // This real change flows through the normal lifecycle notification.
        try lifecycle.updateIntimacy(20)
    }

    private var affinityMeter: NSProgressIndicator? { control("affinity-bar") as? NSProgressIndicator }

    private func verifyProjection() throws {
        let state = lifecycle.state
        check("card_shows_current_level_title_and_next_goal", field("level") == "Lv.2 暗中观察" && field("affinity") == "20 / 100")
        check("card_shows_only_the_displayed_stage", field("stage") == "幼年期" && state.displayedStage == .kitten)
        check("level_boundary_resets_visible_affinity_bar", affinityMeter?.minValue == 0 && affinityMeter?.doubleValue == 0 && affinityMeter?.maxValue == 1 &&
              views(card.view).filter { $0 is NSProgressIndicator }.count == 1)
        check("no_retired_metrics_or_sleep_control", ["satiety", "water", "mood", "energy", "sleep"].allSatisfy { control($0) == nil })
        let buttons = views(card.view).compactMap { $0 as? NSButton }
        check("no_head_or_stage_switch_button", !buttons.contains { $0.title.contains("摸头") || $0.title.contains("时期") || $0.title.contains("切换外观") })
        check("more_commands_button_is_connected", button("more")?.action != nil)
        check("today_progress_initial_counts", dailyCountsMatch(head: 1, feed: 0, water: 0, play: 0))
        try lifecycle.updateIntimacy(60)
        check("sixty_points_displays_halfway_through_level_two", field("level") == "Lv.2 暗中观察" &&
              field("affinity") == "60 / 100" && affinityMeter?.doubleValue == 0.5)
        saveCardImage()
        try lifecycle.updateIntimacy(20)
    }

    private func dailyCountsMatch(head: Int, feed: Int, water: Int, play: Int) -> Bool {
        field("today-head") == "摸头 \(head)/3" && field("today-feed") == "喂食 \(feed)/2" &&
        field("today-water") == "添水 \(water)/1" && field("today-play") == "陪玩 \(play)/1"
    }

    private func verifyAlertsAndButtons() {
        let status = statusItem.button
        let pawImage = status?.image?.tiffRepresentation
        check("regular_tray_has_no_care_or_gift_alert", pawImage != nil &&
              !["有点渴", "肚子饿", "礼盒"].contains { status?.toolTip?.contains($0) == true })
        setGiftCount(2)
        let giftImage = status?.image?.tiffRepresentation
        check("pending_gift_updates_card_and_tray", field("bubble").contains("礼盒") && status?.toolTip?.contains("礼盒 2") == true)
        check("pending_gift_changes_icon", giftImage != nil && pawImage != giftImage)
        setGiftCount(0)
        check("empty_gift_response_restores_paw", status?.image?.tiffRepresentation == pawImage && status?.toolTip?.contains("礼盒") == false)
        press("give-water")
        check("water_button_uses_care_and_playback", lifecycle.state.intimacy == 22 && lifecycle.state.todayCounts.water == 1 && lifecycle.behavior?.activeAction == .water)
        check("current_action_updates_activity_label", field("activity").contains("喝水"))
        press("play")
        check("ball_button_uses_care_and_playback", lifecycle.state.intimacy == 25 && lifecycle.state.todayCounts.play == 1 && lifecycle.behavior?.activeAction == .play)
        press("give-water")
        check("water_after_allowance_still_plays_without_extra_points", lifecycle.state.intimacy == 25 && lifecycle.behavior?.activeAction == .water)
        press("feed")
        check("feed_button_awards_once_and_refreshes_card", lifecycle.state.intimacy == 27 && lifecycle.state.todayCounts.feed == 1 &&
              lifecycle.behavior?.activeAction == .feed && field("affinity") == "27 / 100")
        check("card_updates_all_four_daily_counts_after_care", dailyCountsMatch(head: 1, feed: 1, water: 1, play: 1))
        check("menu_feeding_produces_desktop_number_without_a_heart", lifecycle.behavior?.overlay.displayedAffectionDelta == 2 &&
              lifecycle.behavior?.overlay.displaysFeedbackHeart == false)
        check("care_actions_keep_paw_icon", status?.image?.tiffRepresentation == pawImage)
        let events = lifecycle.state.pendingEvents
        check("each_accepted_click_generates_one_care_event", events.filter { $0.eventType == "feed" }.map(\.deltaScore) == [2] &&
              events.filter { $0.eventType == "water" }.map(\.deltaScore) == [2, 0] &&
              events.filter { $0.eventType == "play_ball" }.map(\.deltaScore) == [3])
    }

    private func verifySleepingCard() {
        guard let behavior = lifecycle.behavior else { check("sleeping_card_has_behavior", false); return }
        check("no_visible_sleep_shortcut", button("sleep") == nil && !behavior.perform(.sleep))
        check("entry_updates_the_open_card_without_promising_immediate_wake", behavior.perform(.sleep, userInitiated: false) &&
              field("bubble") == "咪先钻进窝里！" && field("activity") == "正在入窝")
        check("sleep_disables_all_quick_actions", ["feed", "give-water", "play"].allSatisfy { button($0)?.isEnabled == false })
        let score = lifecycle.state.intimacy
        clickStatusItem()
        clickStatusItem()
        check("opening_status_while_asleep_keeps_sleep_and_score", behavior.activeAction == .sleep && lifecycle.state.intimacy == score)
    }

    private func verifyCommands() {
        let before = lifecycle.desktop.pinned
        press("pin")
        check("card_pin_uses_desktop_window", lifecycle.desktop.pinned != before)
        sendCommand("togglePin")
        check("command_menu_can_restore_desktop_layer", lifecycle.desktop.pinned == before)
        sendCommand("toggleHidden")
        check("hidden_pet_updates_card_and_disables_care", lifecycle.desktop.hidden && field("activity").contains("隐藏") && button("feed")?.isEnabled == false)
        sendCommand("toggleHidden")
        sendCommand("togglePaused")
        check("paused_pet_updates_card_and_disables_care", lifecycle.desktop.paused && field("activity").contains("暂停") && button("feed")?.isEnabled == false)
        sendCommand("togglePaused")
        check("show_and_resume_restore_playback", !lifecycle.desktop.hidden && !lifecycle.desktop.paused && lifecycle.desktop.video.playbackEnabled)
        let signature = lifecycle.state.pendingEvents
        sendCommand("recenter")
        check("recenter_creates_no_interaction", lifecycle.state.pendingEvents == signature)
        check("quit_remains_available", menuCommand("quit")?.isEnabled == true)
        let allTitles = commands.items.map(\.title)
        check("commands_offer_no_stage_override", !allTitles.contains { $0.contains("幼年") && $0.contains("固定") || $0.contains("切换时期") })
        check("shared_desktop_menu_has_no_growth_panel", !allTitles.contains { $0.contains("亲密度") || $0.contains("Lv.") || $0.contains("/ 816") })
    }

    private func verifyMemoryHouseHidden() {
        let level = lifecycle.state.highestUnlockedLevel
        let hoverItems = lifecycle.behavior?.overlay.makeMoreMenu().items ?? []
        check("hover_more_hides_memory_house_at_level_\(level)",
              hoverItems.contains { ($0.representedObject as? String) == PetAction.chase.rawValue } &&
              !hoverItems.contains { $0.title.contains("回忆") || ($0.representedObject as? String) == "memories" })
        check("cat_context_and_status_more_hide_memory_house_at_level_\(level)",
              lifecycle.desktop.video.menu === commands && !commands.items.contains { $0.title.contains("回忆") })
    }

    private func menuCommand(_ name: String) -> NSMenuItem? {
        commands.items.first { item in
            item.action.map { NSStringFromSelector($0).trimmingCharacters(in: CharacterSet(charactersIn: ":")) == name } ?? false
        }
    }

    private func sendCommand(_ name: String) {
        guard let item = menuCommand(name), item.isEnabled, let action = item.action else { check(name + "_connected", false); return }
        check(name + "_connected", NSApp.sendAction(action, to: item.target, from: item))
    }

    private func clickStatusItem() {
        guard let button = statusItem.button, let action = button.action else { check("status_click_connected", false); return }
        check("status_click_connected", NSApp.sendAction(action, to: button.target, from: button))
    }

    private func views(_ parent: NSView) -> [NSView] {
        [parent] + parent.subviews.flatMap(views)
    }

    private func control(_ suffix: String) -> NSView? {
        views(card.view).first { $0.identifier?.rawValue == "status-" + suffix }
    }

    private func field(_ id: String) -> String { (control(id) as? NSTextField)?.stringValue ?? "" }
    private func button(_ id: String) -> NSButton? { control(id) as? NSButton }

    private func press(_ id: String) {
        guard let button = button(id), button.isEnabled, let action = button.action else { check(id + "_connected", false); return }
        check(id + "_connected", NSApp.sendAction(action, to: button.target, from: button))
    }

    private func saveCardImage() {
        let view = card.view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { check("native_card_png_written", false); return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        do {
            guard let png = bitmap.representation(using: .png, properties: [:]) else { check("native_card_png_written", false); return }
            let folder = reportURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent("status-card.png"), options: .atomic)
            check("native_card_png_written", true)
        } catch { errors.append(error.localizedDescription) }
    }

    private func check(_ name: String, _ value: Bool) { checks[name] = (checks[name] ?? true) && value }

    private func finish() {
        popover.close()
        let report: [String: Any] = [
            "passed": errors.isEmpty && checks.values.allSatisfy { $0 },
            "check_count": checks.count, "checks": checks, "errors": errors,
            "scope": "Actual status button, popover, card and commands targeted by in-process AppKit actions. Temporary care save, simulated gift counts, native view PNG. No production identity or system login settings."
        ]
        do {
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic)
        } catch { NSLog("Cannot write status check: %@", error.localizedDescription) }
        NSApp.terminate(nil)
    }
}
