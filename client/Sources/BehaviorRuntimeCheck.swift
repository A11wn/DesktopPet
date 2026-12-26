import AppKit
import AVFoundation
import Security

/// Invisible native regression checks. Synthetic gestures are synchronous; the
/// longer held-animation check invokes the app's drag callbacks, never global
/// input. Human acceptance of the animation's appearance remains separate.
final class BehaviorRuntimeCheck {
    private enum Phase: String {
        case idle, hoverEntering, hoverLeaving, petPlaying, petPaused, petHidden, petResumed, liftPlaying
        case released, ordinary, chase, quietReady, entering, sleeping, waking, finishedStage, growthReady, growthPlaying
        case resumedNap, soothingPat, gestureEntering, gestureSleeping, gestureWaking
    }
    private let catalog: AnimationCatalog
    private let folder: URL
    private let reportURL: URL
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DesktopPet-Behavior-" + UUID().uuidString, isDirectory: true)
    private var saveURL: URL { directory.appendingPathComponent("lifecycle.json") }
    private var lifecycle: PetLifecycleController?
    private var timer: Timer?
    private var phase = Phase.idle
    private var phaseBegan = Date()
    private var began = Date()
    private var finished = false
    private var checks: [String: Bool] = [:]
    private var events: [[String: Any]] = []
    private var geometryDiagnostics: [[String: Any]] = []
    private var stageIndex = 0
    private let stages: [GrowthStage] = [.kitten, .youth, .adult]
    private var currentStage: GrowthStage { stages[stageIndex] }
    private var anchor = CGPoint.zero
    private var cursor = CGPoint.zero
    private var initialLiftOrigin = CGPoint.zero
    private var pauseTime = 0.0
    private var ordinaryIndex = 0
    private var hoverVerified = false
    private var feedbackSnapshotWritten = false
    private let ordinaryActions: [PetAction] = [.feed, .water, .play, .affection]
    private var totalInteractions = 0
    private var clockOffset: TimeInterval = 0
    private var frozenClock: TimeInterval?
    private var testUptime: TimeInterval { frozenClock ?? ProcessInfo.processInfo.systemUptime + clockOffset }
    private var testedWakeClick = false
    private var expectedDailyScore = 600
    private var keychainError: String?
    private var quietDuration: TimeInterval { [300, 450, 600][stageIndex] }

    init(catalog: AnimationCatalog, folder: URL, reportURL: URL) {
        self.catalog = catalog
        self.folder = folder
        self.reportURL = reportURL
    }

    func start() {
        began = Date()
        phaseBegan = began
        checkIsolatedDeviceIdentities()
        do {
            let store = try PetLifecycleStore(url: saveURL)
            try store.transaction {
                $0.beginAdoption(); $0.completeAdoption(); $0.breakIce()
                $0.updateIntimacy(605); $0.updateIntimacy(1)
                $0.applySynchronizedAppearance(.kitten, revision: 0)
            }
            let pet = try PetLifecycleController(store: store, catalog: catalog, folder: folder,
                                                 preferences: nil, invisible: true)
            lifecycle = pet
            pet.onError = { [weak self] in self?.finish(error: $0) }
            guard let behavior = pet.behavior else { finish(error: "Behavior controller missing."); return }
            behavior.autonomousEnabled = false
            // Keep the invisible test independent of the user's real pointer.
            behavior.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
            behavior.onInteraction = { [weak self] _ in self?.totalInteractions += 1 }
            behavior.uptimeProvider = { [weak self] in self?.testUptime ?? ProcessInfo.processInfo.systemUptime }
            behavior.idleDurationProvider = { [weak self] in self?.quietDuration ?? 300 }
            behavior.napDurationProvider = { [weak self] in self?.stageIndex == 2 ? 1200 : 600 }
            check("test_window_invisible_from_creation", pet.desktop.panel.alphaValue == 0)
            check("nonactivating_pet_window", !pet.desktop.panel.canBecomeKey && !pet.desktop.panel.canBecomeMain)
            check("unlocked_level_and_score_stop_at_level_six_floor", pet.state.highestUnlockedLevel == 6 && pet.state.currentLevel == 6 && pet.state.intimacy == 600)
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        } catch { finish(error: error.localizedDescription) }
    }

