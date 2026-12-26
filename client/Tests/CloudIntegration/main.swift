import Foundation

let source = UUID().uuidString.lowercased(), target = UUID().uuidString.lowercased()
let sourceKeys = TestCredentials(), targetKeys = TestCredentials()
let a = try pairing(source, credentials: sourceKeys, loseReceipt: true)
let b = try pairing(target, credentials: targetKeys, loseReceipt: false)
let sourceURL = folder.appendingPathComponent("source.json"), targetURL = folder.appendingPathComponent("target.json")
var sourceStore = try PetLifecycleStore(url: sourceURL), targetStore = try PetLifecycleStore(url: targetURL)
var sourceClient = client(source, a, sourceStore), targetClient = client(target, b, targetStore)
let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
try sourceStore.transaction {
    $0.beginAdoption()
    $0.completeAdoption()
    _ = $0.recordInteraction(.petHead, at: yesterday)
    $0.updateIntimacy(419)
}
assertSync(sourceClient, succeeds: true, "source uploads original growth and receives its receipts")
assertSync(targetClient, succeeds: true, "target uploads its independent unopened save")
let priorIDs = Set(inspect(source)["receipts"] as! [String])

fault("offline")
try sourceStore.transaction { _ = $0.recordInteraction(.petHead, at: yesterday) }
let pending = Set(sourceStore.state.pendingEvents.map { $0.eventId.uuidString.lowercased() })
check(!pending.isEmpty && sourceStore.state.intimacy == 420 && sourceStore.state.drawQuota.remaining == 4,
      "offline head pat grants the 420 milestone and stores the queued event")
assertSync(sourceClient, succeeds: false, "offline heartbeat leaves the event queued")
fault("events")
assertSync(sourceClient, succeeds: false, "loss of the event response after commit leaves the event pending")
sourceStore = try PetLifecycleStore(url: sourceURL)
check(Set(sourceStore.state.pendingEvents.map { $0.eventId.uuidString.lowercased() }) == pending,
      "event IDs survive a client restart after response loss")
sourceClient = client(source, a, sourceStore)
assertSync(sourceClient, succeeds: true, "reconnect resubmits the same event IDs")
check(Set(inspect(source)["receipts"] as! [String]) == priorIDs.union(pending) && sourceStore.state.pendingEvents.isEmpty,
      "Flask records one receipt per interaction and Swift removes confirmed events")
let sourceSave = inspect(source)["save"] as! JSON
let raw = sourceSave["growthSnapshot"] as! JSON
check(raw["version"] as? Int == 1 && raw["intimacy"] as? Int == 420 &&
      (raw["todayCounts"] as? [String:Int])?["petHead"] == 2 && (sourceSave["todayCounts"] as? [String:Int])?["petHead"] == 0,
      "v1 cloud archive preserves yesterday's raw care counters across the local date boundary")

for (mode, stage) in [("kitten", GrowthStage.kitten), ("auto", GrowthStage.adult)] {
    let change = admin("PUT", "/\(source)/appearance", ["mode": mode])
    let version = (change["appearanceControl"] as! JSON)["version"] as! Int
    assertSync(sourceClient, succeeds: true, "source applies administrator appearance \(mode)")
    assertSync(sourceClient, succeeds: true, "source reports the applied appearance revision")
    let reported = rows(source)["reportedAppearance"] as! JSON
    check(sourceStore.state.actualStage == .adult && sourceStore.state.displayedStage == stage &&
          sourceStore.state.drawQuota.remaining == 4 && sourceStore.state.intimacy == 420 &&
          reported["appliedAppearanceVersion"] as? Int == version && reported["displayStage"] as? String == stage.rawValue,
          "dashboard reflects source's actual display; growth and rewards remain correct")
}
check((rows(target)["save"] as? JSON)?["adopted"] as? Bool == false, "changing source appearance leaves target unopened")

func scheduleRestore(_ version: Int) -> String {
    let requestID = UUID().uuidString.lowercased()
    let answer = admin("POST", "/\(target)/inherit", ["sourceDeviceId": source, "requestId": requestID, "confirmOverwrite": true])
    check(answer["version"] as? Int == version && answer["inheritanceId"] as? String == requestID,
          "administrator schedules an addressed version \(version) restore")
    return requestID
}

