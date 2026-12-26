import AppKit
import AVFoundation

/// Opt-in native integration checks. Every window is transparent from creation,
/// every save is temporary, and synthetic events stay inside this process.
final class LifecycleRuntimeCheck {
    private enum Phase: String {
        case waiting, firstOpening, pausedOpening, hiddenOpening, resumedOpening
        case restartedOpening, adopted, youth, adult, fixedKitten, restartedKitten
        case restoredAdult, restartedAdult
    }

    private let catalog: AnimationCatalog
    private let folder: URL
    private let reportURL: URL
    private let temporaryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DesktopPet-T14-" + UUID().uuidString, isDirectory: true)
    private var saveURL: URL { temporaryDirectory.appendingPathComponent("lifecycle.json") }
    private var lifecycle: PetLifecycleController?
    private var timer: Timer?
    private var phase: Phase = .waiting
    private var began = Date()
    private var phaseBegan = Date()
    private var checks: [String: Bool] = [:]
    private var events: [[String: Any]] = []
    private var pausedTime: Double = 0
    private var finished = false

    init(catalog: AnimationCatalog, folder: URL, reportURL: URL) {
        self.catalog = catalog
        self.folder = folder
        self.reportURL = reportURL
    }

    func start() {
        began = Date()
        phaseBegan = began
        do {
            try replaceController()
            guard let pet = lifecycle else { return }
            check("fresh_save_waits_for_adoption", pet.state.adoption == .waiting && pet.state.intimacy == 0)
            check("carrier_uses_S01", pet.desktop.currentShot.id == "S01")
            check("carrier_temporarily_pinned", pet.desktop.pinned && pet.desktop.panel.level == .floating)
            check("carrier_is_centered", NSScreen.main.map {
                abs(pet.desktop.panel.frame.midX - $0.visibleFrame.midX) < 1 &&
                abs(pet.desktop.panel.frame.midY - $0.visibleFrame.midY) < 1
            } ?? false)
            check("unadopted_has_no_daily_credits", pet.state.todayCounts == PetDailyCounts())
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        } catch { finish(error: error.localizedDescription) }
    }

    private func replaceController() throws {
        lifecycle?.stop()
        lifecycle = nil
        let store = try PetLifecycleStore(url: saveURL)
        let pet = try PetLifecycleController(store: store, catalog: catalog, folder: folder,
                                             preferences: nil, invisible: true)
        pet.onError = { [weak self] message in self?.finish(error: message) }
        lifecycle = pet
        check("all_test_windows_invisible", pet.desktop.panel.alphaValue == 0)
        check("windows_never_take_keyboard_focus", !pet.desktop.panel.canBecomeKey && !pet.desktop.panel.canBecomeMain)
    }

