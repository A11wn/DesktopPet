import Foundation

var passed = 0
func check(_ condition: Bool, _ message: String, line: Int = #line) {
    guard condition else { fatalError("Care test at line \(line): \(message)") }
    passed += 1
}

let files = FileManager.default
let folder = files.temporaryDirectory.appendingPathComponent("DesktopPet-CareTests-\(UUID().uuidString)")
try files.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? files.removeItem(at: folder) }

func calendar(_ zone: String) -> Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(identifier: zone)!
    return result
}

let shanghai = calendar("Asia/Shanghai")
let iso = ISO8601DateFormatter()
let firstDay = iso.date(from: "2027-02-20T04:00:00Z")!
func day(_ offset: Int) -> Date { shanghai.date(byAdding: .day, value: offset, to: firstDay)! }

func adopt() -> PetLifecycleState {
    var state = PetLifecycleState()
    state.beginAdoption()
    state.completeAdoption()
    return state
}

func createPlayer(_ score: Int) -> PetLifecycleState {
    var state = adopt()
    _ = state.recordInteraction(.petHead, at: firstDay, calendar: shanghai)
    state.updateIntimacy(score)
    return state
}

func record(_ state: inout PetLifecycleState, _ action: PetCareInteraction, _ date: Date = firstDay) -> Int {
    state.recordInteraction(action, at: date, calendar: shanghai)
}

func saveObject(_ url: URL) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
}

func testDailyCare() {
    var pet = adopt()
    for action in [PetCareInteraction.feed, .water, .playBall, .playCursor, .rollCute] {
        check(record(&pet, action) == 0, "interaction before first touch earns nothing")
    }
    _ = pet.settleCare(at: day(3), calendar: shanghai)
    check(pet.intimacy == 0 && pet.todayCounts == PetDailyCounts(), "unbroken ice freezes daily affinity")

    pet = adopt()
    check(record(&pet, .petHead) == 1, "first head touch begins daily care")
    check(record(&pet, .playBall) == 0 && record(&pet, .playCursor) == 0, "Lv.1 play stays locked")
    check(pet.todayCounts.play == 0, "locked play cannot spend today's play allowance")
    pet.updateIntimacy(20)
    _ = pet.settleCare(at: day(1), calendar: shanghai)
    let before = pet.intimacy
    check(before == 20 && pet.highestUnlockedLevel == 2, "the Lv.2 floor preserves access to play")
    for (action, expected) in [(PetCareInteraction.petHead, [1, 1, 1, 0]),
        (.feed, [2, 2, 0]), (.water, [2, 0]), (.playBall, [3]), (.playCursor, [0])] {
        let actual = expected.map { _ in record(&pet, action, day(1)) }
        check(actual == expected, "\(action) awards exactly its daily quota")
    }
    check(pet.intimacy - before == 12, "complete unlocked care day earns twelve points")
    let counts = pet.todayCounts
    check(counts.petHead == 3 && counts.feed == 2 && counts.water == 1 && counts.play == 1,
          "daily counters track actual scoring interactions")
    check(pet.settleCare(at: day(2), calendar: shanghai) == -3 && pet.intimacy == before + 9,
          "full day followed by midnight nets nine points")
    check(pet.todayCounts.petHead == 0 && pet.todayCounts.feed == 0 &&
          pet.todayCounts.water == 0 && pet.todayCounts.play == 0, "daily limits all reset")
    check(record(&pet, .playCursor, day(2)) == 3 && record(&pet, .playBall, day(2)) == 0,
          "cursor earns the shared allowance when played first")
    let newScore = pet.intimacy
    check(pet.settleCare(at: day(1), calendar: shanghai) == 0 && pet.intimacy == newScore,
          "calendar rollback cannot debit again")
    check(record(&pet, .feed, day(1)) == 0 && pet.todayCounts.feed == 0,
          "calendar rollback cannot issue yesterday's quota")
    check(pet.settleCare(at: day(5), calendar: shanghai) == -9, "three missed midnights settle on return")
    let afterOffline = pet.intimacy
    check(pet.settleCare(at: day(5), calendar: shanghai) == 0 && pet.intimacy == afterOffline,
          "same calendar day cannot settle twice")
    _ = pet.settleCare(at: day(60), calendar: shanghai)
    check(pet.intimacy == 20 && pet.highestUnlockedLevel == 2, "long absence preserves the earned Lv.2 floor")
    let losAngeles = calendar("America/Los_Angeles")
    for (before, after) in [("2027-03-14T08:30:00Z", "2027-03-15T07:30:00Z"),
                            ("2027-11-07T07:30:00Z", "2027-11-08T08:30:00Z")] {
        var regional = adopt()
        let start = iso.date(from: before)!
        let next = iso.date(from: after)!
        _ = regional.recordInteraction(.petHead, at: start, calendar: losAngeles)
        regional.updateIntimacy(30)
        check(regional.settleCare(at: next, calendar: losAngeles) == -3 && regional.intimacy == 27,
              "a 23- or 25-hour civil day counts exactly one midnight")
    }
}