let restoreID = scheduleRestore(1)
let originalTargetBytes = try Data(contentsOf: targetURL)
for damaged in ["wrongDevice", "truncatedSnapshot"] {
    fault(damaged)
    assertSync(targetClient, succeeds: false, "reject \(damaged) response before applying its restore")
    let preserved = try Data(contentsOf: targetURL)
    check(preserved == originalTargetBytes && inspect(target)["pending"] as? String == restoreID,
          "\(damaged) leaves both the original target file and the queued server command intact")
}
fault("restoreAck")
assertSync(targetClient, succeeds: false, "interrupt the restore acknowledgement after server commit")
targetStore = try PetLifecycleStore(url: targetURL)
check(targetStore.state.intimacy == 420 && targetStore.state.todayCounts == sourceStore.state.todayCounts &&
      targetStore.state.headPatDay == sourceStore.state.headPatDay && targetStore.state.lastSettledDay == sourceStore.state.lastSettledDay &&
      targetStore.state.drawQuota == sourceStore.state.drawQuota && targetStore.state.eventDeviceID == target,
      "restart restores the original growth ledger, dates and counters under the target identity")
try targetStore.transaction { _ = $0.recordInteraction(.feed, at: yesterday) }
targetClient = client(target, b, targetStore)
assertSync(targetClient, succeeds: true, "retry restore acknowledgement after restart and an intervening interaction")
assertSync(targetClient, succeeds: true, "subsequent heartbeats converge on the target's current progress")
let restored = inspect(target)
check(restored["pending"] is NSNull && restored["applied"] as? String == restoreID &&
      (restored["save"] as? JSON)?["intimacy"] as? Int == 422 && targetStore.state.intimacy == 422 &&
      (inspect(source)["save"] as? JSON)?["intimacy"] as? Int == 420, "restoring once preserves later target-only progress")

try sourceStore.transaction { _ = $0.recordInteraction(.feed) }
fault("legacy")
assertSync(sourceClient, succeeds: true, "old source sends its summary without a complete snapshot")
let legacyID = scheduleRestore(0)
fault("restoreAck")
assertSync(targetClient, succeeds: false, "legacy restore survives a lost server acknowledgement")
targetStore = try PetLifecycleStore(url: targetURL)
let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
let retryTomorrow = PetHeartbeat(deviceId: target, state: targetStore.state, mode: .desktop, at: tomorrow)
check(retryTomorrow.appliedInheritanceId?.uuidString.lowercased() == legacyID && retryTomorrow.todayCounts["feed"] == 1 &&
      targetStore.state.dailyCounts(at: tomorrow).feed == 0, "v0 ACK after midnight freezes the original summary's nonzero counters")
check(inspect(target)["applied"] as? String == legacyID && targetStore.state.intimacy == sourceStore.state.intimacy &&
      targetStore.state.todayCounts.feed == 1 && targetStore.state.drawQuota.remaining == 4,
      "legacy recovery uses the available daily summary and preserves earned draws")

// The server can accept a new administrator command after committing the first
// ACK even when the target is still retrying the earlier receipt.
try sourceStore.transaction { _ = $0.recordInteraction(.water) }
assertSync(sourceClient, succeeds: true, "source advances before a new transfer")
let nextID = scheduleRestore(1)
targetClient = client(target, b, targetStore)
assertSync(targetClient, succeeds: true, "old acknowledgement can receive and confirm a newer inheritance command")
check(inspect(target)["applied"] as? String == nextID && targetStore.state.intimacy == sourceStore.state.intimacy &&
      targetStore.state.pendingInheritance == nil && targetStore.state.todayCounts.water == 1,
      "newer command wins and removes its own pending acknowledgement")

func claimedOnServer(_ giftId: String) -> Bool {
    let gifts = admin("GET", "/\(source)/gifts")["gifts"] as! [JSON]
    return gifts.first { $0["giftId"] as? String == giftId }!["claimed"] as! Bool
}