    private func tick() {
        guard !finished, let pet = lifecycle, let behavior = pet.behavior else { return }
        if Date().timeIntervalSince(began) > 150 {
            finish(error: "Native behavior check timed out: \(currentStage.rawValue) / \(phase.rawValue)")
            return
        }
        let video = pet.desktop.video
        if video.player.error != nil || video.player.currentItem?.error != nil {
            finish(error: "AVPlayer failed during \(currentStage.rawValue) / \(phase.rawValue)")
            return
        }
        let elapsed = Date().timeIntervalSince(phaseBegan)
        let key = currentStage.rawValue
        do {
            switch phase {
            case .idle:
                guard ready(pet), let body = opaquePoint(pet) else { return }
                centerForGeometryChecks(pet)
                check("\(key)_idle_uses_current_appearance", pet.desktop.currentShot.id == currentStage.idleShotID)
                check("\(key)_transparent_corner_passes_through", !video.containsPet(at: CGPoint(x: 1, y: 1)))
                if stageIndex == 0 && !hoverVerified {
                    let center = CGPoint(x: video.bounds.midX, y: video.bounds.midY)
                    let hoverPoint = video.containsPet(at: center) ? center : body
                    let pointer = pet.desktop.panel.convertPoint(toScreen: video.convert(hoverPoint, to: nil))
                    behavior.mouseLocationProvider = { pointer }
                    check("hover_controls_start_hidden", !behavior.overlay.isVisible)
                    advance(.hoverEntering)
                    return
                }
                anchor = pet.desktop.groundAnchor
                // Prime the current decoded frame before testing a fade request.
                check("\(key)_opaque_body_is_hittable", video.containsPet(at: body))
                check("\(key)_head_pat_is_accepted", behavior.perform(.pet))
                check("\(key)_scored_head_pat_response", behavior.overlay.displayedBubble == "咪喜欢被摸摸")
                expectedDailyScore += 1
                check("\(key)_head_pat_awards_one_real_point", pet.state.intimacy == expectedDailyScore)
                check("\(key)_head_pat_updates_daily_count", pet.state.dailyHeadPatCount() == stageIndex + 1)
                check("\(key)_head_pat_has_heart_and_one_point", behavior.overlay.displayedAffectionDelta == 1 && behavior.overlay.displaysFeedbackHeart)
                check("\(key)_head_pat_score_is_durable", try PetLifecycleStore(url: saveURL).state.intimacy == expectedDailyScore)
                check("\(key)_head_pat_uses_stage_footage", pet.desktop.currentShot.id == PetAction.pet.shotID(for: currentStage))
                checkGeometry("\(key)_head_pat_preserves_ground_anchor", actual: pet.desktop.groundAnchor, expected: anchor, pet: pet)
                check("\(key)_head_pat_requests_transition", video.isTransitioning)
                advance(.petPlaying)
            case .hoverEntering:
                if elapsed < 0.2 { check("hover_controls_respect_entry_delay", !behavior.overlay.isVisible) }
                guard elapsed >= 0.65 else { return }
                check("hover_controls_open_from_pointer_dwell", behavior.overlay.isVisible)
                check("hover_controls_have_exactly_four_awake_actions", behavior.overlay.actionTitles == ["喂食", "添水", "玩球", "更多"])
                if let panel = NSApp.windows.first(where: { $0.parent === pet.desktop.panel && $0.title == "雪糕的小动作" }) {
                    check("hover_controls_are_nonactivating", !panel.canBecomeKey && !panel.canBecomeMain)
                    check("hover_controls_are_invisible_during_test", panel.alphaValue == 0)
                    check("hover_controls_follow_parent_level", panel.level == pet.desktop.panel.level)
                    let children = panel.contentView?.subviews ?? []
                    let visible = children.filter { !$0.isHidden }
                    check("hover_shows_only_buttons", visible.count == 4 && visible.allSatisfy { $0 is NSButton })
                    let passive = children.filter { !($0 is NSButton) }
                    check("desktop_has_no_affinity_panel", passive.count == 2 &&
                          Set(passive.compactMap { $0.identifier?.rawValue }) == ["desktop-speech-bubble", "desktop-interaction-feedback"])
                    let center = panel.convertPoint(fromScreen: CGPoint(x: pet.desktop.panel.frame.midX, y: pet.desktop.panel.frame.midY))
                    check("hover_leaves_pet_clickable_between_buttons", panel.contentView?.hitTest(center) == nil)
                } else { check("hover_controls_have_child_window", false) }
                checkOverlayEdges(pet)
                saveOverlaySnapshot(pet, named: "desktop-controls.png")
                behavior.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
                advance(.hoverLeaving)
            case .hoverLeaving:
                if elapsed < 0.2 { check("hover_controls_keep_exit_grace_period", behavior.overlay.isVisible) }
                guard elapsed >= 0.85 else { return }
                check("hover_controls_close_after_pointer_leaves", !behavior.overlay.isVisible)
                behavior.overlay.showBubble("测试短回应", around: pet.desktop.panel.frame, duration: 0.5)
                check("response_bubble_is_available", behavior.overlay.displayedBubble == "测试短回应")
                behavior.overlay.tick(now: ProcessInfo.processInfo.systemUptime + 1)
                check("response_bubble_expires", behavior.overlay.displayedBubble == nil)
                check("quiet_desktop_has_no_visible_overlay", !(pet.desktop.panel.childWindows ?? []).contains { $0.title == "雪糕的小动作" && $0.isVisible })
                hoverVerified = true
                advance(.idle)
            case .petPlaying:
                if stageIndex == 0 {
                    if elapsed >= 0.15 && !feedbackSnapshotWritten {
                        saveOverlaySnapshot(pet, named: "head-feedback.png")
                        checkFeedbackPassesClicks(pet)
                        behavior.overlay.tick(now: ProcessInfo.processInfo.systemUptime + 1.1)
                        check("floating_head_feedback_expires_after_about_one_second", behavior.overlay.displayedAffectionDelta == nil)
                        feedbackSnapshotWritten = true
                    }
                    guard ready(pet), video.player.currentTime().seconds >= 0.5 else { return }
                    pet.desktop.setPaused(true)
                    pauseTime = video.player.currentTime().seconds
                    advance(.petPaused)
                } else {
                    guard behavior.activeAction == .idle, ready(pet) else { return }
                    checkPatReturn(pet)
                    beginLiftChecks(pet)
                }
            case .petPaused:
                // Wait longer than the complete source clip. A wall-clock action
                // timeout would incorrectly return to idle during this pause.
                guard elapsed >= 5.5 else { return }
                check("paused_single_action_does_not_complete", behavior.activeAction == .pet)
                check("paused_single_action_time_is_stable", video.player.rate == 0 && abs(video.player.currentTime().seconds - pauseTime) < 0.15)
                pet.desktop.setHidden(true)
                pet.desktop.setPaused(false)
                pauseTime = video.player.currentTime().seconds
                advance(.petHidden)
            case .petHidden:
                guard elapsed >= 0.8 else { return }
                check("hidden_single_action_does_not_complete", behavior.activeAction == .pet && !pet.desktop.panel.isVisible)
                check("hidden_single_action_time_is_stable", video.player.rate == 0 && abs(video.player.currentTime().seconds - pauseTime) < 0.15)
                pet.desktop.setHidden(false)
                advance(.petResumed)
            case .petResumed:
                guard behavior.activeAction == .idle, ready(pet) else { return }
                checkPatReturn(pet)
                beginLiftChecks(pet)
            case .liftPlaying:
                guard ready(pet), video.completedLoops >= 1 else { return }
                check("\(key)_stable_lift_interval_loops", behavior.activeAction == .lift)
                let profile = AnimationPlaybackProfile.forShot(pet.desktop.currentShot)
                let time = video.player.currentTime().seconds
                check("\(key)_lift_stays_in_configured_interval", time >= profile.loopStart - 0.12 && time <= profile.loopEnd + 0.12)
                let oldOrigin = pet.desktop.panel.frame.origin
                let neckOffset = CGPoint(x: profile.neck.x * profile.scale,
                                         y: (pet.desktop.currentShot.size[1] - profile.neck.y) * profile.scale)
                checkGeometry("\(key)_stable_neck_reaches_cursor",
                    actual: CGPoint(x: oldOrigin.x + neckOffset.x, y: oldOrigin.y + neckOffset.y), expected: cursor, pet: pet)
                cursor.x += 24
                video.onDragMove?(cursor)
                check("\(key)_neck_anchor_follows_cursor_delta", abs(pet.desktop.panel.frame.minX - oldOrigin.x - 24) < 1)
                checkGeometry("\(key)_moved_neck_reaches_cursor",
                    actual: CGPoint(x: pet.desktop.panel.frame.minX + neckOffset.x, y: pet.desktop.panel.frame.minY + neckOffset.y), expected: cursor, pet: pet)
                let expectedDrop = CGPoint(x: anchor.x + pet.desktop.panel.frame.minX - initialLiftOrigin.x,
                                           y: anchor.y + pet.desktop.panel.frame.minY - initialLiftOrigin.y)
                video.onDragEnd?()
                check("\(key)_release_returns_to_idle", behavior.activeAction == .idle && pet.desktop.currentShot.id == currentStage.idleShotID)
                checkGeometry("\(key)_release_keeps_translated_ground_anchor", actual: pet.desktop.groundAnchor, expected: expectedDrop, pet: pet)
                check("\(key)_release_requests_transition", video.isTransitioning)
                advance(.released)
            case .released:
                guard ready(pet) else { return }
                ordinaryIndex = 0
                startOrdinary(pet)
            case .ordinary:
                guard ready(pet), elapsed >= 0.25 else { return }
                let action = ordinaryActions[ordinaryIndex]
                check("\(key)_\(action.rawValue)_decodes", pet.desktop.currentShot.id == action.shotID(for: currentStage))
                check("\(key)_\(action.rawValue)_stays_available_at_level_six_floor", behavior.activeAction == action && pet.state.currentLevel == 6)
                if action == .affection && currentStage == .kitten {
                    check("unlocked_kitten_affection_uses_kitten_nuzzle", pet.desktop.currentShot.id == "S05" && pet.state.displayedStage == .kitten)
                }
                ordinaryIndex += 1
                if ordinaryIndex < ordinaryActions.count { startOrdinary(pet) }
                else {
                    check("\(key)_cursor_play_is_available", behavior.perform(.chase))
                    check("\(key)_cursor_shares_ball_daily_point_limit", pet.state.intimacy == expectedDailyScore && pet.state.todayCounts.play == 1)
                    check("\(key)_unscored_cursor_play_clears_feedback", behavior.overlay.displayedAffectionDelta == nil)
                    advance(.chase)
                }
            case .chase:
                guard ready(pet), elapsed >= 0.5, let body = bodyOutsideHead(pet) else { return }
                check("\(key)_cursor_play_uses_walking_footage", pet.desktop.currentShot.id == PetAction.chase.shotID(for: currentStage))
                let pointer = screenPoint(for: body, pet: pet)
                for _ in 0..<10 { click(pet, at: pointer) }
                check("\(key)_ten_body_taps_during_cursor_play_do_not_start_sleep", behavior.activeAction == .chase)
                check("\(key)_manual_sleep_request_is_unavailable", !behavior.perform(.sleep))
                checkWalkingDirection(pet)
                _ = behavior.perform(.idle, userInitiated: false)
                check("\(key)_idle_restores_native_video", !video.mirrored && video.videoLayer.transform.m11 == 1)
                centerForGeometryChecks(pet)
                advance(.quietReady)
            case .quietReady:
                guard ready(pet), let body = bodyOutsideHead(pet) else { return }
                frozenClock = testUptime
                pet.desktop.onTick?(testUptime)
                behavior.autonomousEnabled = true
                let screenPoint = screenPoint(for: body, pet: pet)
                behavior.mouseLocationProvider = { screenPoint }
                click(pet, at: screenPoint)
                if stageIndex == 0 {
                    pet.desktop.setPaused(true)
                    jumpClock(pet, by: 700)
                    pet.desktop.setPaused(false)
                    pet.desktop.setHidden(true)
                    jumpClock(pet, by: 700)
                    pet.desktop.setHidden(false)
                    let center = NSWorkspace.shared.notificationCenter
                    center.post(name: NSWorkspace.willSleepNotification, object: nil)
                    jumpClock(pet, by: 700)
                    center.post(name: NSWorkspace.didWakeNotification, object: nil)
                    check("suspended_and_hidden_time_never_triggers_nap", behavior.activeAction != .sleep)
                }
                jumpClock(pet, by: quietDuration - 1)
                check("\(key)_stays_awake_until_\(Int(quietDuration))s", behavior.activeAction != .sleep)
                click(pet, at: screenPoint)
                jumpClock(pet, by: quietDuration - 1)
                check("\(key)_nonhead_touch_resets_quiet_deadline_without_points",
                      behavior.activeAction != .sleep && pet.state.intimacy == expectedDailyScore)
                jumpClock(pet, by: 1)
                check("\(key)_hover_does_not_block_\(Int(quietDuration))s_nap", behavior.activeAction == .sleep && behavior.sleepPhase == "entering")
                advance(.entering)
            case .entering:
                guard ready(pet), let body = bodyOutsideHead(pet) else { return }
                inspectNapInput(pet, body: body, phase: "entering")
                click(pet, at: screenPoint(for: body, pet: pet))
                check("\(key)_automatic_entry_ignores_valid_body_click", behavior.sleepPhase == "entering" && behavior.activeAction == .sleep)
                advance(.sleeping)
            case .sleeping:
                guard behavior.sleepPhase == "sleeping", ready(pet), video.completedLoops >= 1, video.player.timeControlStatus == .playing,
                      let body = bodyOutsideHead(pet) else { return }
                check("\(key)_sleep_reaches_real_loop", behavior.activeAction == .sleep && pet.desktop.currentShot.id == PetAction.sleep.shotID(for: currentStage))
                let profile = AnimationPlaybackProfile.forShot(pet.desktop.currentShot)
                let time = video.player.currentTime().seconds
                check("\(key)_sleep_loop_excludes_enter_and_exit", profile.sleepStart != nil && profile.wakeStart != nil &&
                      time >= (profile.sleepStart ?? 0) - 0.12 && time <= (profile.wakeStart ?? 0) + 0.12)
                inspectNapInput(pet, body: body, phase: "sleeping")
                check("\(key)_sleep_blocks_care_actions", !behavior.perform(.play) && !behavior.perform(.pet) && behavior.activeAction == .sleep)
                if stageIndex == 0 {
                    let headQuota = pet.state.todayCounts.petHead
                    click(pet, at: screenPoint(for: body, pet: pet))
                    check("nonhead_click_starts_only_wake", behavior.activeAction == .wake && pet.state.intimacy == expectedDailyScore &&
                          pet.state.todayCounts.petHead == headQuota)
                } else {
                    pet.desktop.setPaused(true)
                    jumpClock(pet, by: 600)
                    pet.desktop.setPaused(false)
                    advance(.resumedNap)
                    return
                }
                testedWakeClick = false
                advance(.waking)
            case .resumedNap:
                guard video.player.timeControlStatus == .playing else { return }
                let duration: TimeInterval = stageIndex == 1 ? 600 : 1200
                // The hover/drag inspection already advanced half a second.
                jumpClock(pet, by: duration - 1.5)
                check("\(key)_nap_still_asleep_before_\(Int(duration))s", behavior.activeAction == .sleep)
                jumpClock(pet, by: 1)
                check("\(key)_natural_wake_at_\(Int(duration))s", behavior.activeAction == .wake && behavior.sleepPhase == "waking")
                testedWakeClick = false
                advance(.waking)
            case .waking:
                if !testedWakeClick, behavior.activeAction == .wake, ready(pet), let body = opaquePoint(pet) {
                    click(pet, at: screenPoint(for: body, pet: pet))
                    check("\(key)_wake_clip_ignores_another_click", behavior.activeAction == .wake && pet.state.todayCounts.petHead == stageIndex + 1)
                    testedWakeClick = true
                }
                guard behavior.activeAction == .idle, ready(pet) else { return }
                check("\(key)_wake_returns_without_queued_pat", testedWakeClick && pet.desktop.currentShot.id == currentStage.idleShotID &&
                      behavior.sleepPhase == "awake" && pet.state.intimacy == expectedDailyScore && video.allowsDragging)
                if stageIndex == 2 {
                    guard let body = bodyOutsideHead(pet), let head = opaquePoint(pet, headOnly: true) else { return }
                    let pointer = screenPoint(for: body, pet: pet)
                    behavior.mouseLocationProvider = { pointer }
                    jumpClock(pet, by: 599)
                    check("wake_starts_fresh_600_second_quiet_period", behavior.activeAction != .sleep)
                    // Nine body clicks followed by a gap over one second cannot carry into the next burst.
                    for _ in 0..<9 { click(pet, at: pointer) }
                    check("nine_body_clicks_keep_pet_awake", behavior.activeAction == .idle)
                    // Advance event time without running the automatic nap scheduler between synthetic clicks.
                    frozenClock = testUptime + 1.01
                    let headPointer = screenPoint(for: head, pet: pet)
                    click(pet, at: headPointer)
                    check("gap_restarts_streak_and_first_head_click_plays_pat", behavior.activeAction == .pet && video.isTransitioning)
                    for _ in 2...5 {
                        frozenClock = testUptime + 0.1
                        click(pet, at: headPointer)
                    }
                    check("clicks_during_head_crossfade_keep_original_pat", behavior.activeAction == .pet)
                    advance(.soothingPat)
                } else { finishNapStage(behavior) }
            case .soothingPat:
                guard ready(pet), let body = bodyOutsideHead(pet), let head = opaquePoint(pet, headOnly: true) else { return }
                let pointer = screenPoint(for: body, pet: pet)
                for _ in 6...9 {
                    frozenClock = testUptime + 1
                    click(pet, at: pointer)
                }
                check("ninth_rapid_click_still_plays_head_pat", behavior.activeAction == .pet)
                let before = pet.state
                frozenClock = testUptime + 1
                click(pet, at: screenPoint(for: head, pet: pet))
                check("tenth_click_interrupts_pat_and_enters_bed", behavior.activeAction == .sleep && behavior.sleepPhase == "entering" &&
                      pet.desktop.currentShot.id == PetAction.sleep.shotID(for: currentStage))
                check("tenth_click_has_no_care_event_point_or_heart", pet.state == before && behavior.overlay.displayedAffectionDelta == nil &&
                      !behavior.overlay.displaysFeedbackHeart && !video.allowsDragging)
                advance(.gestureEntering)
            case .gestureEntering:
                guard ready(pet), let body = bodyOutsideHead(pet) else { return }
                let pointer = screenPoint(for: body, pet: pet)
                for _ in 0..<3 { click(pet, at: pointer) }
                check("extra_taps_during_gesture_entry_are_ignored", behavior.sleepPhase == "entering" && behavior.activeAction == .sleep)
                // A down event in the entry segment must not become a wake click when released in the sleep loop.
                send(pet, .leftMouseDown, screen: pointer)
                advance(.gestureSleeping)
            case .gestureSleeping:
                guard behavior.sleepPhase == "sleeping", ready(pet), video.player.timeControlStatus == .playing,
                      let body = bodyOutsideHead(pet) else { return }
                let pointer = screenPoint(for: body, pet: pet)
                send(pet, .leftMouseUp, screen: pointer)
                jumpClock(pet, by: 1199)
                check("manual_nap_ignores_entry_press_and_respects_selected_20_min_timer", behavior.activeAction == .sleep)
                let before = pet.state
                click(pet, at: pointer)
                check("one_fresh_body_click_wakes_manual_nap", behavior.activeAction == .wake && pet.state == before)
                advance(.gestureWaking)
            case .gestureWaking:
                guard ready(pet), behavior.activeAction == .idle, let body = bodyOutsideHead(pet) else { return }
                check("manual_nap_returns_to_idle_after_exit_clip", pet.desktop.currentShot.id == currentStage.idleShotID && video.allowsDragging)
                let pointer = screenPoint(for: body, pet: pet)
                for _ in 0..<9 { click(pet, at: pointer) }
                check("wake_click_does_not_seed_new_soothing_streak", behavior.activeAction == .idle)
                finishNapStage(behavior)
            case .finishedStage:
                check("\(key)_care_totals_preserve_historical_unlocks", pet.state.intimacy == expectedDailyScore && pet.state.highestUnlockedLevel == 6 && pet.state.actualStage == .adult)
                if stageIndex + 1 < stages.count {
                    stageIndex += 1
                    let mode: AppearanceMode = currentStage == .youth ? .youth : .adult
                    try pet.applySynchronizedAppearance(mode, revision: stageIndex)
                    advance(.idle)
                } else {
                    check("interaction_hook_receives_accepted_actions", totalInteractions >= 18)
                    check("all_native_players_remained_error_free", true)
                    check("head_pat_beyond_daily_quota_still_plays", behavior.perform(.pet))
                    check("head_pat_beyond_daily_quota_does_not_award", pet.state.intimacy == 612 && pet.state.dailyHeadPatCount() == 3)
                    check("head_pat_beyond_daily_quota_has_hearts_without_fake_point", behavior.overlay.displayedAffectionDelta == 0 && behavior.overlay.displaysFeedbackHeart)
                    let reloaded = try PetLifecycleStore(url: saveURL).state
                    check("daily_care_limits_survive_file_reload", reloaded.intimacy == 612 && reloaded.todayCounts.petHead == 3 &&
                          reloaded.todayCounts.feed == 2 && reloaded.todayCounts.water == 1 && reloaded.todayCounts.play == 1)
                    try beginGrowthCheck()
                }
            case .growthReady:
                guard ready(pet) else { return }
                check("growth_fixture_starts_kitten_at_99", pet.state.intimacy == 99 && pet.state.actualStage == .kitten)
                check("threshold_head_pat_is_accepted", behavior.perform(.pet))
                check("threshold_head_pat_commits_growth", pet.state.intimacy == 100 && pet.state.actualStage == .youth && pet.state.highestUnlockedLevel == 3)
                check("threshold_head_pat_plays_new_stage", behavior.activeAction == .pet && pet.desktop.currentShot.id == "S13")
                check("threshold_head_pat_shows_real_gain", behavior.overlay.displayedAffectionDelta == 1 && pet.state.dailyHeadPatCount() == 1)
                check("growth_pat_celebrates_youth",
                      behavior.overlay.displayedBubble == "升到 Lv.3 熟悉彼此 啦，咪长成青年小猫啦～")
                let youthSave = try PetLifecycleStore(url: directory.appendingPathComponent("growth-threshold.json")).state
                check("youth_milestone_survives_reload", youthSave.intimacy == 100 && youthSave.actualStage == .youth &&
                      youthSave.highestUnlockedLevel == 3 && youthSave.drawQuota.remaining == 0)
                saveOverlaySnapshot(pet, named: "level-up.png")
                advance(.growthPlaying)
            case .growthPlaying:
                guard behavior.activeAction == .idle, ready(pet) else { return }
                check("threshold_head_pat_returns_after_real_end", elapsed > 1 && pet.desktop.currentShot.id == "S11")
                check("threshold_head_pat_preserves_committed_score", pet.state.intimacy == 100 && pet.state.dailyHeadPatCount() == 1)
                check("growth_check_window_remains_invisible", pet.desktop.panel.alphaValue == 0)
                try pet.updateIntimacy(398)
                activateFeedButton(pet)
                check("ring_feed_grows_adult_and_selects_adult_clip", pet.state.intimacy == 400 && pet.state.actualStage == .adult &&
                      behavior.activeAction == .feed && pet.desktop.currentShot.id == "S24")
                let announcement = behavior.overlay.displayedBubble ?? ""
                check("adult_upgrade_displays_lottery_toys_and_snacks",
                      announcement == "升到 Lv.5 朝夕相伴 啦，可以通过抽奖给咪换好玩玩具和好吃零食啦～")
                let saved = try PetLifecycleStore(url: directory.appendingPathComponent("growth-threshold.json")).state
                check("ring_feed_commits_adult_gift_and_single_action", saved.todayCounts.feed == 1 &&
                      saved.drawQuota.awardedThresholds == [400] && saved.drawQuota.remaining == 3)
                check("ring_feed_queues_one_event_with_committed_delta", saved.pendingEvents.filter { $0.eventType == "feed" }.map(\.deltaScore) == [2])
                check("cursor_play_after_growth_starts", behavior.perform(.chase))
                check("scoring_cursor_play_has_only_three_points", behavior.overlay.displayedAffectionDelta == 3 && !behavior.overlay.displaysFeedbackHeart)
                check("ball_can_follow_cursor_without_a_second_award", behavior.perform(.play) && pet.state.intimacy == 403 &&
                      pet.state.todayCounts.play == 1 && pet.state.drawQuota.remaining == 3)
                check("unscored_ball_clears_previous_cursor_points", behavior.overlay.displayedAffectionDelta == nil)
                check("quick_followup_does_not_replace_upgrade_bubble", behavior.overlay.displayedBubble == announcement)
                finish(error: nil)
            }
        } catch { finish(error: error.localizedDescription) }
    }