func testLevelFloors() {
    for (level, floor) in PetLifecycleState.levelThresholds.enumerated() where (1...6).contains(level) {
        var pet = createPlayer(floor + 4)
        let quota = pet.drawQuota
        check(pet.settleCare(at: day(1), calendar: shanghai) == -3 && pet.intimacy == floor + 1,
              "Lv.\(level) charges three while the tier has sufficient progress")
        check(pet.settleCare(at: day(365), calendar: shanghai) == -1 && pet.intimacy == floor,
              "Lv.\(level) stops exactly at its own floor after extended absence")
        let before = pet.pendingEvents
        check(pet.settleCare(at: day(366), calendar: shanghai) == 0 && pet.pendingEvents == before &&
              pet.currentLevel == level && pet.drawQuota == quota && pet.todayCounts == PetDailyCounts(),
              "Lv.\(level) at the floor has no phantom deduction or re-award")
        check(before.filter { $0.eventType == "daily_decay" }.map(\.deltaScore) == [-3, -1],
              "Lv.\(level) reports only actual deductions")
    }
}

func testRewards() throws {
    let url = folder.appendingPathComponent("rewards.json")
    let store = try PetLifecycleStore(url: url)
    try store.transaction {
        $0 = createPlayer(399)
        $0.applySynchronizedAppearance(.kitten, revision: 4)
    }
    check(store.state.drawQuota.remaining == 0, "youth has no draw grants at 399")
    try store.transaction { _ = record(&$0, .feed) }
    check(store.state.intimacy == 401 && store.state.drawQuota.remaining == 3,
          "a two-point interaction that skips 400 gives all three adult draws")
    check(store.state.actualStage == .adult && store.state.displayedStage == .kitten,
          "appearance override survives real growth")
    check(store.state.drawQuota.awardedThresholds == [400], "adult bonus has one durable milestone")
    try store.transaction { $0.updateIntimacy(399); $0.updateIntimacy(420) }
    check(store.state.drawQuota.remaining == 4 && store.state.drawQuota.awardedThresholds == [400, 420],
          "advancing from the adult floor grants only the new 420 milestone")
    try store.transaction { $0.updateIntimacy(425) }
    let ledger = store.state.drawQuota
    try store.transaction { _ = $0.settleCare(at: day(3), calendar: shanghai) }
    check(store.state.intimacy == 416, "three midnight deductions reduce 425 to 416")
    try store.transaction {
        _ = record(&$0, .feed, day(3))
        _ = record(&$0, .feed, day(3))
    }
    check(store.state.intimacy == 420 && store.state.drawQuota == ledger,
          "crossing 420 again through real care cannot award the same draw twice")
    try store.transaction { $0.applySynchronizedAppearance(.automatic, revision: 5) }
    check(store.state.drawQuota == ledger && store.state.displayedStage == .adult,
          "restoring automatic appearance leaves the reward ledger untouched")
    let restarted = try PetLifecycleStore(url: url)
    check(restarted.state.drawQuota == ledger, "both balance and awarded thresholds survive restart")
    try restarted.transaction { $0.updateIntimacy(300); $0.updateIntimacy(801) }
    check(restarted.state.drawQuota.remaining == 23, "a jump across every remaining milestone yields 23 draws total")
    check(Set(restarted.state.drawQuota.awardedThresholds) == Set(stride(from: 400, through: 800, by: 20)),
          "all 21 distinct thresholds are recorded")
    try restarted.transaction {
        $0.updateIntimacy(400)
        $0.updateIntimacy(816)
        _ = $0.settleCare(at: day(365), calendar: shanghai)
    }
    check(restarted.state.intimacy == 816 && restarted.state.highestUnlockedLevel == 7 &&
          restarted.state.drawQuota.remaining == 23, "full level never decays or awards duplicate draws")
}

func testMigration() throws {
    for version in [1, 2] {
        let url = folder.appendingPathComponent("schema-\(version).json")
        var old: [String: Any] = ["adoption": "adopted", "intimacy": 4, "highestUnlockedLevel": 1,
            "actualStage": "kitten", "appearanceMode": "youth", "appearanceRevision": 8]
        if version == 2 {
            old["headPatDay"] = "2027-02-20"
            old["headPatCount"] = 3
        }
        let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": version, "state": old])
        try bytes.write(to: url)
        let store = try PetLifecycleStore(url: url)
        check(try Data(contentsOf: url) == bytes, "reading v\(version) does not alter its bytes")
        check(store.state.intimacy == 4 && store.state.displayedStage == .youth && store.state.actualStage == .kitten,
              "v\(version) preserves score, growth, and independent appearance")
        var earned = 0
        try store.transaction {
            _ = $0.settleCare(at: firstDay, calendar: shanghai)
            earned = record(&$0, .petHead)
        }
        check(earned == (version == 2 ? 0 : 1), "migration preserves exactly the known head quota")
        let reopened = try PetLifecycleStore(url: url)
        check(reopened.state == store.state && reopened.state.lastSettledDay == "2027-02-20",
              "v\(version) care baseline and all fields survive reload")
        check(try saveObject(url)["schemaVersion"] as? Int == 4, "first durable update writes v4")
    }
    let oldElsewhere = folder.appendingPathComponent("months-old.json")
    let legacy: [String: Any] = ["adoption": "adopted", "intimacy": 102, "highestUnlockedLevel": 3,
        "actualStage": "youth", "appearanceMode": "automatic", "appearanceRevision": -1,
        "headPatDay": "2025-01-01", "headPatCount": 1]
    try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "state": legacy]).write(to: oldElsewhere)
    let existing = try PetLifecycleStore(url: oldElsewhere)
    try existing.transaction { _ = $0.settleCare(at: firstDay, calendar: shanghai) }
    check(existing.state.intimacy == 102 && existing.state.todayCounts.petHead == 0,
          "upgrading an old inactive pet does not retroactively charge pre-T16 days")
    try existing.transaction { _ = $0.settleCare(at: day(1), calendar: shanghai) }
    check(existing.state.intimacy == 100 && existing.state.actualStage == .youth, "decay after migration stops at the earned youth floor")

    var malformed = try saveObject(oldElsewhere)
    var state = malformed["state"] as! [String: Any]
    state.removeValue(forKey: "todayCounts")
    malformed["state"] = state
    let damaged = try JSONSerialization.data(withJSONObject: malformed)
    try damaged.write(to: oldElsewhere)
    do {
        _ = try PetLifecycleStore(url: oldElsewhere)
        check(false, "current-version save without daily counters is rejected")
    } catch {
        check(try Data(contentsOf: oldElsewhere) == damaged, "corrupt current save is preserved verbatim")
    }
}