    private func tick() {
        guard !finished, let pet = lifecycle else { return }
        if Date().timeIntervalSince(began) > 55 {
            finish(error: "Native playback check timed out in \(phase.rawValue).")
            return
        }
        if pet.desktop.video.player.error != nil || pet.desktop.video.player.currentItem?.error != nil {
            finish(error: "AVPlayer reported an error in \(phase.rawValue).")
            return
        }
        let elapsed = Date().timeIntervalSince(phaseBegan)
        do {
            switch phase {
            case .waiting:
                guard ready(pet), pet.desktop.video.completedLoops >= 1,
                      let body = opaquePoint(pet, headOnly: false) else { return }
                check("carrier_actually_loops", true)
                sendClick(pet, at: body)
                check("opaque_carrier_click_starts_opening", pet.state.adoption == .opening)
                check("opening_uses_S02", pet.desktop.currentShot.id == "S02")
                check("opening_is_saved_before_playback", try PetLifecycleStore(url: saveURL).state.adoption == .opening)
                let state = pet.state
                pet.handleClick(at: body)
                check("repeated_opening_click_is_idempotent", pet.state == state)
                advance(.firstOpening)
            case .firstOpening:
                guard ready(pet), pet.desktop.video.player.currentTime().seconds >= 1, let body = opaquePoint(pet, headOnly: false) else { return }
                let openingState = pet.state
                for _ in 0..<10 { sendClick(pet, at: body) }
                check("ten_body_clicks_while_opening_do_not_start_a_nap", pet.state == openingState &&
                      pet.behavior?.inNapCycle == false && pet.desktop.currentShot.id == "S02")
                pet.desktop.setPaused(true)
                pausedTime = pet.desktop.video.player.currentTime().seconds
                advance(.pausedOpening)
            case .pausedOpening:
                guard elapsed >= 1.25 else { return }
                check("pause_does_not_finish_adoption", pet.state.adoption == .opening && pet.desktop.video.player.rate == 0)
                check("paused_opening_time_is_stable", abs(pet.desktop.video.player.currentTime().seconds - pausedTime) < 0.15)
                pet.desktop.setHidden(true)
                pet.desktop.setPaused(false)
                pausedTime = pet.desktop.video.player.currentTime().seconds
                advance(.hiddenOpening)
            case .hiddenOpening:
                guard elapsed >= 1.25 else { return }
                check("hidden_opening_stays_unadopted", pet.state.adoption == .opening && !pet.desktop.panel.isVisible)
                check("hidden_opening_time_is_stable", pet.desktop.video.player.rate == 0 && abs(pet.desktop.video.player.currentTime().seconds - pausedTime) < 0.15)
                pet.desktop.setHidden(false)
                advance(.resumedOpening)
            case .resumedOpening:
                guard pet.desktop.video.player.currentTime().seconds > pausedTime + 0.4 else { return }
                check("show_resumes_opening", pet.state.adoption == .opening && pet.desktop.video.playbackEnabled)
                try replaceController()
                check("interrupted_opening_restarts_S02", lifecycle?.state.adoption == .opening && lifecycle?.desktop.currentShot.id == "S02")
                check("interrupted_opening_stays_pinned", lifecycle?.desktop.pinned == true)
                check("restarted_opening_begins_at_start", (lifecycle?.desktop.video.player.currentTime().seconds ?? 999) < 0.5)
                advance(.restartedOpening)
            case .restartedOpening:
                guard pet.state.adoption == .adopted else { return }
                check("real_opening_end_commits_adoption", elapsed >= 7)
                check("adoption_is_persisted", try PetLifecycleStore(url: saveURL).state.adoption == .adopted)
                check("adoption_returns_to_desktop_layer", !pet.desktop.pinned && pet.desktop.panel.level.rawValue < NSWindow.Level.normal.rawValue)
                check("adoption_starts_kitten_Lv0", pet.state.intimacy == 0 && pet.state.currentLevel == 0 && pet.state.displayedStage == .kitten && pet.desktop.currentShot.id == "S03")
                check("Lv0_has_no_daily_credits", pet.state.todayCounts == PetDailyCounts())
                advance(.adopted)
            case .adopted:
                guard ready(pet), let head = opaquePoint(pet, headOnly: true) else { return }
                pet.desktop.setPaused(true)
                sendClick(pet, at: CGPoint(x: 1, y: 1))
                check("transparent_click_does_not_break_ice", pet.state.intimacy == 0)
                let oldFrame = pet.desktop.panel.frame
                send(pet, type: .leftMouseDown, at: head)
                send(pet, type: .leftMouseDragged, at: CGPoint(x: head.x + 20, y: head.y))
                check("synthetic_drag_moves_window", pet.desktop.video.dragging && pet.desktop.panel.frame.origin != oldFrame.origin)
                send(pet, type: .leftMouseUp, at: CGPoint(x: head.x + 20, y: head.y))
                check("drag_does_not_break_ice", pet.state.intimacy == 0 && !pet.desktop.video.dragging)
                pet.desktop.panel.setFrame(oldFrame, display: true)
                send(pet, type: .leftMouseDown, at: head)
                pet.desktop.video.finishDragging()
                send(pet, type: .leftMouseUp, at: head)
                check("cancelled_press_does_not_break_ice", pet.state.intimacy == 0)
                sendClick(pet, at: head)
                check("opaque_head_click_breaks_ice_once", pet.state.intimacy == 1 && pet.state.currentLevel == 1)
                let announcement = pet.behavior?.overlay.displayedBubble ?? ""
                check("first_touch_announces_level_one_and_food_water_unlocks", ["Lv.1", "初次相识", "吃饭", "添水"].allSatisfy { announcement.contains($0) })
                check("first_touch_shows_one_point_and_heart", pet.behavior?.overlay.displayedAffectionDelta == 1 && pet.behavior?.overlay.displaysFeedbackHeart == true)
                sendClick(pet, at: head)
                check("duplicate_head_click_during_same_action_does_not_award", pet.state.intimacy == 1)
                check("first_touch_counts_toward_daily_head_limit", pet.state.dailyHeadPatCount() == 1)
                check("first_touch_is_durable", try PetLifecycleStore(url: saveURL).state.intimacy == 1)
                pet.desktop.setPaused(false)
                let anchor = foot(pet)
                try pet.updateIntimacy(100)
                check("100_points_selects_youth_S11", pet.state.actualStage == .youth && pet.desktop.currentShot.id == "S11")
                check("youth_keeps_ground_anchor", close(foot(pet), anchor))
                advance(.youth)
            case .youth:
                guard ready(pet) else { return }
                check("youth_video_decodes", true)
                try pet.updateIntimacy(20)
                check("youth_score_stops_at_level_three_floor", pet.state.intimacy == 100 && pet.state.currentLevel == 3 && pet.state.actualStage == .youth && pet.state.highestUnlockedLevel == 3 && pet.desktop.currentShot.id == "S11")
                let anchor = foot(pet)
                try pet.updateIntimacy(400)
                check("400_points_selects_adult_S20", pet.state.actualStage == .adult && pet.state.highestUnlockedLevel == 5 && pet.desktop.currentShot.id == "S20")
                check("first_adult_growth_grants_three_durable_draws", try PetLifecycleStore(url: saveURL).state.drawQuota.remaining == 3)
                check("adult_keeps_ground_anchor", close(foot(pet), anchor))
                advance(.adult)
            case .adult:
                guard ready(pet) else { return }
                check("adult_video_decodes", true)
                let anchor = foot(pet)
                let quota = pet.state.drawQuota
                let counts = pet.state.todayCounts
                try pet.applySynchronizedAppearance(.kitten, revision: 1)
                check("fixed_appearance_preserves_draws_and_daily_counts", quota == pet.state.drawQuota && counts == pet.state.todayCounts)
                check("fixed_kitten_uses_S03", pet.state.displayedStage == .kitten && pet.desktop.currentShot.id == "S03")
                check("appearance_keeps_growth_data", pet.state.intimacy == 400 && pet.state.actualStage == .adult && pet.state.highestUnlockedLevel == 5)
                check("appearance_keeps_ground_anchor", close(foot(pet), anchor))
                check("kitten_appearance_hides_clothing_without_relocking", pet.state.clothingEligible && !pet.state.canDisplayClothing)
                advance(.fixedKitten)
            case .fixedKitten:
                guard ready(pet) else { return }
                try replaceController()
                check("fixed_appearance_survives_restart", lifecycle?.state.appearanceMode == .kitten && lifecycle?.desktop.currentShot.id == "S03")
                check("restart_does_not_replay_carrier", lifecycle?.state.adoption == .adopted && lifecycle?.desktop.pinned == false)
                advance(.restartedKitten)
            case .restartedKitten:
                guard ready(pet) else { return }
                let state = pet.state
                try pet.applySynchronizedAppearance(.youth, revision: 1)
                try pet.applySynchronizedAppearance(.adult, revision: 0)
                check("duplicate_or_stale_appearance_revision_is_ignored", pet.state == state)
                try pet.updateIntimacy(20)
                check("adult_floor_keeps_growth_and_fixed_appearance", pet.state.intimacy == 400 && pet.state.actualStage == .adult && pet.state.displayedStage == .kitten && pet.state.highestUnlockedLevel == 5)
                let anchor = foot(pet)
                try pet.applySynchronizedAppearance(.automatic, revision: 2)
                check("automatic_restores_adult_appearance_at_its_level_floor", pet.state.intimacy == 400 && pet.state.currentLevel == 5 && pet.state.actualStage == .adult && pet.desktop.currentShot.id == "S20")
                check("automatic_restores_clothing_visibility", pet.state.canDisplayClothing)
                check("automatic_keeps_ground_anchor", close(foot(pet), anchor))
                advance(.restoredAdult)
            case .restoredAdult:
                guard ready(pet) else { return }
                try replaceController()
                check("adult_floor_survives_restart", lifecycle?.state.actualStage == .adult && lifecycle?.state.intimacy == 400 && lifecycle?.desktop.currentShot.id == "S20")
                check("adult_gift_survives_score_drop_and_restart", lifecycle?.state.drawQuota.remaining == 3 && lifecycle?.state.drawQuota.awardedThresholds == [400])
                advance(.restartedAdult)
            case .restartedAdult:
                guard ready(pet) else { return }
                check("adopted_restart_stays_at_desktop_layer", !pet.desktop.pinned && pet.desktop.panel.level.rawValue < NSWindow.Level.normal.rawValue)
                try verifyRestoredPlayback(pet)
                check("all_runtime_players_remained_error_free", true)
                finish(error: nil)
            }
        } catch { finish(error: error.localizedDescription) }
    }