    private func checkPatReturn(_ pet: PetLifecycleController) {
        let key = currentStage.rawValue
        check("\(key)_head_pat_returns_after_real_end", pet.desktop.currentShot.id == currentStage.idleShotID)
        checkGeometry("\(key)_head_pat_return_preserves_ground_anchor", actual: pet.desktop.groundAnchor, expected: anchor, pet: pet)
        check("\(key)_transition_finishes", !pet.desktop.video.isTransitioning)
    }

    private func beginLiftChecks(_ pet: PetLifecycleController) {
        guard let behavior = pet.behavior, let body = opaquePoint(pet) else { return }
        let video = pet.desktop.video
        let key = currentStage.rawValue
        let before = pet.desktop.groundAnchor
        let down = pet.desktop.panel.convertPoint(toScreen: video.convert(body, to: nil))
        send(pet, .leftMouseDown, screen: down)
        send(pet, .leftMouseDragged, screen: CGPoint(x: down.x + 12, y: down.y))
        check("\(key)_synthetic_drag_selects_lift", video.isPressing && video.dragging && behavior.activeAction == .lift)
        send(pet, .leftMouseDragged, screen: CGPoint(x: down.x + 32, y: down.y))
        send(pet, .leftMouseUp, screen: CGPoint(x: down.x + 32, y: down.y))
        check("\(key)_synthetic_release_restores_idle", !video.isPressing && !video.dragging && behavior.activeAction == .idle)
        checkGeometry("\(key)_synthetic_drag_keeps_drop_ground_offset", actual: pet.desktop.groundAnchor,
                      expected: CGPoint(x: before.x + 20, y: before.y), pet: pet)
        check("\(key)_drag_does_not_award_points", pet.state.intimacy == expectedDailyScore)
        // The window's stale-gesture guard intentionally checks the real mouse
        // state. Use direct app callbacks for a sustained hold without faking a
        // global button press or moving the user's physical cursor.
        anchor = pet.desktop.groundAnchor
        cursor = CGPoint(x: pet.desktop.panel.frame.midX, y: pet.desktop.panel.frame.midY)
        video.onDragStart?(cursor)
        initialLiftOrigin = pet.desktop.panel.frame.origin
        check("\(key)_held_lift_uses_stage_footage", behavior.activeAction == .lift && pet.desktop.currentShot.id == PetAction.lift.shotID(for: currentStage))
        advance(.liftPlaying)
    }

