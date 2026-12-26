import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fatalError("FAIL: \(name)") }
    checks += 1
}
func expectError(_ name: String, _ operation: () throws -> Void) {
    do { try operation() } catch { checks += 1; return }
    fatalError("FAIL: \(name): expected an error")
}
func adopted() -> PetLifecycleState {
    var state = PetLifecycleState()
    state.beginAdoption()
    state.completeAdoption()
    return state
}
func familiar() -> PetLifecycleState {
    var state = adopted()
    state.breakIce()
    return state
}

var state = PetLifecycleState()
check(state.adoption == .waiting && state.intimacy == 0 && state.currentLevel == 0,
      "new pet waits for adoption at Lv.0")
check(state.needsFrozenCare && state.actualStage == .kitten && state.displayedStage == .kitten,
      "care is frozen and newborn is a kitten")
state.completeAdoption()
state.breakIce()
state.updateIntimacy(816)
check(state == PetLifecycleState(), "neither completion, touch nor scores bypass unopened carrier")
state.applySynchronizedAppearance(.adult, revision: 0)
check(state.appearanceMode == .adult && state.appearanceRevision == 0 && state.displayedStage == .kitten,
      "first revision zero is accepted but appearance cannot bypass the kitten opening")
state.beginAdoption()
let opening = state
state.beginAdoption()
state.breakIce()
state.updateIntimacy(816)
check(state == opening && state.adoption == .opening, "opening is idempotent and not yet interactive care")
state.completeAdoption()
check(state.adoption == .adopted && state.currentLevel == 0 && state.needsFrozenCare,
      "completed adoption stays Lv.0 with care frozen")
check(state.displayedStage == .adult && !state.clothingEligible && !state.canDisplayClothing,
      "adult appearance cannot grant adult eligibility")
state.updateIntimacy(816)
check(state.intimacy == 0 && state.actualStage == .kitten, "score ingress cannot replace first touch")
state.breakIce()
check(state.intimacy == 1 && state.currentLevel == 1 && state.highestUnlockedLevel == 1 && !state.needsFrozenCare,
      "first touch enters Lv.1 and enables normal care")
let onceTouched = state
state.breakIce()
state.beginAdoption()
state.completeAdoption()
check(state == onceTouched, "repeated first-touch and adoption callbacks do not award again")

for (points, level, stage) in [
    (1, 1, GrowthStage.kitten), (19, 1, .kitten), (20, 2, .kitten), (99, 2, .kitten),
    (100, 3, .youth), (219, 3, .youth), (220, 4, .youth), (399, 4, .youth),
    (400, 5, .adult), (599, 5, .adult), (600, 6, .adult), (815, 6, .adult), (816, 7, .adult)
] {
    var boundary = familiar()
    boundary.updateIntimacy(points)
    check(boundary.currentLevel == level && boundary.highestUnlockedLevel == level
          && boundary.actualStage == stage && boundary.displayedStage == stage,
          "level and stage boundary at \(points)")
}

state = familiar()
state.updateIntimacy(100)
state.updateIntimacy(1)
check(state.intimacy == 100 && state.currentLevel == 3 && state.highestUnlockedLevel == 3 && state.actualStage == .youth
      && state.displayedStage == .youth, "youth does not regress after decay")
state.updateIntimacy(400)
state.updateIntimacy(1)
check(state.intimacy == 400 && state.highestUnlockedLevel == 5 && state.actualStage == .adult && state.clothingEligible,
      "adult and unlocked capability remain after decay")
let unchangedScore = state.intimacy, unchangedUnlocks = state.highestUnlockedLevel
for (index, mode) in AppearanceMode.allCases.enumerated() {
    state.applySynchronizedAppearance(mode, revision: index)
    check(state.intimacy == unchangedScore && state.highestUnlockedLevel == unchangedUnlocks
          && state.actualStage == .adult && state.adoption == .adopted,
          "\(mode.rawValue) appearance leaves progression and adoption intact")
    check(state.displayedStage == (mode.fixedStage ?? .adult), "\(mode.rawValue) chooses display only")
    check(state.clothingEligible && state.canDisplayClothing == (state.displayedStage == .adult),
          "\(mode.rawValue) hides incompatible clothes without losing eligibility")
}
state.applySynchronizedAppearance(.kitten, revision: 4)
state.updateIntimacy(600)
check(state.currentLevel == 6 && state.displayedStage == .kitten && state.actualStage == .adult,
      "growth continues under fixed kitten appearance")
