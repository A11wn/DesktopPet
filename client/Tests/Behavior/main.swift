import Foundation
import CoreGraphics

var count = 0
func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { fatalError("FAIL: \(description)") }
    count += 1
}
func lifecycle(points: Int = 0) -> PetLifecycleState {
    var state = PetLifecycleState()
    state.beginAdoption()
    state.completeAdoption()
    if points > 0 { state.breakIce(); state.updateIntimacy(points) }
    return state
}

let unopened = PetLifecycleState()
for action in PetAction.allCases {
    var behavior = PetBehaviorState()
    check(!action.isUnlocked(in: unopened) && !behavior.request(action, lifecycle: unopened),
          "\(action) cannot bypass adoption")
}
for (points, level) in [(0, 0), (1, 1), (20, 2), (100, 3), (220, 4), (400, 5), (600, 6), (816, 7)] {
    let state = lifecycle(points: points)
    for action in PetAction.allCases {
        check(action.isUnlocked(in: state) == (level >= action.requiredLevel),
              "\(action) level gate at Lv.\(level)")
    }
    check(PetBehaviorState.bubblesAllowed(state) == (level >= 6), "spontaneous speech gate at Lv.\(level)")
}

let adultUnlock = "可以通过抽奖给咪换好玩玩具和好吃零食啦～"
for (level, milestone) in [(1, "添水"), (2, "玩球"), (3, "青年小猫"), (4, "撒娇"),
                         (5, adultUnlock), (6, "主动"), (7, "专属对话")] {
    let threshold = PetLifecycleState.levelThresholds[level]
    let pet = lifecycle(points: threshold)
    let message = PetBehaviorState.levelUpMessage(from: threshold - 1, previousUnlock: level - 1, to: pet)
    check(message?.contains("Lv.\(level) \(PetLifecycleState.levelTitles[level])") == true &&
          message?.contains(milestone) == true, "first crossing Lv.\(level) announces its title and milestone")
    check(PetBehaviorState.levelUpMessage(from: threshold, previousUnlock: level, to: pet) == nil,
          "staying in Lv.\(level) does not repeat the bubble")
}
var growingKitten = lifecycle(points: 99)
let beforeGrowth = growingKitten
let patGain = growingKitten.recordInteraction(.petHead)
check(patGain == 1 && growingKitten.intimacy == 100 && growingKitten.actualStage == .youth &&
      growingKitten.displayedStage == .youth && growingKitten.highestUnlockedLevel == 3 &&
      growingKitten.drawQuota == beforeGrowth.drawQuota, "a head pat at 99 records the youth milestone without awarding draws")
check(PetBehaviorState.levelUpMessage(from: beforeGrowth.intimacy, previousUnlock: beforeGrowth.highestUnlockedLevel,
                                      to: growingKitten) == "升到 Lv.3 熟悉彼此 啦，咪长成青年小猫啦～",
      "the v1.0 youth announcement celebrates growth only")
var returningAdult = lifecycle(points: 400)
returningAdult.updateIntimacy(398)
let settledBeforeFeed = returningAdult.intimacy
let previousUnlock = returningAdult.highestUnlockedLevel
let foodGain = returningAdult.recordInteraction(.feed)
let returnMessage = PetBehaviorState.levelUpMessage(from: returningAdult.intimacy - foodGain,
                                                    previousUnlock: previousUnlock, to: returningAdult)
check(settledBeforeFeed == 400 && foodGain == 2 && returningAdult.intimacy == 402 && returnMessage == nil &&
      returningAdult.drawQuota.remaining == 3,
      "feeding from the adulthood floor does not repeat its announcement or gift")
check(PetBehaviorState.levelUpMessage(from: 399, previousUnlock: 4, to: lifecycle(points: 816))?.hasSuffix(adultUnlock) == true,
      "a score adjustment crossing multiple tiers still includes the first adulthood announcement")

let kitten = lifecycle()
var state = PetBehaviorState()
check(state.action == .idle, "new behavior is idle")
check(!state.request(.idle, lifecycle: kitten), "identical intent does not restart playback")
check(state.request(.pet, lifecycle: kitten) && state.action == .pet, "Lv.0 allows first head pat")
check(!state.request(.feed, lifecycle: kitten) && state.action == .pet, "locked command preserves current action")
state.complete(.feed)
check(state.action == .pet, "stale completion cannot cancel a newer action")
state.complete(.pet)
check(state.action == .idle, "matching completion returns to idle")
check(!state.request(.wake, lifecycle: kitten), "wake cannot start while already awake")
check(state.request(.sleep, lifecycle: kitten), "sleep can start at Lv.0")
let full = lifecycle(points: 816)
for action in [PetAction.feed, .water, .play, .chase, .walk, .affection, .wardrobe, .chat, .pet, .lift, .idle] {
    check(!state.request(action, lifecycle: full) && state.action == .sleep,
          "sleep blocks \(action) until an explicit wake")
}
check(state.request(.wake, lifecycle: kitten) && state.action == .wake, "sleep requests a wake segment")
check(!state.request(.pet, lifecycle: full) && !state.request(.feed, lifecycle: full) &&
      !state.request(.lift, lifecycle: full) && state.action == .wake,
      "emerging from the den accepts no touch, care, or pickup action")