    private func verifyRestoredPlayback(_ pet: PetLifecycleController) throws {
        guard let behavior = pet.behavior,
              let day = PetLifecycleState.localDayKey(for: Date(), calendar: .current) else {
            check("inheritance_uses_native_controller", false)
            return
        }
        let adult = pet.state.growthSnapshot(asOfDay: day)
        func restore(_ growth: PetGrowthSnapshot) throws {
            try pet.store.transaction { $0.restoreGrowth(growth) }
            pet.refreshAfterInheritance()
        }
        check("inheritance_starts_from_active_adult", behavior.perform(.feed))
        try restore(adult)
        check("inheritance_same_stage_cancels_previous_action", pet.desktop.currentShot.id == "S20" &&
              behavior.activeAction == .idle && pet.desktop.video.allowsDragging)
        var carrier = PetLifecycleState()
        try restore(carrier.growthSnapshot(asOfDay: day))
        check("inheritance_adult_to_carrier_restores_pinned_box", pet.desktop.currentShot.id == "S01" &&
              pet.desktop.pinned && !pet.desktop.video.allowsDragging && !behavior.perform(.feed))
        carrier.beginAdoption()
        try restore(carrier.growthSnapshot(asOfDay: day))
        check("inheritance_opening_replays_box", pet.desktop.currentShot.id == "S02" && !pet.desktop.video.allowsDragging)
        try restore(adult)
        check("inheritance_opening_to_adult_restores_desktop_and_rewards",
              pet.desktop.currentShot.id == "S20" && !pet.desktop.pinned && pet.desktop.video.allowsDragging &&
              pet.state.intimacy == adult.intimacy && pet.state.drawQuota == adult.drawQuota)
    }