testDailyCare()
testLevelFloors()
try testRewards()
try testMigration()

func testExtendedCare() throws {
    // Old saves only retain the highest level, not the highest score ever reached.
    // A Lv.6 save back at 401 proves milestones through 600 but none beyond it.
    let oldURL = folder.appendingPathComponent("legacy-adult.json")
    let old: [String: Any] = ["adoption": "adopted", "intimacy": 401, "highestUnlockedLevel": 6,
        "actualStage": "adult", "appearanceMode": "kitten", "appearanceRevision": 18,
        "headPatDay": "2027-02-20", "headPatCount": 3]
    try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "state": old]).write(to: oldURL)
    let legacy = try PetLifecycleStore(url: oldURL)
    try legacy.transaction { _ = $0.settleCare(at: firstDay, calendar: shanghai) }
    check(legacy.state.intimacy == 600 && legacy.state.drawQuota.remaining == 13 &&
          Set(legacy.state.drawQuota.awardedThresholds) == Set(stride(from: 400, through: 600, by: 20)),
          "legacy adult migration credits all provable grants and no hypothetical thresholds")
    let migrated = try PetLifecycleStore(url: oldURL)
    try migrated.transaction { $0.updateIntimacy(600) }
    check(migrated.state.drawQuota.remaining == 13 && migrated.state.displayedStage == .kitten,
          "reloaded migrated ledger deduplicates historical rewards even under an override")
}

func testLegacyScoreBelowEarnedLevel() throws {
    let url = folder.appendingPathComponent("old-level-floor.json")
    let store = try PetLifecycleStore(url: url)
    try store.transaction {
        $0 = createPlayer(425)
        $0.eventDeviceID = UUID().uuidString
        $0.applySynchronizedAppearance(.kitten, revision: 4)
    }
    var file = try saveObject(url)
    var fields = file["state"] as! [String: Any]
    fields["drawQuota"] = ["awardedThresholds": [400, 420], "remaining": 1]
    fields["intimacy"] = 42
    file["state"] = fields
    let original = try JSONSerialization.data(withJSONObject: file)
    try original.write(to: url)

    let old = try PetLifecycleStore(url: url)
    check(old.state.intimacy == 400 && old.state.currentLevel == 5 && old.state.displayedStage == .kitten,
          "a valid v4 score below the historical tier immediately presents the earned level floor")
    check(try Data(contentsOf: url) == original, "read-only inspection leaves the prior save intact")
    try old.migrateIfNeeded()
    fields["intimacy"] = 400
    file["state"] = fields
    check(NSDictionary(dictionary: try saveObject(url)).isEqual(to: file),
          "repair changes only the score, preserving spent draws, dated events, daily quotas, device and appearance")
    let loaded = try PetLifecycleStore(url: url)
    check(loaded.state == old.state, "restarting after floor repair reproduces the same state")
    let stored = try Data(contentsOf: url)
    try loaded.migrateIfNeeded()
    check(try Data(contentsOf: url) == stored, "repeated migration leaves repaired bytes intact")
}