state.updateIntimacy(1)
state.applySynchronizedAppearance(.automatic, revision: 5)
check(state.actualStage == .adult && state.displayedStage == .adult && state.highestUnlockedLevel == 6,
      "restoring automatic uses real adulthood at the Lv.6 floor")
let newest = state
for revision in [-1, 0, 4, 5] { state.applySynchronizedAppearance(.youth, revision: revision) }
check(state == newest, "negative, stale, duplicate and conflicting equal revisions are ignored")
state.applySynchronizedAppearance(.youth, revision: 8)
check(state.appearanceRevision == 8 && state.displayedStage == .youth, "out-of-order newer revision wins")

state = familiar()
state.applySynchronizedAppearance(.kitten, revision: 0)
state.updateIntimacy(100)
check(state.actualStage == .youth && state.displayedStage == .kitten,
      "actual youth growth proceeds while kitten appearance is fixed")
state.updateIntimacy(400)
check(state.actualStage == .adult && state.displayedStage == .kitten && state.clothingEligible,
      "actual adulthood and eligibility proceed while kitten appearance is fixed")
state.applySynchronizedAppearance(.automatic, revision: 1)
check(state.actualStage == .adult && state.displayedStage == .adult && state.intimacy == 400,
      "restoring automatic reveals the stage reached behind fixed appearance")

state = familiar()
state.updateIntimacy(Int.min)
check(state.intimacy == 1, "negative score clamps to Lv.1 floor without overflow")
state.updateIntimacy(Int.max)
check(state.intimacy == 816 && state.currentLevel == 7 && state.actualStage == .adult,
      "oversized score clamps to 816 without overflow")