func forceClaim(_ giftId: String, using credentials: TestCredentials) -> Int {
    let reply = fixture(["op": "device", "method": "POST", "path": "/api/pet/gifts/claim",
                         "headers": ["X-Pet-Token": credentials.pairedToken], "body": ["giftId": giftId]])
    return reply["status"] as! Int
}

let now = Int(Date().timeIntervalSince1970)
let due = now + 3600
_ = fixture(["op": "clock", "now": now])
let immediate = "instant-preview", scheduled = "scheduled-preview"
_ = admin("POST", "/\(source)/gifts", ["giftId": immediate, "title": "第一份礼盒", "message": "咪把礼物留给人！",
                                     "rewards": [["itemId": "雪糕纪念贴", "quantity": 2]]])
_ = admin("POST", "/\(source)/gifts", ["giftId": scheduled, "title": "准点礼盒", "message": "到时间啦！",
                                     "rewards": [["itemId": "雪糕纪念贴", "quantity": 3]],
                                     "deliverAt": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(due)))])
var notified: [String] = []
sourceClient.onPendingGifts = { notified = $0.map(\.giftId) }
assertSync(sourceClient, succeeds: true, "heartbeat fetches the immediate gift notification")
check(notified == [immediate], "only the due gift appears in the target's heartbeat")
let visibleGifts = try pendingGifts(sourceClient)
check(visibleGifts.map(\.giftId) == [immediate], "gift details list shows only the immediate delivery")
let present = visibleGifts[0]
check(present.title == "第一份礼盒" && present.message == "咪把礼物留给人！" &&
      present.rewards.count == 1 && present.rewards[0].itemId == "雪糕纪念贴" && present.rewards[0].quantity == 2,
      "the native model receives the administrator's title, message and reward quantities")
check(try pendingGifts(targetClient).isEmpty && forceClaim(immediate, using: targetKeys) == 404,
      "another paired device cannot see or claim the addressed gift")
check(forceClaim(scheduled, using: sourceKeys) == 404, "even the addressed device cannot claim a scheduled gift early")

fault("beforeGiftClaim")
if case .success = claim(present, with: sourceClient) { fatalError("offline claim must leave a pending acknowledgement") }
sourceStore = try PetLifecycleStore(url: sourceURL)
check(sourceStore.state.giftRewardBalances["雪糕纪念贴"] == 2 &&
      sourceStore.state.giftReceipts[immediate]?.acknowledged == false && !claimedOnServer(immediate),
      "local rewards and pending receipt survive restart before the server receives a claim")
sourceClient = client(source, a, sourceStore)
fault("giftClaimAck")
assertSync(sourceClient, succeeds: false, "interrupt the claim response after Flask commits it")
sourceStore = try PetLifecycleStore(url: sourceURL)
check(claimedOnServer(immediate) && sourceStore.state.giftReceipts[immediate]?.acknowledged == false &&
      sourceStore.state.giftRewardBalances["雪糕纪念贴"] == 2,
      "the administrator sees the claim while the interrupted Mac has one reward credit and retains its receipt")
sourceClient = client(source, a, sourceStore)
assertSync(sourceClient, succeeds: true, "restart resends the saved gift acknowledgement")
let afterRetry = try pendingGifts(sourceClient)
check(sourceStore.state.giftReceipts[immediate]?.acknowledged == true && sourceStore.state.pendingGiftClaimIDs.isEmpty &&
      afterRetry.isEmpty, "confirmed gift leaves the reminder and retry queue")
try claim(present, with: sourceClient).get()
check(sourceStore.state.giftRewardBalances["雪糕纪念贴"] == 2 && sourceStore.state.giftReceipts.count == 1 &&
      forceClaim(immediate, using: sourceKeys) == 200, "repeating the claim leaves one reward entry and an idempotent service receipt")

_ = fixture(["op": "clock", "now": due - 1])
check(try pendingGifts(sourceClient).isEmpty, "one second before the scheduled delivery the mailbox is empty")
_ = fixture(["op": "clock", "now": due])
sourceClient.onPendingGifts = { notified = $0.map(\.giftId) }
assertSync(sourceClient, succeeds: true, "a heartbeat at the delivery boundary refreshes the gift summary")
let atDue = try pendingGifts(sourceClient)
check(notified == [scheduled] && atDue.map(\.giftId) == [scheduled] && !claimedOnServer(scheduled),
      "the scheduled gift becomes visible at its exact due time and remains unopened")