func testPreviouslyExhaustedSave() throws {
    let directory = folder.appendingPathComponent("v3-startup")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("schema-3.json")
    let device = UUID().uuidString
    let eventId = UUID()
    let queued: [[String: Any]] = [["eventId": eventId.uuidString, "eventType": "feed", "deltaScore": 2,
                                    "detail": [:], "clientTimestamp": "2027-02-20T04:00:00.000Z"]]
    let legacy: [String: Any] = [
        "adoption": "adopted", "intimacy": 421, "highestUnlockedLevel": 5, "actualStage": "adult",
        "appearanceMode": "kitten", "appearanceRevision": 7, "headPatDay": "2027-02-20", "headPatCount": 1,
        "todayCounts": ["petHead": 1, "feed": 1, "water": 0, "play": 0],
        "lastSettledDay": "2027-02-20", "lastCareAt": firstDay.timeIntervalSinceReferenceDate,
        "stats": ["satiety": 61, "water": 54, "mood": 72, "energy": 0], "needsEnergyRest": true,
        "drawQuota": ["awardedThresholds": [400, 420], "remaining": 4],
        "eventDeviceID": device, "pendingEvents": queued
    ]
    let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 3, "state": legacy])
    try bytes.write(to: url)
    let store = try PetLifecycleStore(url: url)
    let original = store.state
    check(try Data(contentsOf: url) == bytes, "opening a previously exhausted v3 save is non-destructive")
    check(original.intimacy == 421 && original.actualStage == .adult && original.displayedStage == .kitten &&
          original.appearanceRevision == 7 && original.drawQuota.remaining == 4 &&
          original.drawQuota.awardedThresholds == [400, 420], "v3 preserves independent growth, appearance and earned rewards")
    check(original.todayCounts.petHead == 1 && original.todayCounts.feed == 1 && original.lastSettledDay == "2027-02-20" &&
          original.eventDeviceID == device &&
          original.pendingEvents.map(\.eventId) == [eventId], "v3 preserves affinity counters, settlement day, device and undelivered events")
    // Preserve the legacy directory while forcing a deterministic path failure,
    // including on hosts where a read-only mode bit would not prevent a write.
    let backup = folder.appendingPathComponent("v3-backup")
    try files.moveItem(at: directory, to: backup)
    try Data("blocked".utf8).write(to: directory)
    do {
        try store.migrateIfNeeded()
        check(false, "an unwritable startup migration reports failure")
    } catch {
        let preserved = try Data(contentsOf: backup.appendingPathComponent(url.lastPathComponent))
        check(store.state == original && preserved == bytes,
              "failed startup migration preserves the in-memory state and original legacy file")
    }
    try files.removeItem(at: directory)
    try files.moveItem(at: backup, to: directory)
    try store.migrateIfNeeded()
    let saved = try saveObject(url)
    let savedState = saved["state"] as! [String: Any]
    check(saved["schemaVersion"] as? Int == 4 && savedState["needsEnergyRest"] == nil &&
          savedState["stats"] == nil && savedState["lastCareAt"] == nil, "retry upgrades to v4 on startup before any interaction")
    let migrated = try PetLifecycleStore(url: url)
    check(migrated.state == original, "migration alone keeps every remaining field including quota, rewards, device and pending events")
    let sentinel = Date(timeIntervalSince1970: 1234567890)
    try files.setAttributes([.modificationDate: sentinel], ofItemAtPath: url.path)
    let timestamp = try files.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    try store.migrateIfNeeded()
    try migrated.migrateIfNeeded()
    check(timestamp == (try files.attributesOfItem(atPath: url.path)[.modificationDate] as? Date),
          "second startup and repeated migration leave the current file untouched")
    let freshURL = folder.appendingPathComponent("never-adopted.json")
    let fresh = try PetLifecycleStore(url: freshURL)
    try fresh.migrateIfNeeded()
    check(!files.fileExists(atPath: freshURL.path), "first-time startup does not create an empty migration file")
    try store.transaction { state in
        check(record(&state, .playCursor) == 3 && record(&state, .playBall) == 0,
              "previously exhausted cat can play immediately and the shared allowance still applies")
    }
    let reloaded = try PetLifecycleStore(url: url)
    check(reloaded.state == store.state && reloaded.state.intimacy == 424 && reloaded.state.drawQuota.remaining == 4 &&
          reloaded.state.pendingEvents.first?.eventId == eventId, "migrated v4 reloads with the original event and the new play award")
}

try testPreviouslyExhaustedSave()
try testLegacyScoreBelowEarnedLevel()
try testExtendedCare()

// URLSession submits normal requests through a URLProtocol transport. Nothing is sent outside the test process.
final class MockPetAPI: URLProtocol {
    struct Exchange {
        let path: String
        let method: String
        let token: String?
        let body: [String: Any]
    }

    struct Reply {
        let status: Int
        let body: [String: Any]?
        init(_ status: Int, _ body: [String: Any]? = nil) {
            self.status = status
            self.body = body
        }
    }

    private static let lock = NSLock()
    private static var received: [Exchange] = []
    private static var replies: [Reply] = []
    static func prepare(_ script: [Reply]) {
        lock.lock()
        defer { lock.unlock() }
        received = []
        replies = script
    }
    static var requests: [Exchange] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let data: Data
        if let bytes = request.httpBody {
            data = bytes
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var content = Data()
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                content.append(contentsOf: buffer.prefix(count))
            }
            data = content
        } else { data = Data() }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.lock.lock()
        Self.received.append(Exchange(path: request.url!.path, method: request.httpMethod ?? "",
            token: request.value(forHTTPHeaderField: "X-Pet-Token"), body: body))
        let reply = Self.replies.isEmpty ? Reply(500) : Self.replies.removeFirst()
        Self.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let replyBody = reply.body {
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: replyBody))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

func batchIDs(_ request: MockPetAPI.Exchange) -> [UUID] {
    guard let events = request.body["events"] as? [[String: Any]] else { return [] }
    return events.compactMap { ($0["eventId"] as? String).flatMap(UUID.init(uuidString:)) }
}

func push(_ client: PetSyncClient, _ replies: [MockPetAPI.Reply]) -> Bool {
    MockPetAPI.prepare(replies)
    var success: Bool?
    client.synchronize(mode: .desktop) { success = $0 }
    let deadline = Date().addingTimeInterval(8)
    while success == nil && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    check(success != nil, "the transport completes without blocking the main thread")
    return success == true
}