state.updateIntimacy(1)
check(state.intimacy == 816 && state.highestUnlockedLevel == 7, "maximum level locks permanently")
state.applySynchronizedAppearance(.kitten, revision: 0)
check(state.intimacy == 816 && state.displayedStage == .kitten && state.clothingEligible,
      "maximum lock does not block appearance-only changes")

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("DesktopPetLifecycleTests-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let url = root.appendingPathComponent("save/lifecycle.json")
let store = try PetLifecycleStore(url: url)
check(store.state == PetLifecycleState() && !fm.fileExists(atPath: url.path), "missing save is a fresh pet without an eager write")
let didChange = try store.transaction { $0.completeAdoption() }
check(!didChange && !fm.fileExists(atPath: url.path), "no-op does not write a save")
try store.transaction { $0.beginAdoption() }
let reopenedOpening = try PetLifecycleStore(url: url)
check(reopenedOpening.state.adoption == .opening, "interrupted opening survives restart")
try reopenedOpening.transaction { $0.completeAdoption() }
let reopenedAdopted = try PetLifecycleStore(url: url)
check(reopenedAdopted.state.adoption == .adopted && reopenedAdopted.state.intimacy == 0,
      "restart after opening does not repeat adoption or award points")
try reopenedAdopted.transaction { $0.breakIce(); $0.updateIntimacy(400); $0.updateIntimacy(1) }
try reopenedAdopted.transaction { $0.applySynchronizedAppearance(.kitten, revision: 12) }
let offline = try PetLifecycleStore(url: url)
check(offline.state == reopenedAdopted.state && offline.state.displayedStage == .kitten
      && offline.state.actualStage == .adult, "offline restart retains progression and synchronized appearance separately")
let savedBytes = try Data(contentsOf: url)
let staleChanged = try offline.transaction { $0.applySynchronizedAppearance(.adult, revision: 11) }
let bytesAfterStale = try Data(contentsOf: url)
check(!staleChanged && savedBytes == bytesAfterStale, "stale sync neither changes memory nor rewrites save")
try offline.transaction { $0.applySynchronizedAppearance(.automatic, revision: 13) }
let autoRestart = try PetLifecycleStore(url: url)
check(autoRestart.state.displayedStage == .adult && autoRestart.state.intimacy == 400,
      "restored automatic appearance persists against historical growth")
try autoRestart.transaction { $0.updateIntimacy(816) }
let maxRestart = try PetLifecycleStore(url: url)
try maxRestart.transaction { $0.updateIntimacy(1) }
check(maxRestart.state.intimacy == 816, "permanent maximum survives process restart")

let blockedParent = root.appendingPathComponent("blocked")
let blockedStore = try PetLifecycleStore(url: blockedParent.appendingPathComponent("lifecycle.json"))
try Data("obstacle".utf8).write(to: blockedParent)
expectError("failed write is reported") { try blockedStore.transaction { $0.beginAdoption() } }
check(blockedStore.state == PetLifecycleState(), "failed write leaves in-memory state unchanged")
let obstacleBytes = try Data(contentsOf: blockedParent)
check(obstacleBytes == Data("obstacle".utf8), "failed write preserves existing obstacle")
try fm.removeItem(at: blockedParent)
let retryChanged = try blockedStore.transaction { $0.beginAdoption() }
let afterRetry = try PetLifecycleStore(url: blockedParent.appendingPathComponent("lifecycle.json"))
check(retryChanged && blockedStore.state.adoption == .opening && afterRetry.state == blockedStore.state,
      "retry after a disk error commits once the write can succeed")

let malformedURL = root.appendingPathComponent("malformed.json")
let malformed = Data("{broken".utf8)
try malformed.write(to: malformedURL)
expectError("corrupt save is rejected") { _ = try PetLifecycleStore(url: malformedURL) }
let stillMalformed = try Data(contentsOf: malformedURL)
check(stillMalformed == malformed, "corrupt save is preserved, not silently reset")
for version in [0, 6, Int.max] {
    let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": version, "state": [:]])
    try bytes.write(to: malformedURL)
    expectError("unsupported save version \(version)") { _ = try PetLifecycleStore(url: malformedURL) }
    let preserved = try Data(contentsOf: malformedURL)
    check(preserved == bytes, "unsupported version \(version) is not replaced")
}
// Keep real legacy layouts independent of the current encoder.
let validStateObject: [String: Any] = [
    "adoption": "adopted", "intimacy": 1, "highestUnlockedLevel": 1,
    "actualStage": "kitten", "appearanceMode": "automatic", "appearanceRevision": -1
]
let invalidFields: [[String: Any]] = [
    ["intimacy": -1], ["intimacy": 817], ["highestUnlockedLevel": 0], ["highestUnlockedLevel": 8],
    ["actualStage": "adult"], ["adoption": "waiting"], ["appearanceMode": "invalid"],
    ["appearanceRevision": -2], ["appearanceMode": "kitten", "appearanceRevision": -1],
    ["highestUnlockedLevel": 7, "actualStage": "adult"],
    ["intimacy": 0], ["highestUnlockedLevel": 5, "actualStage": "youth"]
]
for (index, fields) in invalidFields.enumerated() {
    let invalid = validStateObject.merging(fields) { _, replacement in replacement }
    let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "state": invalid])
    try bytes.write(to: malformedURL)
    expectError("invalid lifecycle invariant \(index)") { _ = try PetLifecycleStore(url: malformedURL) }
    let preserved = try Data(contentsOf: malformedURL)
    check(preserved == bytes, "invalid lifecycle invariant \(index) preserves file")
}
let directoryInsteadOfSave = root.appendingPathComponent("directory-save")
try fm.createDirectory(at: directoryInsteadOfSave, withIntermediateDirectories: true)
expectError("read errors other than no-such-file propagate") { _ = try PetLifecycleStore(url: directoryInsteadOfSave) }
let defaultURL = try PetLifecycleStore.defaultURL()
check(defaultURL.path.hasSuffix("/Application Support/invalid.example.DesktopPet/lifecycle.json"), "stable application support location")
check(GrowthStage.allCases.map(\.idleShotID) == ["S03", "S11", "S20"], "display stages map to accepted idle shots")
check(GrowthStage.allCases.map(\.title) == ["幼年期", "青年期", "成年期"], "user-approved stage names")

var shanghai = Calendar(identifier: .gregorian)
shanghai.timeZone = TimeZone(identifier: "Asia/Shanghai")!
let iso = ISO8601DateFormatter()
let today = iso.date(from: "2026-12-03T04:00:00Z")!
let tomorrow = today.addingTimeInterval(86_400)
var taps = PetLifecycleState()
check(taps.awardHeadPat(at: today, calendar: shanghai) == 0 && taps.headPatDay == nil,
      "head tap cannot award before adoption")
taps.beginAdoption()
check(taps.awardHeadPat(at: today, calendar: shanghai) == 0, "opening tap cannot spend daily allowance")
taps.completeAdoption()
check(taps.awardHeadPat(at: today, calendar: shanghai) == 1 && taps.intimacy == 1
      && taps.dailyHeadPatCount(at: today, calendar: shanghai) == 1,
      "first touch breaks ice and uses one of three daily awards")
check(taps.awardHeadPat(at: today, calendar: shanghai) == 1 && taps.intimacy == 2,
      "second real tap earns exactly one")