try claim(atDue[0], with: sourceClient).get()
assertSync(sourceClient, succeeds: true, "the next heartbeat clears the scheduled gift notification")
let reopened = try PetLifecycleStore(url: sourceURL)
check(notified.isEmpty && claimedOnServer(scheduled) && reopened.state.giftRewardBalances["雪糕纪念贴"] == 5 &&
      reopened.state.giftReceipts.count == 2 && reopened.state.pendingGiftClaimIDs.isEmpty,
      "both distinct gift quantities survive restart and all administrator receipts are confirmed")
check(targetStore.state.giftRewardBalances.isEmpty && targetStore.state.giftReceipts.isEmpty &&
      (admin("GET", "/\(target)/gifts")["gifts"] as? [JSON])?.isEmpty == true,
      "both deliveries and all reward credits remain isolated to the preview device")

// Both simulated installations read the same release configuration. Each call
// recreates the native pairing client, with only that Mac's keychain surviving.
let releaseCode = fixture(["op": "releaseConfig"])["autoPairCode"] as! String
func autoConnect(_ device: String, _ credentials: TestCredentials) -> Result<PetSyncConfiguration?, Error> {
    let pairing = PetCloudPairing(baseURL: endpoint, autoPairCode: releaseCode,
                                 credentials: credentials, session: session)
    return waitFor { pairing.connect(deviceId: device, completion: $0) }
}

let firstMac = UUID().uuidString.lowercased(), secondMac = UUID().uuidString.lowercased()
let firstKeys = TestCredentials(), secondKeys = TestCredentials()
fault("offline")
if case .success = autoConnect(firstMac, firstKeys) { fatalError("first launch should be offline") }
check(inspect(firstMac).isEmpty, "offline first launch creates no server device")
fault("pair")
if case .success = autoConnect(firstMac, firstKeys) { fatalError("pair confirmation should be lost") }
check(inspect(firstMac)["role"] as? String == "visitor", "reconnect registers the first visitor before its confirmation is lost")
guard let firstConfig = try autoConnect(firstMac, firstKeys).get(),
      let secondConfig = try autoConnect(secondMac, secondKeys).get() else {
    fatalError("both release installations must finish pairing without an invitation")
}
check(inspect(secondMac)["role"] as? String == "visitor" && firstKeys.pairedToken != secondKeys.pairedToken &&
      firstKeys.pairedToken != releaseCode && secondKeys.pairedToken != releaseCode,
      "the same release registers two visitors with independent device credentials")

for (device, config, interaction) in [(firstMac, firstConfig, PetCareInteraction.feed), (secondMac, secondConfig, .water)] {
    let store = try PetLifecycleStore(url: folder.appendingPathComponent(device + ".json"))
    try store.transaction {
        $0.beginAdoption()
        $0.completeAdoption()
        _ = $0.recordInteraction(.petHead)
        _ = $0.recordInteraction(interaction)
    }
    let queued = Set(store.state.pendingEvents.map { $0.eventId.uuidString.lowercased() })
    assertSync(client(device, config, store), succeeds: true, "newly paired visitor synchronizes its first heartbeat and interactions")
    let saved = inspect(device)
    let counts = (saved["save"] as! JSON)["todayCounts"] as! [String: Int]
    check(!queued.isEmpty && Set(saved["receipts"] as! [String]) == queued && store.state.pendingEvents.isEmpty &&
          counts["feed"] == (interaction == .feed ? 1 : 0) && counts["water"] == (interaction == .water ? 1 : 0),
          "each visitor's cloud archive and event receipts match its own Mac")
}
let firstArchive = inspect(firstMac), secondArchive = inspect(secondMac)
let firstCounts = (firstArchive["save"] as! JSON)["todayCounts"] as! [String: Int]
check(firstCounts["feed"] == 1 && firstCounts["water"] == 0 &&
      Set(firstArchive["receipts"] as! [String]).isDisjoint(with: secondArchive["receipts"] as! [String]),
      "the second visitor's heartbeat and events leave the first visitor's archive intact")
session.invalidateAndCancel()