func testOfflineSync() throws {
    let url = folder.appendingPathComponent("sync.json")
    let store = try PetLifecycleStore(url: url)
    try store.transaction {
        $0 = createPlayer(399)
        _ = record(&$0, .feed)
        _ = record(&$0, .water)
    }
    let queued = store.state.pendingEvents
    let originalIDs = queued.map(\.eventId)
    check(originalIDs.count >= 3 && Set(originalIDs).count == originalIDs.count,
          "care mutates a local queue of distinct IDs in the same transaction")
    check(queued.contains { $0.eventType == "feed" && $0.deltaScore == 2 } &&
          queued.contains { $0.eventType == "water" && $0.deltaScore == 2 } &&
          queued.contains { $0.eventType == "stage_evolve" } && queued.contains { $0.eventType == "level_up" },
          "each accepted action and actual growth transition has a distinct event")
    let config = try PetSyncConfiguration(baseURL: URL(string: "https://pet-sync.invalid")!, token: "test-device-token")
    let id = UUID().uuidString
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.protocolClasses = [MockPetAPI.self]
    let session = URLSession(configuration: sessionConfig)
    defer { session.invalidateAndCancel() }
    let api = PetSyncClient(configuration: config, deviceId: id, store: store, session: session)
    api.onAppearance = { mode, revision in try store.transaction { $0.applySynchronizedAppearance(mode, revision: revision) } }
    let heartbeat = MockPetAPI.Reply(200, ["appearanceControl": ["mode": "kitten", "version": 7]])
    check(!push(api, [heartbeat, .init(503)]), "server failure leaves outgoing batch unacknowledged")
    let calls = MockPetAPI.requests
    check(calls.map(\.path) == ["/api/pet/heartbeat", "/api/pet/events"], "correct endpoint order")
    check(calls.allSatisfy { $0.method == "POST" && $0.token == "test-device-token" && $0.body["deviceId"] as? String == id },
          "both authenticated requests target exactly the local device")
    let snapshot = calls[0].body
    let contract: Set<String> = ["deviceId","deviceModel","appVersion","adopted","actualStage","displayStage",
        "appliedAppearanceVersion","level","maxUnlockedLevel","intimacy","todayCounts","mode","drawQuota","currentOutfit","growthSnapshot"]
    check(contract.isSubset(of: Set(snapshot.keys)), "heartbeat contains complete agreed top-level fields")
    check(snapshot["actualStage"] as? String == "adult" && snapshot["intimacy"] as? Int == 403,
          "heartbeat contains the settled score and true stage on this device")
    check(store.state.actualStage == .adult && store.state.displayedStage == .kitten && store.state.drawQuota.remaining == 3,
          "authenticated appearance response changes display only")
    check(batchIDs(calls[1]) == originalIDs, "first upload sends original durable event IDs")
    let event = (calls[1].body["events"] as! [[String: Any]])[0]
    check(Set(["eventId","eventType","deltaScore","detail","clientTimestamp"]).isSubset(of: Set(event.keys)),
          "event upload includes all agreed fields")
    let reopened = try PetLifecycleStore(url: url)
    check(reopened.state.pendingEvents.map(\.eventId) == originalIDs, "failure survives process restart without replacing event IDs")
    let retry = PetSyncClient(configuration: config, deviceId: id, store: reopened, session: session)
    let firstID = originalIDs[0]
    _ = push(retry, [heartbeat, .init(200, ["acceptedEventIds": [firstID.uuidString]])])
    check(batchIDs(MockPetAPI.requests[1]) == originalIDs, "retry resubmits identical IDs after a failed upload")
    let remainder = Array(originalIDs.dropFirst())
    check(reopened.state.pendingEvents.map(\.eventId) == remainder, "only explicitly acknowledged events leave the queue")
    _ = push(retry, [heartbeat, .init(200, ["acceptedEventIds": [UUID().uuidString]])])
    check(reopened.state.pendingEvents.map(\.eventId) == remainder, "an unrelated receipt cannot erase outstanding local events")
    _ = push(retry, [heartbeat, .init(200, ["unexpected": true])])
    check(reopened.state.pendingEvents.map(\.eventId) == remainder, "ambiguous acknowledgement retains the batch")
    check(push(retry, [heartbeat, .init(204)]), "explicit full acknowledgement completes the upload")
    check(batchIDs(MockPetAPI.requests[1]) == remainder, "acked IDs do not reappear on the wire")
    let foreign = PetSyncClient(configuration: config, deviceId: UUID().uuidString, store: reopened, session: session)
    check(!push(foreign, []) && MockPetAPI.requests.isEmpty,
          "a second device refuses to send even a heartbeat for another device's bound save")
    let flushed = try PetLifecycleStore(url: url)
    check(flushed.state.pendingEvents.isEmpty && flushed.state.intimacy == 403 && flushed.state.drawQuota.remaining == 3,
          "ack persists without replaying points or rewards")
}

