import Foundation

var checks = 0
func check(_ result: Bool, _ description: String, line: Int = #line) {
    if !result { fatalError("Status test line \(line): \(description)") }
    checks += 1
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 0)!
let start = ISO8601DateFormatter().date(from: "2027-05-12T12:00:00Z")!

func adopted() -> PetLifecycleState {
    var state = PetLifecycleState()
    state.beginAdoption()
    state.completeAdoption()
    return state
}

func familiar(_ score: Int) -> PetLifecycleState {
    var state = adopted()
    _ = state.recordInteraction(.petHead, at: start, calendar: calendar)
    state.updateIntimacy(score)
    return state
}

func button(_ action: PetAction, in snapshot: PetStatusSnapshot) -> PetStatusQuickAction {
    guard let entry = snapshot.quickActions.first(where: { $0.action == action }) else {
        fatalError("Missing quick action \(action)")
    }
    return entry
}

func testCard() {
    let waiting = PetStatusSnapshot(state: PetLifecycleState())
    check(waiting.adoption == .waiting && waiting.stageText.isEmpty && waiting.activityText == "等待领养",
          "carrier shows adoption status before an appearance is visible")
    check(waiting.quickActions.allSatisfy { !$0.enabled && !$0.hint.isEmpty }, "unopened carrier offers no care interactions")
    check(waiting.symbolName == "pawprint.fill" && waiting.pendingGiftCount == 0, "unopened carrier has no care alarms")
    var juvenile = PetLifecycleState()
    juvenile.beginAdoption()
    let opening = PetStatusSnapshot(state: juvenile)
    check(opening.activityText != waiting.activityText && opening.stageText == waiting.stageText, "opening distinguishes itself from waiting")
    juvenile.completeAdoption()
    let before = PetStatusSnapshot(state: juvenile)
    check(before.bubble == "摸一下咪，就当认识啦！" && before.intimacy == 0 && before.level == 0,
          "the Lv.0 card invites the first touch")
    check(before.quickActions.map(\.action) == [.feed, .water, .play], "only food, water and ball are exposed; no head tap or sleep shortcut")
    check(!button(.feed, in: before).enabled && !button(.water, in: before).enabled && !button(.play, in: before).enabled,
          "Lv.0 has no feeding, water or ball yet")
    let levelOne = PetStatusSnapshot(state: familiar(1))
    check(button(.feed, in: levelOne).enabled && button(.water, in: levelOne).enabled && !button(.play, in: levelOne).enabled,
          "first head tap unlocks food and water")
    check(button(.play, in: levelOne).hint.contains("2"), "play discloses its actual level requirement")
    let levelTwo = PetStatusSnapshot(state: familiar(20))
    check(levelTwo.quickActions.allSatisfy(\.enabled), "level two unlocks all three shortcuts")
    var adult = familiar(405)
    adult.updateIntimacy(12)
    adult.applySynchronizedAppearance(.kitten, revision: 5)
    let original = adult
    let card = PetStatusSnapshot(state: adult, action: .chase)
    check(card.level == 5 && card.maxUnlockedLevel == 5 && card.intimacy == 400, "displayed numeric level follows real affinity")
    check(adult.actualStage == .adult && card.stageText == "幼年期",
          "a synchronized kitten appearance displays a single stage word despite historical adulthood")
    check(card.levelText == "Lv.5 朝夕相伴" && card.affinityText == "400 / 600" &&
          card.affinityProgress == 0, "after decay all affinity labels follow today's level")
    check(button(.play, in: card).enabled, "a fixed kitten retains the adult's historical unlocks")
    check(adult == original, "building the presentation has no game or event side effects")
    adult.applySynchronizedAppearance(.automatic, revision: 6)
    let automatic = PetStatusSnapshot(state: adult)
    check(automatic.stageText == GrowthStage.adult.title && automatic.intimacy == 400, "automatic mode uses permanent real growth")
}

func testSegmentedAffinity() {
    let stages = [
        (0, 1, "初次见面"), (1, 20, "初次相识"), (20, 100, "暗中观察"), (100, 220, "熟悉彼此"),
        (220, 400, "黏人小猫"), (400, 600, "朝夕相伴"), (600, 816, "形影不离"), (816, 816, "专属偏爱")
    ]
    for (level, stage) in stages.enumerated() {
        let (lower, upper, title) = stage
        let card = PetStatusSnapshot(state: lower == 0 ? adopted() : familiar(lower))
        check(card.levelText == "Lv.\(level) \(title)", "level \(level) shows its given name")
        check(card.affinityText == "\(lower) / \(upper)", "level \(level) numbers use the cumulative score and next goal")
        check(card.affinityProgress == (level == 7 ? 1 : 0), "level \(level) starts at zero except the locked maximum")
        if upper - lower > 1 {
            let last = PetStatusSnapshot(state: familiar(upper - 1))
            check(last.affinityText == "\(upper - 1) / \(upper)" && last.affinityProgress < 1 &&
                  abs(last.affinityProgress - Double(upper - 1 - lower) / Double(upper - lower)) < 0.00001,
                  "last point in level \(level) stays below a full bar")
        }
    }
    let halfway = PetStatusSnapshot(state: familiar(60))
    check(halfway.affinityText == "60 / 100" && halfway.affinityProgress == 0.5,
          "total score and segment progress have different origins")
}