state.complete(.wake)
check(state.action == .idle, "wake completion returns to idle")
check(state.request(.lift, lifecycle: kitten), "awake pet can still be lifted")
for action in PetAction.allCases where action != .idle {
    check(!state.request(action, lifecycle: full) && state.action == .lift,
          "held pet blocks \(action), including duplicate lift")
}
check(state.request(.idle, lifecycle: kitten) && state.action == .idle, "release returns lifted pet to idle")
for action in [PetAction.walk, .pet, .feed, .water, .play, .chase, .affection] {
    state.complete()
    state.request(action, lifecycle: full)
    check(state.request(.lift, lifecycle: full) && state.action == .lift, "lift interrupts \(action)")
    state.complete(action)
    check(state.action == .lift, "interrupted \(action) callback cannot drop the held pet")
}

check(PetNapSchedule.idleRange == 300...600, "idle duration is sampled between five and ten minutes")
check(PetNapSchedule.napRange == 600...1200, "the stable nap lasts ten to twenty minutes")
var nextIdleDuration: TimeInterval = 300
var idleSamples = 0
var schedule = PetNapSchedule {
    idleSamples += 1
    return nextIdleDuration
}
schedule.advanceAwake(by: 299.5)
check(!schedule.shouldFallAsleep && idleSamples == 1, "the first sampled wait persists while idle")
schedule.advanceAwake(by: 0.5)
check(schedule.shouldFallAsleep, "the shortest sampled wait ends at precisely five minutes")
nextIdleDuration = 456
schedule.recordInteraction()
schedule.advanceAwake(by: 455.5)
check(!schedule.shouldFallAsleep && idleSamples == 2, "interaction starts one freshly sampled interval")
schedule.advanceAwake(by: 0.5)
check(schedule.shouldFallAsleep, "a new inactivity threshold can fall between five and ten minutes")
nextIdleDuration = 600
for duration in [600.0, 847.0, 1200.0] {
    let samplesBeforeNap = idleSamples
    schedule.beginNap(duration: duration)
    schedule.recordInteraction()
    check(idleSamples == samplesBeforeNap, "sleep does not begin another idle countdown")
    schedule.advanceNap(by: duration - 0.5)
    check(!schedule.shouldWake, "a nap of \(duration) seconds does not wake early")
    schedule.advanceNap(by: .nan)
    schedule.advanceNap(by: -20)
    check(!schedule.shouldWake, "invalid clock samples cannot prematurely finish the nap")
    schedule.advanceNap(by: 0.5)
    check(schedule.shouldWake, "each sampled duration wakes on its precise boundary")
    schedule.finishNap()
    schedule.advanceAwake(by: 599)
    check(!schedule.shouldFallAsleep && !schedule.shouldWake && idleSamples == samplesBeforeNap + 1,
          "waking samples a fresh awake deadline once")
    schedule.advanceAwake(by: 1)
    check(schedule.shouldFallAsleep, "post-wake idle time can trigger another full cycle")
}
schedule.beginNap(duration: 1200)
schedule.advanceNap(by: 10)
schedule.finishNap()
check(!schedule.shouldWake && !schedule.shouldFallAsleep && schedule.awakeIdleSeconds == 0,
      "early click wake discards the unfinished nap and starts the next awake period")

var grown = lifecycle(points: 600)
grown.updateIntimacy(1)
grown.applySynchronizedAppearance(.kitten, revision: 0)
check(grown.intimacy == 600 && grown.currentLevel == 6 && grown.displayedStage == .kitten,
      "the Lv.6 floor and a forced kitten appearance remain independent")
check(PetAction.affection.isUnlocked(in: grown) && PetAction.wardrobe.isUnlocked(in: grown),
      "decay and kitten appearance retain historically unlocked abilities")
check(PetBehaviorState.bubblesAllowed(grown), "decay and kitten appearance retain spontaneous speech")
check(!PetAction.chat.isUnlocked(in: grown), "adult real growth alone does not unlock Lv.7 chat")
state.complete()
check(state.request(.affection, lifecycle: grown) && state.action.shotID(for: grown.displayedStage) == "S05",
      "unlocked kitten affection uses kitten nuzzle without changing stage")
let unchanged = grown
state.request(.sleep, lifecycle: grown)
state.request(.lift, lifecycle: grown)
state.complete()
check(grown == unchanged, "behavior requests never change progression or appearance")
var visuallyAdult = lifecycle()
visuallyAdult.applySynchronizedAppearance(.adult, revision: 0)
check(!PetAction.feed.isUnlocked(in: visuallyAdult) && !PetAction.affection.isUnlocked(in: visuallyAdult),
      "forced adult appearance grants no extra capability")