func testPendingGifts() throws {
    let store = try PetLifecycleStore(url: folder.appendingPathComponent("gift-summary.json"))
    let device = UUID().uuidString
    let options = URLSessionConfiguration.ephemeral
    options.protocolClasses = [MockPetAPI.self]
    let session = URLSession(configuration: options)
    defer { session.invalidateAndCancel() }
    let config = try PetSyncConfiguration(baseURL: URL(string: "https://gifts.invalid")!, token: "test-gifts")
    let api = PetSyncClient(configuration: config, deviceId: device, store: store, session: session)
    var deliveries: [[PetGiftSummary]] = []
    var appearanceApplications = 0
    api.onPendingGifts = { deliveries.append($0) }
    api.onAppearance = { mode, revision in
        appearanceApplications += 1
        try store.transaction { $0.applySynchronizedAppearance(mode, revision: revision) }
    }

    let gifts = [["giftId": "winter", "title": "小雪"], ["giftId": "winter", "title": "重复"],
                 ["giftId": "new-year"]]
    let full = MockPetAPI.Reply(200, ["deviceId": device.lowercased(), "pendingGifts": gifts])
    check(push(api, [full]) && deliveries.count == 1, "addressed heartbeat delivers a real gift summary")
    check(deliveries.last?.map(\.giftId) == ["winter", "new-year"] &&
          deliveries.last?.first?.title == "小雪" && deliveries.last?.last?.title == nil,
          "duplicate IDs keep their first title and independent gifts remain visible")
    check(push(api, [.init(200, [:])]) && deliveries.count == 1,
          "missing pendingGifts preserves the previous list")
    let clear = MockPetAPI.Reply(200, ["pendingGifts": []])
    check(push(api, [clear]) && deliveries.count == 2 && deliveries.last?.isEmpty == true,
          "an explicitly empty gift mailbox clears the old reminder")
    check(push(api, [full]) && deliveries.count == 3, "new reminders can arrive after an empty mailbox")
    let confirmed = deliveries
    for malformed: Any in [NSNull(), ["total": 0], [["title": "缺少 ID"]],
                           [["giftId": "winter"], ["giftId": " "]]] as [Any] {
        // Independent actions still reach the event endpoint even if this
        // optional part of the heartbeat is corrupt.
        try store.transaction { $0.pendingEvents.append(PetSyncEvent("pet_head", at: firstDay)) }
        check(push(api, [.init(200, ["pendingGifts": malformed]), .init(204)]), "invalid gift summary does not block event upload")
        check(deliveries == confirmed && store.state.pendingEvents.isEmpty,
              "invalid gift summaries preserve all confirmed gifts and independent ACKs")
    }
    try store.transaction { $0.pendingEvents.append(PetSyncEvent("feed", at: firstDay)) }
    let queued = store.state.pendingEvents
    let otherDevice = MockPetAPI.Reply(200, ["deviceId": UUID().uuidString, "pendingGifts": [],
                                            "appearanceControl": ["mode": "adult", "version": 55]])
    check(!push(api, [otherDevice]) && MockPetAPI.requests.map(\.path) == ["/api/pet/heartbeat"],
          "a heartbeat addressed to another device is rejected before any event upload")
    check(deliveries == confirmed && appearanceApplications == 0 && store.state.appearanceRevision == -1 &&
          store.state.pendingEvents == queued, "a foreign heartbeat cannot clear gifts, apply appearance, or consume events")
    check(!push(api, [.init(503)]) && deliveries == confirmed,
          "an unavailable server leaves the last confirmed gift list intact")
}

func testOfflineMidnightEvents() {
    let losAngeles = calendar("America/Los_Angeles")
    let start = iso.date(from: "2027-03-13T20:15:00Z")!
    let returnDate = iso.date(from: "2027-03-20T21:00:00Z")!
    var player = adopt()
    _ = player.recordInteraction(.petHead, at: start, calendar: losAngeles)
    player.updateIntimacy(5)
    _ = player.settleCare(at: returnDate, calendar: losAngeles)
    let decays = player.pendingEvents.filter { $0.eventType == "daily_decay" }
    check(decays.map(\.deltaScore) == [-3, -1] && player.intimacy == 1,
          "only actually deducted midnights are reported and the floor is respected")
    let timestamps = ISO8601DateFormatter()
    timestamps.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    check(decays.compactMap { timestamps.date(from: $0.clientTimestamp) } ==
        [iso.date(from: "2027-03-14T08:00:00Z")!, iso.date(from: "2027-03-15T07:00:00Z")!],
          "offline reports reconstruct each local midnight on both sides of DST")
    let ids = decays.map(\.eventId)
    _ = player.settleCare(at: start, calendar: losAngeles)
    _ = player.settleCare(at: returnDate, calendar: losAngeles)
    check(player.pendingEvents.filter { $0.eventType == "daily_decay" }.map(\.eventId) == ids,
          "clock rollback and replay cannot duplicate a prior deduction event")
}