check(taps.awardHeadPat(at: today, calendar: shanghai) == 1 && taps.intimacy == 3,
      "third real tap earns exactly one")
let exhausted = taps
check(taps.awardHeadPat(at: today, calendar: shanghai) == 0 && taps.intimacy == exhausted.intimacy
      && taps.headPatCount == exhausted.headPatCount, "fourth tap leaves score and allowance unchanged")
let afterFourth = taps
check(taps.dailyHeadPatCount(at: tomorrow, calendar: shanghai) == 0 && taps == afterFourth,
      "reading next-day allowance has no persistence mutation")
check(taps.awardHeadPat(at: today.addingTimeInterval(-86_400), calendar: shanghai) == 0
      && taps.intimacy == afterFourth.intimacy && taps.headPatCount == afterFourth.headPatCount,
      "backwards day never replays an allowance")
check(taps.awardHeadPat(at: tomorrow, calendar: shanghai) == 1 && taps.intimacy == 2
      && taps.headPatCount == 1 && taps.headPatDay == "2026-12-04",
      "first award on a later local day resets the durable count")
let future = today.addingTimeInterval(10 * 86_400)
check(taps.awardHeadPat(at: future, calendar: shanghai) == 1, "future clock day is remembered")
let afterFuture = taps
check(taps.awardHeadPat(at: tomorrow, calendar: shanghai) == 0 && taps.intimacy == afterFuture.intimacy
      && taps.headPatDay == afterFuture.headPatDay && taps.headPatCount == afterFuture.headPatCount,
      "returning from a future date cannot farm older days")
var midnight = adopted()
let beforeMidnight = iso.date(from: "2026-12-03T15:59:59Z")!
let afterMidnight = beforeMidnight.addingTimeInterval(1)
for _ in 0..<3 { midnight.awardHeadPat(at: beforeMidnight, calendar: shanghai) }
check(midnight.awardHeadPat(at: afterMidnight, calendar: shanghai) == 1
      && midnight.headPatDay == "2026-12-04" && midnight.headPatCount == 1,
      "allowance resets at local midnight instead of UTC midnight")
var losAngeles = Calendar(identifier: .gregorian)
losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
let beforeTimezoneRollback = midnight
check(midnight.awardHeadPat(at: afterMidnight, calendar: losAngeles) == 0
      && midnight.headPatDay == beforeTimezoneRollback.headPatDay
      && midnight.headPatCount == beforeTimezoneRollback.headPatCount
      && midnight.intimacy == beforeTimezoneRollback.intimacy, "moving to an older civil date cannot reset daily awards")
var crossing = familiar()
crossing.updateIntimacy(99)
crossing.applySynchronizedAppearance(.kitten, revision: 1)
check(crossing.awardHeadPat(at: today, calendar: shanghai) == 1 && crossing.actualStage == .youth
      && crossing.highestUnlockedLevel == 3 && crossing.displayedStage == .kitten,
      "tap growth updates true unlocks while preserving fixed kitten appearance")
var ceiling = familiar()
ceiling.updateIntimacy(815)
check(ceiling.awardHeadPat(at: today, calendar: shanghai) == 1 && ceiling.intimacy == 816,
      "last available point reaches the permanent ceiling")
let atCeiling = ceiling
check(ceiling.awardHeadPat(at: today, calendar: shanghai) == 0
      && ceiling.awardHeadPat(at: tomorrow, calendar: shanghai) == 0
      && ceiling.intimacy == atCeiling.intimacy && ceiling.dailyHeadPatCount(at: tomorrow, calendar: shanghai) == 0,
      "full affinity never manufactures a +1 or consumes an award")

let legacyURL = root.appendingPathComponent("legacy-head-pat.json")
let legacyBytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "state": validStateObject])
try legacyBytes.write(to: legacyURL)
let legacy = try PetLifecycleStore(url: legacyURL)
check(legacy.state.intimacy == 1 && legacy.state.dailyHeadPatCount(at: today, calendar: shanghai) == 0,
      "legacy migration preserves score without inventing a historical tap date")
let legacyAfterRead = try Data(contentsOf: legacyURL)
check(legacyAfterRead == legacyBytes, "reading legacy save does not rewrite it")
let legacyNoop = try legacy.transaction { $0.breakIce() }
let legacyAfterNoop = try Data(contentsOf: legacyURL)
check(!legacyNoop && legacyAfterNoop == legacyBytes,
      "legacy no-op does not migrate or reset history")