let expected: [(PetAction, [String?])] = [
    (.idle, ["S03", "S11", "S20"]), (.walk, ["S04", "S12", "S21"]),
    (.pet, ["S05", "S13", "S22"]), (.lift, ["S06", "S14", "S23"]),
    (.feed, ["S07", "S15", "S24"]), (.water, ["S08", "S16", "S25"]),
    (.sleep, ["S09", "S17", "S26"]), (.wake, ["S09", "S17", "S26"]),
    (.play, ["S10", "S18", "S27"]), (.chase, ["S04", "S12", "S21"]),
    (.affection, ["S05", "S19", "S28"]),
    (.wardrobe, [nil, nil, nil]), (.chat, [nil, nil, nil])
]
for (action, shots) in expected {
    check(GrowthStage.allCases.map { action.shotID(for: $0) } == shots, "\(action) footage follows displayed stage")
}

let screen = CGRect(x: 0, y: 30, width: 1000, height: 700)
for previous in [true, false] {
    for dx: CGFloat in [-3.99, -1, 0, 1, 3.99] {
        check(PetMovement.chaseMirrored(dx: dx, currentlyMirrored: previous) == previous,
              "near-vertical chase keeps its previous orientation at dx \(dx)")
    }
    for dx: CGFloat in [-100, -4, 4, 100] {
        check(PetMovement.chaseMirrored(dx: dx, currentlyMirrored: previous) == (dx > 0),
              "chase faces left natively and mirrors toward the right at dx \(dx)")
    }
}
let frame = CGRect(x: 100, y: 100, width: 160, height: 120)
func step(_ target: CGPoint, speed: CGFloat = 100, delta: TimeInterval = 0.1, screens: [CGRect] = [screen]) -> CGRect {
    PetMovement.step(from: frame, to: target, speed: speed, delta: delta, screens: screens)
}
check(step(CGPoint(x: 200, y: 100)).origin == CGPoint(x: 110, y: 100), "walking speed is points per second")
check(step(CGPoint(x: 106, y: 108)).origin == CGPoint(x: 106, y: 108), "diagonal arrival does not overshoot")
check(step(CGPoint(x: 103, y: 104)).origin == CGPoint(x: 103, y: 104), "near cursor stops at target")
check(step(CGPoint(x: 200, y: 100), delta: 3600).origin == CGPoint(x: 110, y: 100), "waking after long suspension never leaps")
check(step(frame.origin) == frame, "already at target remains stable")
check(step(CGPoint(x: 200, y: 100), delta: 0) == frame, "zero time does not move")
check(step(CGPoint(x: 200, y: 100), delta: -1) == frame, "clock rollback does not move")
check(step(CGPoint(x: 200, y: 100), delta: .nan) == frame, "invalid time does not move")
check(step(CGPoint(x: 200, y: 100), speed: -2) == frame, "negative speed does not reverse motion")
check(step(CGPoint(x: 200, y: 100), speed: .infinity) == frame, "invalid speed stays finite")
check(step(CGPoint(x: CGFloat.nan, y: 100)) == frame, "invalid cursor target stays finite")
let edge = step(CGPoint(x: 2000, y: -500), speed: 100_000)
check(edge == CGRect(x: 840, y: 30, width: 160, height: 120), "distant cursor cannot pull pet outside visible screen")
let leftScreen = CGRect(x: -1200, y: 0, width: 1200, height: 900)
let leftFrame = CGRect(x: -900, y: 200, width: 160, height: 120)
let leftStep = PetMovement.step(from: leftFrame, to: CGPoint(x: -1100, y: 200), speed: 100, delta: 0.1, screens: [leftScreen, screen])
check(leftStep.origin == CGPoint(x: -910, y: 200), "walk works on negative-coordinate displays")
let confined = PetMovement.step(from: leftFrame, to: CGPoint(x: 500, y: 200), speed: 100_000, delta: 0.1, screens: [leftScreen, screen])
check(confined.maxX == 0, "autonomous target remains on current display")
check(step(CGPoint(x: 200, y: 100), screens: []).origin == CGPoint(x: 110, y: 100), "temporary empty display list remains safe")
let disconnected = PetMovement.step(from: leftFrame, to: CGPoint(x: 100, y: 200), speed: 100, delta: 0.1, screens: [screen])
check(disconnected.minX == 10, "disconnected-screen recovery precedes small movement")
let invalid = PetMovement.step(from: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), to: .zero, speed: 100, delta: 0.1, screens: [screen])
check(invalid == .zero, "invalid frame cannot contaminate native window geometry")

print("PASS: \(count) behavior, capability, footage mapping and movement checks")