    private func ready(_ pet: PetLifecycleController) -> Bool {
        pet.desktop.video.player.currentItem?.status == .readyToPlay &&
        pet.desktop.video.videoLayer.isReadyForDisplay && pet.desktop.video.player.currentTime().seconds > 0.2
    }

    private func opaquePoint(_ pet: PetLifecycleController, headOnly: Bool) -> CGPoint? {
        let video = pet.desktop.video
        video.refreshAlpha()
        let bounds = video.bounds
        let area = headOnly
            ? CGRect(x: bounds.width * 0.21, y: bounds.height * 0.49, width: bounds.width * 0.58, height: bounds.height * 0.48)
            : bounds.insetBy(dx: 2, dy: 2)
        for row in 1..<40 {
            for column in 1..<40 {
                let point = CGPoint(x: area.minX + area.width * CGFloat(column) / 40,
                                    y: area.minY + area.height * CGFloat(row) / 40)
                if video.containsPet(at: point) { return point }
            }
        }
        return nil
    }

    private func sendClick(_ pet: PetLifecycleController, at point: CGPoint) {
        send(pet, type: .leftMouseDown, at: point)
        send(pet, type: .leftMouseUp, at: point)
    }

    private func send(_ pet: PetLifecycleController, type: NSEvent.EventType, at point: CGPoint) {
        let location = pet.desktop.video.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pet.desktop.panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            check("synthetic_mouse_events_can_be_created", false)
            return
        }
        switch type {
        case .leftMouseDown: pet.desktop.video.mouseDown(with: event)
        case .leftMouseDragged: pet.desktop.video.mouseDragged(with: event)
        case .leftMouseUp: pet.desktop.video.mouseUp(with: event)
        default: break
        }
    }

    private func foot(_ pet: PetLifecycleController) -> CGPoint {
        CGPoint(x: pet.desktop.panel.frame.minX + pet.desktop.currentShot.footOffset.x,
                y: pet.desktop.panel.frame.minY + pet.desktop.currentShot.footOffset.y)
    }

    private func close(_ first: CGPoint, _ second: CGPoint) -> Bool {
        abs(first.x - second.x) < 1 && abs(first.y - second.y) < 1
    }

    private func check(_ name: String, _ value: Bool) {
        checks[name] = (checks[name] ?? true) && value
    }

    private func advance(_ next: Phase) {
        events.append(["phase": phase.rawValue, "elapsed_seconds": Date().timeIntervalSince(began)])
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
            if FileManager.default.fileExists(atPath: temporaryDirectory.path) {
                try FileManager.default.removeItem(at: temporaryDirectory)
            }
            check("temporary_save_removed", true)
        } catch { check("temporary_save_removed", false) }
        var report: [String: Any] = [
            "passed": error == nil && checks.values.allSatisfy { $0 },
            "checks": checks, "check_count": checks.count,
            "duration_seconds": Date().timeIntervalSince(began), "events": events,
            "final_phase": phase.rawValue,
            "scope": "Native AVPlayer playback, synthetic in-process mouse gestures, adoption, growth and adult reward persistence. Invisible windows and temporary file saves are reconstructed on restart."
        ]
        if let error { report["error"] = error }
        do {
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: reportURL, options: .atomic)
        } catch { fputs("Cannot write T14 runtime report: \(error)\n", stderr) }
        NSApp.terminate(nil)
    }
}