func testDailyProgress() {
    var state = familiar(20)
    for action in [PetCareInteraction.petHead, .petHead, .petHead, .feed, .feed, .feed, .water, .playCursor, .playBall] {
        _ = state.recordInteraction(action, at: start, calendar: calendar)
    }
    let before = state
    let today = PetStatusSnapshot(state: state, at: start, calendar: calendar)
    check(today.todayCounts == PetDailyCounts(petHead: 3, feed: 2, water: 1, play: 1),
          "daily progress counts only scored interactions and both play actions share one slot")
    let tomorrow = PetStatusSnapshot(state: state, at: start.addingTimeInterval(86400), calendar: calendar)
    check(tomorrow.todayCounts == PetDailyCounts(), "next-day card projects fresh allowances before the next interaction")
    check(before == state, "displaying daily allowances does not charge decay or persist new counters")
}

func testAvailability() {
    let state = familiar(20)
    for (snapshot, name) in [(PetStatusSnapshot(state: state, hidden: true), "hidden"),
                             (PetStatusSnapshot(state: state, paused: true), "paused"),
                             (PetStatusSnapshot(state: state, playbackAvailable: false), "suspended playback"),
                             (PetStatusSnapshot(state: state, action: .lift), "drag")] {
        check(snapshot.quickActions.allSatisfy { !$0.enabled && !$0.hint.isEmpty }, "\(name) has no active care shortcuts")
    }
    let eating = PetStatusSnapshot(state: state, action: .feed)
    check(!button(.feed, in: eating).enabled && button(.water, in: eating).enabled, "reject repeated current action but allow switching")
    let entering = PetStatusSnapshot(state: state, action: .sleep, isEnteringSleep: true)
    check(entering.bubble == "咪先钻进窝里！" && entering.activityText == "正在入窝" &&
          entering.quickActions.allSatisfy { !$0.enabled && $0.hint == "雪糕正在入窝" }, "bed entry disables care and has its own message")
    let sleeping = PetStatusSnapshot(state: state, action: .sleep)
    check(sleeping.quickActions.map(\.action) == [.feed, .water, .play] &&
          sleeping.quickActions.allSatisfy { !$0.enabled }, "sleep has no wake button and prevents care shortcuts")
    check(sleeping.bubble.contains("点") && sleeping.activityText.contains("睡"), "sleeping card directs wake clicks to the cat")
    let waking = PetStatusSnapshot(state: state, action: .wake)
    check(waking.quickActions.map(\.action) == [.feed, .water, .play] && waking.quickActions.allSatisfy { !$0.enabled },
          "all care shortcuts stay disabled until the wake animation finishes")

}

func testAlerts() {
    var state = familiar(420)
    _ = state.settleCare(at: start.addingTimeInterval(50 * 86400), calendar: calendar)
    let quiet = PetStatusSnapshot(state: state)
    check(quiet.pendingGiftCount == 0 && quiet.symbolName == "pawprint.fill" && state.drawQuota.remaining == 4,
          "long absence and earned lottery draws do not create status alerts")
    let gifts = PetStatusSnapshot(state: state, pendingGiftCount: 2)
    check(gifts.pendingGiftCount == 2 && gifts.symbolName == "gift.fill" && gifts.toolTip.contains("2"),
          "two actual pending gifts produce the gift icon and its correct count")
    check(PetStatusSnapshot(state: state, pendingGiftCount: -1).pendingGiftCount == 0,
          "invalid negative gift count never produces a badge")
    let waiting = PetStatusSnapshot(state: PetLifecycleState(), pendingGiftCount: 1)
    check(waiting.pendingGiftCount == 1 && waiting.symbolName == "gift.fill", "a carrier can still display a confirmed gift")
}

testCard()
testSegmentedAffinity()
testDailyProgress()
testAvailability()
testAlerts()