    private func startOrdinary(_ pet: PetLifecycleController) {
        guard let behavior = pet.behavior else { return }
        let previous = pet.desktop.video.player.currentItem
        let action = ordinaryActions[ordinaryIndex]
        let priorScore = expectedDailyScore
        check("\(currentStage.rawValue)_\(action.rawValue)_starts", behavior.perform(action))
        switch action {
        case .feed where stageIndex < 2: expectedDailyScore += 2
        case .water where stageIndex == 0: expectedDailyScore += 2
        case .play where stageIndex == 0: expectedDailyScore += 3
        default: break
        }
        check("\(currentStage.rawValue)_\(action.rawValue)_daily_score", pet.state.intimacy == expectedDailyScore)
        if [.feed, .water, .play].contains(action) {
            let expectedDelta = expectedDailyScore - priorScore
            check("\(currentStage.rawValue)_\(action.rawValue)_shows_only_earned_number",
                  behavior.overlay.displayedAffectionDelta == (expectedDelta > 0 ? expectedDelta : nil) && !behavior.overlay.displaysFeedbackHeart)
        }
        // A queued notification from an interrupted item must not cancel the
        // newly selected action. This does not complete the current test clip.
        if let previous {
            NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: previous)
            check("\(currentStage.rawValue)_\(action.rawValue)_ignores_old_end", behavior.activeAction == action)
        }
        advance(.ordinary)
    }

    private func beginGrowthCheck() throws {
        lifecycle?.stop()
        let url = directory.appendingPathComponent("growth-threshold.json")
        let store = try PetLifecycleStore(url: url)
        try store.transaction {
            $0.beginAdoption(); $0.completeAdoption(); $0.breakIce()
            $0.updateIntimacy(99)
        }
        let pet = try PetLifecycleController(store: store, catalog: catalog, folder: folder,
                                             preferences: nil, invisible: true)
        lifecycle = pet
        pet.onError = { [weak self] in self?.finish(error: $0) }
        pet.behavior?.autonomousEnabled = false
        pet.behavior?.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
        centerForGeometryChecks(pet)
        advance(.growthReady)
    }

    private func activateFeedButton(_ pet: PetLifecycleController) {
        pet.behavior?.overlay.show(around: pet.desktop.panel.frame)
        let panel = NSApp.windows.first { $0.parent === pet.desktop.panel && $0.title == "雪糕的小动作" }
        guard let button = panel?.contentView?.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "喂食" }),
              button.isEnabled, !button.isHidden, let action = button.action else {
            check("enabled_feed_button_invokes_its_native_target", false)
            return
        }
        check("enabled_feed_button_invokes_its_native_target", NSApp.sendAction(action, to: button.target, from: button))
    }

    private func jumpClock(_ pet: PetLifecycleController, by seconds: TimeInterval) {
        frozenClock = testUptime + seconds
        pet.desktop.onTick?(testUptime)
    }

    private func finishNapStage(_ behavior: PetBehaviorController) {
        clockOffset = testUptime - ProcessInfo.processInfo.systemUptime
        frozenClock = nil
        behavior.autonomousEnabled = false
        behavior.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
        advance(.finishedStage)
    }

    private func screenPoint(for point: CGPoint, pet: PetLifecycleController) -> CGPoint {
        pet.desktop.panel.convertPoint(toScreen: pet.desktop.video.convert(point, to: nil))
    }

    private func click(_ pet: PetLifecycleController, at screen: CGPoint) {
        send(pet, .leftMouseDown, screen: screen)
        send(pet, .leftMouseUp, screen: screen)
    }

    private func bodyOutsideHead(_ pet: PetLifecycleController) -> CGPoint? {
        let video = pet.desktop.video
        video.refreshAlpha()
        // The awake head region begins at 48% of the video height. An opaque
        // lower-body pixel establishes that waking is available outside it.
        for row in 3..<19 {
            for column in 5..<35 {
                let point = CGPoint(x: video.bounds.width * CGFloat(column) / 40,
                                    y: video.bounds.height * CGFloat(row) / 40)
                if video.containsPet(at: point) { return point }
            }
        }
        return nil
    }

    private func inspectNapInput(_ pet: PetLifecycleController, body: CGPoint, phase: String) {
        guard let behavior = pet.behavior else { return }
        let key = currentStage.rawValue + "_" + phase
        let screen = screenPoint(for: body, pet: pet)
        behavior.mouseLocationProvider = { screen }
        pet.desktop.onTick?(testUptime)
        jumpClock(pet, by: 0.5)
        check(key + "_suppresses_hover_and_floating_feedback", !behavior.overlay.isVisible && behavior.overlay.displayedAffectionDelta == nil)
        let before = pet.desktop.panel.frame
        let moved = CGPoint(x: screen.x + 22, y: screen.y + 8)
        send(pet, .leftMouseDown, screen: screen)
        send(pet, .leftMouseDragged, screen: moved)
        check(key + "_drag_neither_lifts_nor_moves", !pet.desktop.video.allowsDragging && !pet.desktop.video.dragging && before == pet.desktop.panel.frame)
        send(pet, .leftMouseUp, screen: moved)
        let corner = screenPoint(for: CGPoint(x: 1, y: 1), pet: pet)
        click(pet, at: corner)
        check(key + "_drag_release_and_transparent_click_do_not_wake", behavior.activeAction == .sleep && pet.state.intimacy == expectedDailyScore)
    }

    private func checkIsolatedDeviceIdentities() {
        let prefix = "invalid.example.DesktopPet.behavior-smoke." + UUID().uuidString + "."
        let services = [prefix + "first", prefix + "second"]
        let pairingService = prefix + "pairing"
        let pairingAccount = "https://pairing-check.invalid|" + UUID().uuidString.lowercased()
        defer {
            var removedAll = true
            let entries = services.map { ($0, "deviceId") } + [(pairingService, pairingAccount)]
            for (service, account) in entries {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service, kSecAttrAccount as String: account
                ]
                let status = SecItemDelete(query as CFDictionary)
                if status != errSecSuccess && status != errSecItemNotFound { removedAll = false }
            }
            check("temporary_keychain_identity_entries_removed", removedAll)
        }
        do {
            let first = PetDeviceIdentity(service: services[0])
            let id = try first.loadOrCreate()
            let repeated = try first.loadOrCreate()
            let reopened = try PetDeviceIdentity(service: services[0]).loadOrCreate()
            let other = try PetDeviceIdentity(service: services[1]).loadOrCreate()
            check("keychain_identity_is_valid_uuid", UUID(uuidString: id) != nil)
            check("keychain_repeated_and_reconstructed_reads_keep_identity", id == repeated && id == reopened)
            check("independent_keychain_entries_receive_distinct_identities", id != other)
            let keys = PetPairingKeychain(service: pairingService)
            let pending = PetPairingRecord(token: String(repeating: "T", count: 43),
                                           invitation: String(repeating: "I", count: 43), paired: false)
            let inserted = try keys.insert(pending, account: pairingAccount)
            let pendingRead = try PetPairingKeychain(service: pairingService).read(account: pairingAccount)
            check("keychain_pending_pairing_survives_reopen", inserted && pendingRead == pending)
            let confirmed = PetPairingRecord(token: pending.token, invitation: nil, paired: true)
            try keys.replace(confirmed, account: pairingAccount)
            let pairedRead = try PetPairingKeychain(service: pairingService).read(account: pairingAccount)
            check("keychain_confirmation_keeps_token_and_erases_invitation", pairedRead == confirmed)
        } catch {
            keychainError = error.localizedDescription
            check("native_keychain_identity_read_and_write", false)
        }
    }

    private func checkOverlayEdges(_ pet: PetLifecycleController) {
        guard let overlay = pet.behavior?.overlay, let screen = NSScreen.main?.visibleFrame else { return }
        let original = pet.desktop.panel.frame
        let origins = [
            CGPoint(x: screen.minX, y: screen.minY),
            CGPoint(x: screen.maxX - original.width, y: screen.minY),
            CGPoint(x: screen.minX, y: screen.maxY - original.height),
            CGPoint(x: screen.maxX - original.width, y: screen.maxY - original.height)
        ]
        for (index, origin) in origins.enumerated() {
            let rect = CGRect(origin: origin, size: original.size)
            overlay.reposition(around: rect)
            check("edge_\(index)_actions_stay_on_screen", overlay.actionFrames.allSatisfy { screen.contains($0) })
            check("edge_\(index)_buttons_clear_pet", overlay.actionFrames.allSatisfy { !rect.intersects($0) })
        }
        overlay.reposition(around: original)
    }

    private func checkWalkingDirection(_ pet: PetLifecycleController) {
        guard let behavior = pet.behavior, let screen = pet.desktop.panel.screen?.visibleFrame,
              let host = pet.desktop.video.layer else { return }
        let desktop = pet.desktop
        let video = desktop.video
        let stage = currentStage.rawValue
        frozenClock = testUptime
        desktop.onTick?(testUptime)

        // Keep cursor above the video and freeze elapsed movement while turning.
        func chase(_ dx: CGFloat) {
            let pointer = CGPoint(x: desktop.motionFrame.midX + dx, y: screen.maxY - 5)
            behavior.mouseLocationProvider = { pointer }
            desktop.onTick?(testUptime)
        }
        chase(-60)
        let initialGround = desktop.groundAnchor
        let shot = desktop.currentShot
        func footOnScreen() -> CGPoint {
            let local = video.videoLayer.convert(shot.footOffset, to: host)
            return screenPoint(for: local, pet: pet)
        }
        let leftControls = behavior.overlay.actionFrames
        check("\(stage)_chase_left_keeps_native_video", !video.mirrored && video.videoLayer.transform.m11 == 1)
        checkGeometry("\(stage)_left_video_foot_uses_shot_anchor", actual: footOnScreen(), expected: initialGround, pet: pet)
        checkDecodedWalkAlpha(video, direction: "left")
        chase(3)
        check("\(stage)_nearly_vertical_from_left_keeps_native", !video.mirrored)
        chase(60)
        check("\(stage)_chase_right_mirrors_only_video", video.mirrored && video.videoLayer.transform.m11 == -1 &&
              CATransform3DIsIdentity(host.transform) && behavior.overlay.actionFrames == leftControls)
        checkGeometry("\(stage)_right_video_foot_stays_at_same_point", actual: footOnScreen(), expected: initialGround, pet: pet)
        checkDecodedWalkAlpha(video, direction: "right")
        chase(-3)
        check("\(stage)_nearly_vertical_from_right_keeps_mirror", video.mirrored)

        // Both starting positions are on the same walk canvas. At a screen edge
        // the wander target can only lie inward, even though distance is random.
        behavior.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
        for goRight in [false, true] {
            let x = goRight ? screen.minX : screen.maxX - desktop.panel.frame.width
            desktop.move(to: CGPoint(x: x, y: desktop.panel.frame.minY))
            let start = desktop.motionFrame.minX
            check("\(stage)_starts_wander_\(goRight)", behavior.perform(.walk, userInitiated: false))
            check("\(stage)_wander_faces_target_on_first_frame_\(goRight)", video.mirrored == goRight)
            jumpClock(pet, by: 0.1)
            let dx = desktop.motionFrame.minX - start
            check("\(stage)_wander_moves_in_locked_direction_\(goRight)", (goRight ? dx > 0 : dx < 0) && video.mirrored == goRight)
            if !goRight { _ = behavior.perform(.chase, userInitiated: false) }
        }
    }

    /// Sample the decoded movie independently in top-left pixel coordinates,
    /// then ask Core Animation where those pixel centers actually appear.
    private func checkDecodedWalkAlpha(_ video: PetVideoView, direction: String) {
        let key = "\(currentStage.rawValue)_\(direction)_walking_alpha"
        video.refreshAlpha()
        guard let buffer = video.pixelBuffer, let host = video.layer else { check(key, false); return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let rect = video.videoLayer.videoRect
        guard !rect.isEmpty else { check(key, false); return }
        var samples: [(point: CGPoint, opaque: Bool)] = []
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            for row in 0..<24 {
                for col in 0..<32 {
                    let x = (2 * col + 1) * width / 64
                    let y = (2 * row + 1) * height / 48
                    let pixelCenter = CGPoint(x: rect.minX + (CGFloat(x) + 0.5) / CGFloat(width) * rect.width,
                                              y: rect.maxY - (CGFloat(y) + 0.5) / CGFloat(height) * rect.height)
                    let point = video.videoLayer.convert(pixelCenter, to: host)
                    let alpha = base.load(fromByteOffset: y * stride + x * 4 + 3, as: UInt8.self)
                    samples.append((point, alpha > 24))
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        let opaque = samples.filter(\.opaque).count
        let mismatches = samples.filter { video.containsPet(at: $0.point) != $0.opaque }.count
        let clipped = samples.filter { $0.opaque && !video.bounds.contains($0.point) }.count
        check(key, opaque > 0 && opaque < samples.count && mismatches == 0 && clipped == 0)
        geometryDiagnostics.append(["check": key, "samples": samples.count, "opaque": opaque,
                                    "mismatches": mismatches, "clipped_opaque": clipped])
    }

    private func checkFeedbackPassesClicks(_ pet: PetLifecycleController) {
        guard let overlay = pet.behavior?.overlay,
              let panel = pet.desktop.panel.childWindows?.first(where: { $0.title == "雪糕的小动作" }),
              let view = panel.contentView?.subviews.first(where: { $0.identifier?.rawValue == "desktop-interaction-feedback" }) else {
            check("floating_points_view_exists", false)
            return
        }
        let frame = overlay.feedbackFrame
        let center = panel.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        check("floating_points_are_visible_and_click_through", !view.isHidden && !frame.isEmpty && panel.contentView?.hitTest(center) == nil)
    }

    /// Captures only this invisible check's own native overlay view, not the
    /// desktop or the user's normal pet. The AVPlayer pet is a separate view.
    private func saveOverlaySnapshot(_ pet: PetLifecycleController, named name: String) {
        do {
            guard let panel = NSApp.windows.first(where: { $0.parent === pet.desktop.panel && $0.title == "雪糕的小动作" }),
                  let view = panel.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                check("snapshot_\(name)_written", false)
                return
            }
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                check("snapshot_\(name)_written", false)
                return
            }
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: reportURL.deletingLastPathComponent().appendingPathComponent(name), options: .atomic)
            check("snapshot_\(name)_written", true)
        } catch { check("snapshot_\(name)_written", false) }
    }

    private func ready(_ pet: PetLifecycleController) -> Bool {
        let video = pet.desktop.video
        return video.player.currentItem?.status == .readyToPlay && video.videoLayer.isReadyForDisplay &&
            video.player.currentTime().seconds > 0.15 && !video.isTransitioning
    }

    private func opaquePoint(_ pet: PetLifecycleController, headOnly: Bool = false) -> CGPoint? {
        let video = pet.desktop.video
        video.refreshAlpha()
        for row in (headOnly ? 18 : 8)..<28 {
            for column in 8..<28 {
                let point = CGPoint(x: video.bounds.width * CGFloat(column) / 36,
                                    y: video.bounds.height * CGFloat(row) / 36)
                if video.containsPet(at: point) { return point }
            }
        }
        return nil
    }

    private func send(_ pet: PetLifecycleController, _ type: NSEvent.EventType, screen: CGPoint) {
        guard let event = NSEvent.mouseEvent(with: type, location: pet.desktop.panel.convertPoint(fromScreen: screen),
            modifierFlags: [], timestamp: testUptime,
            windowNumber: pet.desktop.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            check("synthetic_events_created", false)
            return
        }
        switch type {
        case .leftMouseDown: pet.desktop.video.mouseDown(with: event)
        case .leftMouseDragged: pet.desktop.video.mouseDragged(with: event)
        case .leftMouseUp: pet.desktop.video.mouseUp(with: event)
        default: break
        }
    }

    private func close(_ first: CGPoint, _ second: CGPoint) -> Bool {
        abs(first.x - second.x) < 1 && abs(first.y - second.y) < 1
    }

    private func centerForGeometryChecks(_ pet: PetLifecycleController) {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let frame = pet.desktop.panel.frame
        pet.desktop.move(to: CGPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2))
    }

    private func checkGeometry(_ name: String, actual: CGPoint, expected: CGPoint, pet: PetLifecycleController) {
        check(name, close(actual, expected))
        let frame = pet.desktop.panel.frame
        geometryDiagnostics.append([
            "check": name, "stage": currentStage.rawValue, "phase": phase.rawValue,
            "actual": [actual.x, actual.y], "expected": [expected.x, expected.y],
            "delta": [actual.x - expected.x, actual.y - expected.y],
            "frame": [frame.minX, frame.minY, frame.width, frame.height],
            "shot": pet.desktop.currentShot.id,
            "source_foot": pet.desktop.currentShot.foot,
            "source_scale": pet.desktop.currentShot.scale,
            "screens": NSScreen.screens.map { [$0.visibleFrame.minX, $0.visibleFrame.minY, $0.visibleFrame.width, $0.visibleFrame.height] }
        ])
    }

    private func check(_ name: String, _ value: Bool) { checks[name] = (checks[name] ?? true) && value }

    private func advance(_ next: Phase) {
        events.append(["stage": currentStage.rawValue, "phase": phase.rawValue,
                       "elapsed_seconds": Date().timeIntervalSince(began)])
        phase = next
        phaseBegan = Date()
    }

    private func finish(error: String?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        lifecycle?.stop()
        lifecycle = nil
        do {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
            check("temporary_save_removed", true)
        } catch { check("temporary_save_removed", false) }
        var report: [String: Any] = [
            "passed": error == nil && checks.values.allSatisfy { $0 }, "check_count": checks.count,
            "checks": checks, "events": events, "geometry_diagnostics": geometryDiagnostics, "duration_seconds": Date().timeIntervalSince(began),
            "final_phase": phase.rawValue, "final_stage": currentStage.rawValue,
            "interaction_hook_count": totalInteractions,
            "scope": "Native AVPlayer clips, growth transitions, ring controls, gestures, daily care quotas and adult rewards. Injected time exercises 300/450/600-second inactivity deadlines and 600/1200-second sleep timers. Native mouse events cover ten-tap soothing through a head-pat transition, streak gaps, entry protection and single-click waking. Each appearance plays real entry, sleep and exit segments in invisible windows with isolated saves."
        ]
        if let error { report["error"] = error }
        if let keychainError { report["keychain_error"] = keychainError }
        do {
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic)
        } catch { fputs("Cannot write behavior runtime report: \(error)\n", stderr) }
        NSApp.terminate(nil)
    }
}