func testGiftClaimValidation() throws {
    let device = UUID().uuidString
    let other = UUID().uuidString
    let store = try PetLifecycleStore(url: folder.appendingPathComponent("gift-claims.json"))
    let options = URLSessionConfiguration.ephemeral
    options.protocolClasses = [MockPetAPI.self]
    let session = URLSession(configuration: options)
    defer { session.invalidateAndCancel() }
    let configuration = try PetSyncConfiguration(baseURL: URL(string: "https://gifts.invalid")!, token: "test-gifts")
    let api = PetSyncClient(configuration: configuration, deviceId: device, store: store, session: session)
    let gift = PetGift(giftId: "préview", title: "冬日来信", message: "咪收到啦！",
                       rewards: [PetGiftReward(itemId: "雪花", quantity: 2)])
    let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(gift))

    func wait<Value>(_ action: (@escaping (Result<Value, Error>) -> Void) -> Void) -> Value? {
        var result: Result<Value, Error>?
        action { result = $0 }
        let deadline = Date().addingTimeInterval(6)
        while result == nil && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        check(result != nil, "gift request completes")
        return try? result?.get()
    }
    func mailbox(_ owner: String) -> [PetGift]? {
        MockPetAPI.prepare([.init(200, ["deviceId": owner, "pendingGifts": [payload]])])
        return wait(api.fetchPendingGifts)
    }
    func claimed(_ receipt: [String: Any]) -> Bool {
        MockPetAPI.prepare([.init(200, receipt)])
        return wait { api.claimGift(gift, completion: $0) } != nil
    }

    check(mailbox(other) == nil, "another device's detailed mailbox is rejected")
    check(!claimed([:]) && MockPetAPI.requests.isEmpty && store.state.giftReceipts.isEmpty,
          "a foreign or fabricated gift never credits a reward or reaches the claim endpoint")
    check(mailbox(device) == [gift] && MockPetAPI.requests.first?.method == "GET",
          "only this device's validated detailed mailbox can open a gift")
    check(!claimed(["deviceId": other, "giftId": gift.giftId, "claimed": true]) &&
          store.state.pendingGiftClaimIDs == [gift.giftId], "a foreign ACK leaves the local credit pending")
    check(mailbox(device) == [], "a stale server list cannot restore an already credited gift to the menu")
    check(!claimed(["deviceId": device, "giftId": gift.giftId.decomposedStringWithCanonicalMapping, "claimed": true]) &&
          !claimed(["deviceId": device, "giftId": "different", "claimed": true]) &&
          !claimed(["deviceId": device, "giftId": gift.giftId, "claimed": false]),
          "claim response must affirm the same gift ID")
    check(claimed(["deviceId": device, "giftId": gift.giftId, "claimed": true]) &&
          store.state.pendingGiftClaimIDs.isEmpty && store.state.giftReceipts.count == 1,
          "retry accepts the addressed receipt exactly once")
}