var earned = 0
try legacy.transaction { earned = $0.awardHeadPat(at: today, calendar: shanghai) }
let migratedObject = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyURL)) as! [String: Any]
check(earned == 1 && migratedObject["schemaVersion"] as? Int == 4 && legacy.state.intimacy == 2,
      "first real mutation atomically writes schema 4 and actual delta")
let migrated = try PetLifecycleStore(url: legacyURL)
check(migrated.state == legacy.state && migrated.state.headPatCount == 1,
      "new daily count and score survive real file reload")
try migrated.transaction { _ = $0.awardHeadPat(at: today, calendar: shanghai) }
let migratedAgain = try PetLifecycleStore(url: legacyURL)
try migratedAgain.transaction { _ = $0.awardHeadPat(at: today, calendar: shanghai) }
let beforeFourthRestart = migratedAgain.state
var fourthAward = -1
try migratedAgain.transaction { fourthAward = $0.awardHeadPat(at: today, calendar: shanghai) }
check(fourthAward == 0 && migratedAgain.state.intimacy == beforeFourthRestart.intimacy && migratedAgain.state.headPatCount == 3,
      "process reloads cannot reset the daily cap")

let patParent = root.appendingPathComponent("pat-save")
let patURL = patParent.appendingPathComponent("save.json")
let patStore = try PetLifecycleStore(url: patURL)
try patStore.transaction {
    $0.beginAdoption(); $0.completeAdoption()
    _ = $0.awardHeadPat(at: today, calendar: shanghai)
}
let beforeWriteFailure = patStore.state
let patBackup = root.appendingPathComponent("pat-backup")
try fm.moveItem(at: patParent, to: patBackup)
try Data("obstacle".utf8).write(to: patParent)
expectError("head-pat write failure is reported") {
    try patStore.transaction { _ = $0.awardHeadPat(at: today, calendar: shanghai) }
}
check(patStore.state == beforeWriteFailure && patStore.state.intimacy == 1 && patStore.state.headPatCount == 1,
      "failed award write advances neither score nor daily allowance")
try fm.removeItem(at: patParent)
try fm.moveItem(at: patBackup, to: patParent)
try patStore.transaction { _ = $0.awardHeadPat(at: today, calendar: shanghai) }
check(patStore.state.intimacy == 2 && patStore.state.headPatCount == 2,
      "retry after failed award commits exactly one point")

let validAwardObject = validStateObject.merging(["headPatDay": "2026-12-04", "headPatCount": 1]) {
    _, replacement in replacement
}
let invalidAllowances: [[String: Any]] = [
    ["headPatCount": -1], ["headPatCount": 4], ["headPatCount": NSNull()],
    ["headPatDay": NSNull()], ["headPatDay": "2026-02-30"], ["headPatDay": "2026-13-01"],
    ["headPatDay": "2026-1-01"], ["headPatDay": "0000-01-01"],
    ["headPatCount": 0], ["headPatDay": "tomorrow"]
]
for (index, fields) in invalidAllowances.enumerated() {
    let invalid = validAwardObject.merging(fields) { _, replacement in replacement }
    let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "state": invalid])
    try bytes.write(to: malformedURL)
    expectError("invalid head-pat allowance \(index)") { _ = try PetLifecycleStore(url: malformedURL) }
    let invalidPreserved = try Data(contentsOf: malformedURL)
    check(invalidPreserved == bytes, "invalid allowance \(index) preserves file")
}
for removed in [["headPatDay"], ["headPatCount"], ["headPatDay", "headPatCount"]] {
    var incomplete = validAwardObject
    removed.forEach { incomplete.removeValue(forKey: $0) }
    let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "state": incomplete])
    try bytes.write(to: malformedURL)
    expectError("schema 2 rejects missing allowance \(removed)") { _ = try PetLifecycleStore(url: malformedURL) }
}
let giftURL = root.appendingPathComponent("gifts/save.json")
let giftStore = try PetLifecycleStore(url: giftURL)
let giftOwner = UUID().uuidString
let otherOwner = UUID().uuidString
let sticker = PetGiftReward(itemId: "雪糕纪念贴纸", quantity: 2)
let gift = PetGift(giftId: "winter", title: "礼盒", message: "咪的贴纸！", rewards: [sticker, sticker])
expectError("a gift needs a device-bound save") { try giftStore.creditGift(gift, deviceId: giftOwner) }
try giftStore.transaction { $0.eventDeviceID = giftOwner }
expectError("a gift cannot credit another device") { try giftStore.creditGift(gift, deviceId: otherOwner) }
expectError("a receipt cannot be confirmed before credit") {
    try giftStore.acknowledgeGift(gift.giftId, deviceId: giftOwner)
}
let firstCredit = try giftStore.creditGift(gift, deviceId: giftOwner.lowercased())
check(firstCredit && giftStore.state.giftRewardBalances == [sticker.itemId: 4]
      && giftStore.state.pendingGiftClaimIDs == [gift.giftId], "credit and pending acknowledgement commit together")