func testLoginPreference() {
    func scenario(preserve: Bool, _ body: (PetLoginItem, UserDefaults) -> Void) {
        let suite = "invalid.example.DesktopPet.status-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let item = service(preferences)
        item.applyInitialDefault(preserveCurrentSetting: preserve)
        body(item, preferences)
    }
    var actual: PetLoginStatus = .off
    var registrations = 0
    var removals = 0
    var settingsOpened = 0
    var failRegister = false
    var approvalNeeded = false
    func service(_ preferences: UserDefaults) -> PetLoginItem {
        PetLoginItem(preferences: preferences, readStatus: { actual }, register: {
            registrations += 1
            if approvalNeeded { actual = .requiresApproval }
            else if failRegister { throw CocoaError(.fileWriteNoPermission) }
            else { actual = .on }
        }, unregister: { removals += 1; actual = .off }, openSettings: { settingsOpened += 1 })
    }
    scenario(preserve: false) { item, prefs in
        check(item.status == .on && registrations == 1, "clean release install registers on first launch")
        item.applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == 1, "default setup is idempotent")
        actual = .off
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(actual == .off && registrations == 1, "external System Settings opt-out persists across relaunch")
        item.setEnabled(true)
        check(actual == .on && registrations == 2, "explicit opt-in registers after prior opt-out")
        item.setEnabled(true)
        check(registrations == 2, "explicit on while enabled is a no-op")
        item.setEnabled(false)
        check(actual == .off && removals == 1, "explicit disable unregisters")
        item.setEnabled(false)
        check(removals == 1, "explicit off while unregistered is idempotent")
    }
    scenario(preserve: true) { item, prefs in
        check(registrations == 2 && item.status == .off, "upgrading an existing companion preserves local opt-out")
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == 2 && actual == .off, "preserved setting cannot turn on after later relaunch")
    }
    actual = .requiresApproval
    scenario(preserve: false) { item, _ in
        check(registrations == 2 && settingsOpened == 0, "startup does not re-register pending approval or open Settings")
        item.setEnabled(true)
        check(settingsOpened == 1 && actual == .requiresApproval, "user can open approval settings from the menu")
        item.setEnabled(false)
        check(removals == 2 && actual == .off, "pending login request can be withdrawn")
    }
    failRegister = true
    scenario(preserve: false) { item, prefs in
        check(item.lastError != nil && item.status == .off && registrations == 3, "registration failure stays visible without enabling login")
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == 3, "startup failure is not retried every launch")
        failRegister = false
        approvalNeeded = true
        item.setEnabled(true)
        check(item.lastError == nil && actual == .requiresApproval && registrations == 4, "explicit retry reflects approval status")
    }
    actual = .on
    scenario(preserve: false) { item, _ in
        check(item.status == .on && registrations == 4 && removals == 2, "keep a previously enabled system registration")
    }
    approvalNeeded = false
    actual = .unavailable
    let beforeUnavailable = registrations
    scenario(preserve: false) { item, prefs in
        check(item.status == .on && registrations == beforeUnavailable + 1,
              "fresh release tries registration when the OS has never found its login item")
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == beforeUnavailable + 1, "successful initial discovery does not repeat at relaunch")
    }
    actual = .unavailable
    failRegister = true
    scenario(preserve: false) { item, prefs in
        check(item.lastError != nil && item.status == .unavailable && registrations == beforeUnavailable + 2,
              "unrecognized login item reports a failed initial request")
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == beforeUnavailable + 2 && actual == .unavailable,
              "failed first-time discovery cannot cause a registration loop on relaunch")
        failRegister = false
        item.setEnabled(true)
        check(item.lastError == nil && item.status == .on && registrations == beforeUnavailable + 3,
              "system discovery can be retried explicitly after the failure")
    }
    actual = .unavailable
    scenario(preserve: true) { item, prefs in
        check(item.status == .unavailable && registrations == beforeUnavailable + 3,
              "preserved development or upgraded install skips discovery registration")
        service(prefs).applyInitialDefault(preserveCurrentSetting: false)
        check(registrations == beforeUnavailable + 3,
              "preserved unrecognized item remains untouched in a later production launch")
    }
    for path in ["/tmp/DesktopPet/.build/DesktopPet.app", "/tmp/DerivedData/Build/Products/Release/DesktopPet.app",
                 "/home/build/Build/Products/Release/DesktopPet.app"] {
        check(PetLoginItem.isDevelopmentBuild(URL(fileURLWithPath: path)), "development build preserves startup setting: \(path)")
    }
    check(!PetLoginItem.isDevelopmentBuild(URL(fileURLWithPath: "/Applications/雪糕.app")), "installed release gets first-run default")
}

testLoginPreference()
print("\(checks) status presentation and login preference checks passed.")