func testBatchesAndConcurrency() throws {
    let url = folder.appendingPathComponent("batched-events.json")
    let store = try PetLifecycleStore(url: url)
    try store.transaction {
        $0 = createPlayer(20)
        for _ in 0..<105 { _ = record(&$0, .petHead) }
    }
    let original = store.state.pendingEvents.map(\.eventId)
    check(original.count > 100, "offline active player can accumulate multiple upload batches")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockPetAPI.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let api = PetSyncClient(configuration: try PetSyncConfiguration(baseURL: URL(string: "https://batch.invalid")!, token: "unit"),
                            deviceId: UUID().uuidString, store: store, session: session)
    let heartbeat = MockPetAPI.Reply(200, [:])
    MockPetAPI.prepare([heartbeat, .init(204)])
    var firstResult: Bool?
    var overlappingResult: Bool?
    api.synchronize(mode: .pinned) { firstResult = $0 }
    api.synchronize(mode: .pinned) { overlappingResult = $0 }
    check(overlappingResult == false, "overlapping sync waits for the active upload to finish")
    let deadline = Date().addingTimeInterval(8)
    while firstResult == nil && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    check(firstResult == true && MockPetAPI.requests.count == 2, "overlapping call does not duplicate network requests")
    let first = batchIDs(MockPetAPI.requests[1])
    check(first.count == 100 && first == Array(original.prefix(100)), "each request stays within a hundred ordered event IDs")
    check(store.state.pendingEvents.map(\.eventId) == Array(original.dropFirst(100)),
          "a full acknowledgement removes only the events sent in this batch")
    check(push(api, [heartbeat, .init(204)]) && store.state.pendingEvents.isEmpty,
          "a subsequent sync drains the remainder")

    // Simulate a newer local save while a heartbeat is in flight. Receipt handling
    // must start from current store state so unrelated fields cannot roll back.
    try store.transaction { _ = record(&$0, .feed) }
    MockPetAPI.prepare([heartbeat, .init(204)])
    var result: Bool?
    api.synchronize(mode: .pinned) { result = $0 }
    try store.transaction { $0.applySynchronizedAppearance(.youth, revision: 4) }
    let timeLimit = Date().addingTimeInterval(8)
    while result == nil && Date() < timeLimit {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    check(result == true && store.state.appearanceRevision == 4 && store.state.displayedStage == .youth,
          "a receipt cannot overwrite a newer local transaction")
}

func testHeartbeatSnapshot() throws {
    let device = UUID().uuidString
    let initial = PetHeartbeat(deviceId: device, state: PetLifecycleState(), mode: .pinned, at: firstDay, calendar: shanghai)
    check(!initial.adopted && initial.actualStage == "carrier" && initial.displayStage == "carrier",
          "the unopened carrier is serialized independently of kitten growth defaults")
    var state = createPlayer(399)
    state.applySynchronizedAppearance(.kitten, revision: 12)
    _ = record(&state, .water)
    _ = record(&state, .feed)
    _ = record(&state, .playCursor)
    let payload = PetHeartbeat(deviceId: device, state: state, mode: .sleeping, at: firstDay, calendar: shanghai)
    check(payload.actualStage == "adult" && payload.displayStage == "kitten" && payload.appliedAppearanceVersion == 12,
          "heartbeat snapshots growth, rendered appearance, and applied version independently")
    check(payload.todayCounts == ["petHead": 1, "water": 1, "feed": 1, "play": 1] &&
          payload.drawQuota.awardedThresholds == [400] && payload.drawQuota.remaining == 3,
          "nested heartbeat counters and draw ledger match real local care")
    let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as! [String: Any]
    check(body["stats"] == nil && body["intimacy"] as? Int == state.intimacy && body["todayCounts"] != nil,
          "heartbeat completely omits legacy stats and retains real affinity and quotas")
    check(body["mode"] as? String == "sleeping" && body["currentOutfit"] is NSNull,
          "sleep mode and empty v1.0 outfit have explicit wire representations")
    let future = PetHeartbeat(deviceId: device, state: state, mode: .desktop, at: day(1), calendar: shanghai)
    check(future.todayCounts.values.allSatisfy { $0 == 0 }, "tomorrow's heartbeat does not include yesterday's counts")
}

func testFullProgression() {
    var state = adopt()
    var firstAdultDay: Int?
    var firstFullDay: Int?
    var rewardsWhenAdult: Int?
    var firstDaysByLevel = [Int: Int]()
    for dayNumber in 1...100 {
        let today = day(dayNumber - 1)
        _ = state.settleCare(at: today, calendar: shanghai)
        for action in [PetCareInteraction.petHead, .petHead, .petHead, .feed, .feed, .water] {
            _ = record(&state, action, today)
        }
        if state.highestUnlockedLevel >= 2 { _ = record(&state, .playBall, today) }
        if firstDaysByLevel[state.highestUnlockedLevel] == nil { firstDaysByLevel[state.highestUnlockedLevel] = dayNumber }
        if firstAdultDay == nil && state.actualStage == .adult {
            firstAdultDay = dayNumber
            rewardsWhenAdult = state.drawQuota.remaining
        }
        if firstFullDay == nil && state.intimacy == 816 { firstFullDay = dayNumber }
    }
    check((43...48).contains(firstAdultDay ?? 0) && rewardsWhenAdult == 3, "full attendance reaches adult near week seven with three draws")
    check((89...94).contains(firstFullDay ?? 0) && state.drawQuota.remaining == 23,
          "full attendance reaches 816 in about three months, with all twenty-three draws")
    check(state.intimacy == 816 && state.highestUnlockedLevel == 7, "days after full attendance retain maximum level")
    let history = firstDaysByLevel.keys.sorted().map { "Lv.\($0) day \(firstDaysByLevel[$0]!)" }
    print("Full attendance milestones: " + history.joined(separator: ", "))
    print("Full attendance first reached 400 on day \(firstAdultDay!), and 816 on day \(firstFullDay!).")
}

func testIdentityResolution() throws {
    var saved: String?
    var writes = 0
    let first = try PetDeviceIdentity.resolve(read: { saved }, insert: { candidate in
        writes += 1
        saved = candidate
        return true
    })
    let second = try PetDeviceIdentity.resolve(read: { saved }, insert: { _ in writes += 1; return true })
    check(UUID(uuidString: first) != nil && first == second && writes == 1,
          "relaunch loads a single persistent device UUID")
    var insertAttempted = false
    do {
        _ = try PetDeviceIdentity.resolve(read: { "malformed-keychain-item" }, insert: { _ in insertAttempted = true; return true })
        check(false, "malformed persisted identity cannot be replaced")
    } catch { check(!insertAttempted, "invalid identity propagates while preserving the existing item") }
    let winningID = UUID().uuidString
    var raceReads = 0
    let winner = try PetDeviceIdentity.resolve(read: {
        raceReads += 1
        return raceReads == 1 ? nil : winningID
    }, insert: { _ in false })
    check(winner == winningID && raceReads == 2, "a concurrent create picks the UUID actually saved by the winner")
    do {
        _ = try PetDeviceIdentity.resolve(read: { nil }, insert: { _ in false })
        check(false, "unreadable winner cannot fall back to a new identity")
    } catch { check(true, "race with unreadable winner returns an error") }
}

func testAtomicFailure() throws {
    let parent = folder.appendingPathComponent("blocked-write")
    let url = parent.appendingPathComponent("lifecycle.json")
    let store = try PetLifecycleStore(url: url)
    try store.transaction { $0 = createPlayer(399) }
    let oldState = store.state
    let backup = folder.appendingPathComponent("backup.json")
    try files.moveItem(at: url, to: backup)
    try files.removeItem(at: parent)
    try Data([1]).write(to: parent)
    do {
        try store.transaction { _ = record(&$0, .feed) }
        check(false, "unwritable transaction cannot commit")
    } catch {
        check(store.state == oldState, "failed write rolls back score, grants, counters, and events together")
    }
    try files.removeItem(at: parent)
    try files.createDirectory(at: parent, withIntermediateDirectories: false)
    try files.moveItem(at: backup, to: url)
    try store.transaction { _ = record(&$0, .feed) }
    let reloaded = try PetLifecycleStore(url: url)
    check(reloaded.state.intimacy == 401 && reloaded.state.drawQuota.remaining == 3 && reloaded.state.todayCounts.feed == 1,
          "retry after disk error earns exactly one reward and spends one quota")
}

try testOfflineSync()
try testPendingGifts()
try testGiftClaimValidation()
try testIdentityResolution()
try testAtomicFailure()
try testHeartbeatSnapshot()
testOfflineMidnightEvents()
try testBatchesAndConcurrency()
testFullProgression()
print("\(passed) care, migration and synchronization checks passed.")