let creditedData = try Data(contentsOf: giftURL)
let creditedObject = try JSONSerialization.jsonObject(with: creditedData) as! [String: Any]
check(creditedObject["schemaVersion"] as? Int == 5, "older apps cannot discard an opened gift")
let relaunchedGifts = try PetLifecycleStore(url: giftURL)
let retryCredit = try relaunchedGifts.creditGift(gift, deviceId: giftOwner)
check(!retryCredit && relaunchedGifts.state.giftRewardBalances == [sticker.itemId: 4]
      && relaunchedGifts.state.pendingGiftClaimIDs == [gift.giftId], "relaunch can retry acknowledgement without crediting again")
let changedGift = PetGift(giftId: gift.giftId, title: gift.title, message: gift.message, rewards: [])
expectError("an immutable gift id cannot change contents") {
    try relaunchedGifts.creditGift(changedGift, deviceId: giftOwner)
}
expectError("another device cannot acknowledge a local gift") {
    try relaunchedGifts.acknowledgeGift(gift.giftId, deviceId: otherOwner)
}
let ack = try relaunchedGifts.acknowledgeGift(gift.giftId, deviceId: giftOwner)
let repeatedAck = try relaunchedGifts.acknowledgeGift(gift.giftId, deviceId: giftOwner)
check(ack && !repeatedAck && relaunchedGifts.state.pendingGiftClaimIDs.isEmpty,
      "replayed server acknowledgement is idempotent")
let letter = PetGift(giftId: "letter", title: "纸条", message: "给人留的话！", rewards: [])
try relaunchedGifts.creditGift(letter, deviceId: giftOwner)
try relaunchedGifts.transaction { $0.restoreGrowth(familiar().growthSnapshot(asOfDay: "2026-12-03")) }
let restoredGifts = try PetLifecycleStore(url: giftURL)
check(restoredGifts.state.giftRewardBalances == [sticker.itemId: 4] && restoredGifts.state.pendingGiftClaimIDs == [letter.giftId]
      && restoredGifts.state.giftReceipts[letter.giftId]?.gift == letter
      && restoredGifts.state.giftReceipts[gift.giftId]?.acknowledged == true, "growth restore preserves both settled and pending local gifts")
expectError("a wholesale save reset cannot erase gift credits") { try restoredGifts.transaction { $0 = PetLifecycleState() } }
let invalidGift = PetGift(giftId: "bad", title: "test", message: "", rewards: [.init(itemId: "snack", quantity: 0)])
expectError("invalid rewards cannot be credited") { try restoredGifts.creditGift(invalidGift, deviceId: giftOwner) }
var missingLedger = creditedObject
var damagedState = missingLedger["state"] as! [String: Any]
damagedState.removeValue(forKey: "giftReceipts")
missingLedger["state"] = damagedState
try JSONSerialization.data(withJSONObject: missingLedger).write(to: malformedURL)
expectError("a truncated current gift ledger cannot reopen as an empty ledger") {
    _ = try PetLifecycleStore(url: malformedURL)
}
let equivalentSpellingA = PetGift(giftId: "caf\u{e9}", title: "信", message: "", rewards: [sticker])
let equivalentSpellingB = PetGift(giftId: "cafe\u{301}", title: "信", message: "", rewards: [sticker])
try restoredGifts.creditGift(equivalentSpellingA, deviceId: giftOwner)
try restoredGifts.creditGift(equivalentSpellingB, deviceId: giftOwner)
try restoredGifts.acknowledgeGift(equivalentSpellingA.giftId, deviceId: giftOwner)
let separateReceipts = try PetLifecycleStore(url: giftURL)
check(separateReceipts.state.giftReceipts[equivalentSpellingA.giftId]?.acknowledged == true
      && separateReceipts.state.giftReceipts[equivalentSpellingB.giftId]?.acknowledged == false
      && separateReceipts.state.giftRewardBalances[sticker.itemId] == 8,
      "two distinct server gift identifiers retain separate credits and acknowledgement across restart")
print("PASS: \(checks) lifecycle, growth, appearance isolation and persistence checks")
