import Foundation

enum GrowthStage: String, Codable, CaseIterable {
    case kitten, youth, adult

    var title: String {
        switch self {
        case .kitten: return "幼年期"
        case .youth: return "青年期"
        case .adult: return "成年期"
        }
    }

    var idleShotID: String {
        switch self {
        case .kitten: return "S03"
        case .youth: return "S11"
        case .adult: return "S20"
        }
    }

    fileprivate static func forUnlockedLevel(_ level: Int) -> GrowthStage {
        if level >= 5 { return .adult }
        if level >= 3 { return .youth }
        return .kitten
    }
}

enum AdoptionPhase: String, Codable { case waiting, opening, adopted }

enum AppearanceMode: String, Codable, CaseIterable {
    case automatic, kitten, youth, adult

    var fixedStage: GrowthStage? {
        switch self {
        case .automatic: return nil
        case .kitten: return .kitten
        case .youth: return .youth
        case .adult: return .adult
        }
    }
}

struct PetDailyCounts: Codable, Equatable {
    var petHead = 0
    var feed = 0
    var water = 0
    var play = 0
    static let limits = PetDailyCounts(petHead: 3, feed: 2, water: 1, play: 1)

    fileprivate var isValid: Bool {
        (0...Self.limits.petHead).contains(petHead) && (0...Self.limits.feed).contains(feed) &&
            (0...Self.limits.water).contains(water) && (0...Self.limits.play).contains(play)
    }
}

struct PetDrawQuota: Codable, Equatable {
    private(set) var awardedThresholds: [Int] = []
    private(set) var remaining = 0

    private static let thresholds = Array(stride(from: 400, through: 800, by: 20))
    fileprivate mutating func grant(through points: Int) {
        for threshold in Self.thresholds.dropFirst(awardedThresholds.count) {
            guard points >= threshold else { break }
            awardedThresholds.append(threshold)
            remaining += threshold == 400 ? 3 : 1
        }
    }

    fileprivate func isValid(provenScore: Int, unlockedLevel: Int) -> Bool {
        let expected = Self.thresholds.prefix { $0 <= provenScore }
        let earned = awardedThresholds.isEmpty ? 0 : awardedThresholds.count + 2
        return awardedThresholds == Array(Self.thresholds.prefix(awardedThresholds.count))
            && awardedThresholds.starts(with: expected)
            && (awardedThresholds.last ?? 0) < (unlockedLevel < 5 ? 400 : unlockedLevel < 6 ? 600 : 816)
            && (0...earned).contains(remaining)
    }
}

/// Transfer only growth and its raw accounting dates. Device identity, appearance
/// commands and the destination's outgoing events belong to that Mac.
struct PetGrowthSnapshot: Codable, Equatable {
    let version: Int
    var asOfDay: String
    let adoption: AdoptionPhase
    let intimacy: Int
    let highestUnlockedLevel: Int
    let actualStage: GrowthStage
    let todayCounts: PetDailyCounts
    let headPatDay: String?
    let headPatCount: Int
    let lastSettledDay: String?
    let drawQuota: PetDrawQuota

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, asOfDay, adoption, intimacy, highestUnlockedLevel, actualStage
        case todayCounts, headPatDay, headPatCount, lastSettledDay, drawQuota
    }

    var projectedCounts: PetDailyCounts {
        if let anchor = lastSettledDay ?? headPatDay, asOfDay > anchor { return PetDailyCounts() }
        return todayCounts
    }

    var isValid: Bool {
        guard version == 1, PetLifecycleState.civilDate(asOfDay) != nil,
              headPatCount == todayCounts.petHead else { return false }
        var state = PetLifecycleState()
        state.restoreGrowth(self)
        return state.hasValidGrowth
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(asOfDay, forKey: .asOfDay)
        try c.encode(adoption, forKey: .adoption)
        try c.encode(intimacy, forKey: .intimacy)
        try c.encode(highestUnlockedLevel, forKey: .highestUnlockedLevel)
        try c.encode(actualStage, forKey: .actualStage)
        try c.encode(todayCounts, forKey: .todayCounts)
        // The server requires both keys even before the first interaction.
        try c.encode(headPatDay, forKey: .headPatDay)
        try c.encode(headPatCount, forKey: .headPatCount)
        try c.encode(lastSettledDay, forKey: .lastSettledDay)
        try c.encode(drawQuota, forKey: .drawQuota)
    }
}

extension PetGrowthSnapshot {
    init(from decoder: Decoder) throws {
        // Inspect every key, including unknown ones, before replacing local
        // progress. A truncated or extended payload cannot be acknowledged as v1.
        struct Field: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(intValue: Int) { return nil }
            init(stringValue: String) { self.stringValue = stringValue }
        }
        let keys = try decoder.container(keyedBy: Field.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawCounts = try c.nestedContainer(keyedBy: Field.self, forKey: .todayCounts)
        let rawQuota = try c.nestedContainer(keyedBy: Field.self, forKey: .drawQuota)
        guard keys.allKeys.count == CodingKeys.allCases.count,
              rawCounts.allKeys.count == 4, rawQuota.allKeys.count == 2 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "成长快照字段与版本不符。"))
        }
        version = try c.decode(Int.self, forKey: .version)
        asOfDay = try c.decode(String.self, forKey: .asOfDay)
        adoption = try c.decode(AdoptionPhase.self, forKey: .adoption)
        intimacy = try c.decode(Int.self, forKey: .intimacy)
        highestUnlockedLevel = try c.decode(Int.self, forKey: .highestUnlockedLevel)
        actualStage = try c.decode(GrowthStage.self, forKey: .actualStage)
        todayCounts = try c.decode(PetDailyCounts.self, forKey: .todayCounts)
        headPatDay = try c.decode(String?.self, forKey: .headPatDay)
        headPatCount = try c.decode(Int.self, forKey: .headPatCount)
        lastSettledDay = try c.decode(String?.self, forKey: .lastSettledDay)
        drawQuota = try c.decode(PetDrawQuota.self, forKey: .drawQuota)
    }
}

/// An immutable receipt payload survives a lost response, a relaunch, and
/// subsequent care on the restored pet. It is committed alongside the restore.
struct PetPendingInheritance: Codable, Equatable {
    let id: UUID
    let version: Int
    let growth: PetGrowthSnapshot
}

struct PetGiftReward: Codable, Equatable {
    let itemId: String
    let quantity: Int
}

struct PetGift: Codable, Equatable {
    let giftId: String
    let title: String
    let message: String
    let rewards: [PetGiftReward]

    var isValid: Bool {
        func validText(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.unicodeScalars.count <= limit
        }
        return validText(giftId, limit: 128) && validText(title, limit: 128)
            && (message.isEmpty || validText(message, limit: 4000))
            && rewards.count <= 32 && rewards.allSatisfy {
                validText($0.itemId, limit: 128) && (1...9999).contains($0.quantity)
            }
    }
}

struct PetGiftReceipt: Codable, Equatable {
    let gift: PetGift
    var acknowledged: Bool
}

extension Array where Element == PetGiftReceipt {
    // The service identifies gifts by exact UTF-8 bytes. Swift String keys
    // would merge two distinct IDs that have canonically equivalent spelling.
    subscript(giftId: String) -> PetGiftReceipt? {
        first { $0.gift.giftId.utf8.elementsEqual(giftId.utf8) }
    }
}

enum PetCareInteraction: String {
    case petHead = "pet_head", feed, water, playBall = "play_ball", playCursor = "play_cursor", rollCute = "roll_cute"

    fileprivate var requiredLevel: Int {
        switch self {
        case .petHead: return 0
        case .feed, .water: return 1
        case .playBall, .playCursor: return 2
        case .rollCute: return 4
        }
    }
}

struct PetLifecycleState: Codable, Equatable {
    static let levelThresholds = [0, 1, 20, 100, 220, 400, 600, 816]
    static let levelTitles = ["初次见面", "初次相识", "暗中观察", "熟悉彼此", "黏人小猫", "朝夕相伴", "形影不离", "专属偏爱"]

    private(set) var adoption: AdoptionPhase = .waiting
    private(set) var intimacy = 0
    private(set) var highestUnlockedLevel = 0
    private(set) var actualStage: GrowthStage = .kitten
    private(set) var appearanceMode: AppearanceMode = .automatic
    private(set) var appearanceRevision = -1
    private(set) var headPatDay: String?
    var headPatCount: Int { todayCounts.petHead }
    private(set) var todayCounts = PetDailyCounts()
    private(set) var lastSettledDay: String?
    private(set) var drawQuota = PetDrawQuota()
    var eventDeviceID: String?
    var pendingEvents: [PetSyncEvent] = []
    var pendingInheritance: PetPendingInheritance?
    // A receipt owns the credited items even if the server acknowledgement was lost.
    var giftReceipts: [PetGiftReceipt] = []

    var pendingGiftClaimIDs: [String] {
        giftReceipts.compactMap { $0.acknowledged ? nil : $0.gift.giftId }
    }

    var giftRewardBalances: [String: Int] {
        var balances: [String: Int] = [:]
        for receipt in giftReceipts {
            for reward in receipt.gift.rewards {
                balances[reward.itemId, default: 0] += reward.quantity
            }
        }
        return balances
    }

    init() {}

    var currentLevel: Int { Self.level(for: intimacy) }
    private var levelFloor: Int { Self.levelThresholds[highestUnlockedLevel] }

    /// Older clients could decay below an earned level. Restore only its floor;
    /// the validated reward ledger and queued synchronization events stay intact.
    mutating func restoreEarnedLevelFloor() -> Bool {
        guard intimacy < levelFloor else { return false }
        intimacy = levelFloor
        return true
    }
    var displayedStage: GrowthStage {
        guard adoption == .adopted else { return .kitten }
        return appearanceMode.fixedStage ?? actualStage
    }
    var needsFrozenCare: Bool { adoption != .adopted || intimacy == 0 }
    var clothingEligible: Bool { highestUnlockedLevel >= 5 }
    var canDisplayClothing: Bool { clothingEligible && displayedStage == .adult }

    mutating func beginAdoption() {
        guard adoption == .waiting else { return }
        adoption = .opening
    }

    mutating func completeAdoption() {
        guard adoption == .opening else { return }
        adoption = .adopted
        pendingEvents.append(PetSyncEvent("open_carrier"))
    }

    mutating func breakIce() {
        guard adoption == .adopted, intimacy == 0 else { return }
        intimacy = 1
        highestUnlockedLevel = 1
    }

    func dailyCounts(at date: Date = Date(), calendar: Calendar = .current) -> PetDailyCounts {
        guard let anchor = lastSettledDay ?? headPatDay,
              let day = Self.localDayKey(for: date, calendar: calendar), day > anchor else { return todayCounts }
        return PetDailyCounts()
    }

    func dailyHeadPatCount(at date: Date = Date(), calendar: Calendar = .current) -> Int {
        dailyCounts(at: date, calendar: calendar).petHead
    }

    /// Count Gregorian calendar midnights, not 24-hour intervals. Old saves have
    /// no daily-decay clock, so their first settlement starts a fresh baseline.
    @discardableResult
    mutating func settleCare(at date: Date = Date(), calendar: Calendar = .current) -> Int {
        guard !needsFrozenCare, let day = Self.localDayKey(for: date, calendar: calendar),
              (lastSettledDay ?? headPatDay).map({ day >= $0 }) ?? true else { return 0 }
        let previous = intimacy
        if let anchor = lastSettledDay, day > anchor {
            applyMidnightDecay(after: anchor, through: day, timeZone: calendar.timeZone)
            todayCounts = PetDailyCounts()
            headPatDay = nil
        } else if lastSettledDay == nil, let headPatDay, headPatDay < day {
            // The v2 allowance was earned before the upgrade day.
            todayCounts = PetDailyCounts()
            self.headPatDay = nil
        }
        lastSettledDay = day
        return intimacy - previous
    }

    private mutating func applyMidnightDecay(after first: String, through last: String, timeZone: TimeZone) {
        let floor = levelFloor
        guard intimacy > floor, var day = Self.civilDate(first),
              let end = Self.civilDate(last) else { return }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // Only midnights that actually deduct progress produce ledger entries.
        while day < end && intimacy > floor {
            day = day.addingTimeInterval(86_400)
            let components = utc.dateComponents([.year, .month, .day], from: day)
            guard let localDate = local.date(from: components),
                  let dayKey = Self.localDayKey(for: day, calendar: utc),
                  Self.localDayKey(for: localDate, calendar: local) == dayKey else { continue }
            let charge = min(3, intimacy - floor)
            intimacy -= charge
            pendingEvents.append(PetSyncEvent("daily_decay", deltaScore: -charge,
                detail: ["day": dayKey], at: local.startOfDay(for: localDate)))
        }
    }

    /// Only accepted actions enter this method. The action delta excludes any
    /// prior midnight settlement, so the overlay and the events agree.
    @discardableResult
    mutating func recordInteraction(_ interaction: PetCareInteraction, at date: Date = Date(),
                                    calendar: Calendar = .current) -> Int {
        guard adoption == .adopted, highestUnlockedLevel >= interaction.requiredLevel,
              let day = Self.localDayKey(for: date, calendar: calendar),
              (lastSettledDay ?? headPatDay).map({ day >= $0 }) ?? true else { return 0 }
        settleCare(at: date, calendar: calendar)
        let previousScore = intimacy
        let previousUnlock = highestUnlockedLevel
        let previousStage = actualStage
        let canScore = intimacy < 816
        var points = 0
        switch interaction {
        case .petHead:
            if canScore && todayCounts.petHead < PetDailyCounts.limits.petHead {
                todayCounts.petHead += 1
                headPatDay = day
                points = 1
            }
        case .feed:
            if canScore && todayCounts.feed < PetDailyCounts.limits.feed {
                todayCounts.feed += 1
                points = 2
            }
        case .water:
            if canScore && todayCounts.water < PetDailyCounts.limits.water {
                todayCounts.water += 1
                points = 2
            }
        case .playBall, .playCursor:
            if canScore && todayCounts.play < PetDailyCounts.limits.play {
                todayCounts.play += 1
                points = 3
            }
        case .rollCute:
            break
        }
        if points > 0 {
            applyScore(previousScore + points)
            if previousScore == 0 { settleCare(at: date, calendar: calendar) }
        }
        let delta = intimacy - previousScore
        pendingEvents.append(PetSyncEvent(interaction.rawValue, deltaScore: delta, at: date))
        recordUnlocks(previousLevel: previousUnlock, previousStage: previousStage, at: date)
        return delta
    }

    @discardableResult
    mutating func awardHeadPat(at date: Date = Date(), calendar: Calendar = .current) -> Int {
        recordInteraction(.petHead, at: date, calendar: calendar)
    }

    private mutating func applyScore(_ value: Int) {
        intimacy = min(816, max(levelFloor, value))
        highestUnlockedLevel = max(highestUnlockedLevel, currentLevel)
        actualStage = .forUnlockedLevel(highestUnlockedLevel)
        drawQuota.grant(through: intimacy)
    }

    private mutating func recordUnlocks(previousLevel: Int, previousStage: GrowthStage, at date: Date) {
        if highestUnlockedLevel > previousLevel {
            pendingEvents.append(PetSyncEvent("level_up", detail: ["from": String(previousLevel),
                "to": String(highestUnlockedLevel)], at: date))
        }
        if actualStage != previousStage {
            pendingEvents.append(PetSyncEvent("stage_evolve", detail: ["from": previousStage.rawValue,
                "to": actualStage.rawValue], at: date))
        }
    }

    /// Administrative recovery and lifecycle callers use the same historical
    /// unlock/reward path. Only an accepted first head tap can leave Lv.0.
    mutating func updateIntimacy(_ value: Int) {
        guard adoption == .adopted, intimacy > 0, highestUnlockedLevel < 7 else { return }
        let previousLevel = highestUnlockedLevel
        let previousStage = actualStage
        applyScore(value)
        recordUnlocks(previousLevel: previousLevel, previousStage: previousStage, at: Date())
    }

    mutating func applySynchronizedAppearance(_ mode: AppearanceMode, revision: Int) {
        guard revision >= 0, revision > appearanceRevision else { return }
        appearanceMode = mode
        appearanceRevision = revision
    }

    static func level(for points: Int) -> Int {
        levelThresholds.lastIndex { points >= $0 } ?? 0
    }

    private var provenPeak: Int {
        // Pre-v3 recorded the highest level, not the exact historical peak.
        switch highestUnlockedLevel {
        case 7: return 816
        case 6: return max(600, intimacy)
        case 5: return max(400, intimacy)
        default: return intimacy
        }
    }

    static func localDayKey(for date: Date, calendar: Calendar) -> String? {
        guard date.timeIntervalSince1970.isFinite else { return nil }
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        let parts = civil.dateComponents([.era, .year, .month, .day], from: date)
        guard parts.era == 1, let year = parts.year, (1...9999).contains(year),
              let month = parts.month, let day = parts.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    fileprivate static func civilDate(_ key: String) -> Date? {
        guard key.utf8.count == 10 else { return nil }
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              localDayKey(for: date, calendar: calendar) == key else { return nil }
        return date
    }

    func growthSnapshot(asOfDay: String) -> PetGrowthSnapshot {
        PetGrowthSnapshot(version: 1, asOfDay: asOfDay, adoption: adoption, intimacy: intimacy,
            highestUnlockedLevel: highestUnlockedLevel, actualStage: actualStage, todayCounts: todayCounts,
            headPatDay: headPatDay, headPatCount: headPatCount, lastSettledDay: lastSettledDay, drawQuota: drawQuota)
    }

    mutating func restoreGrowth(_ growth: PetGrowthSnapshot) {
        adoption = growth.adoption
        intimacy = growth.intimacy
        highestUnlockedLevel = growth.highestUnlockedLevel
        actualStage = growth.actualStage
        todayCounts = growth.todayCounts
        headPatDay = growth.headPatDay
        lastSettledDay = growth.lastSettledDay
        drawQuota = growth.drawQuota
    }

    fileprivate var hasValidGrowth: Bool {
        guard (0...816).contains(intimacy), (0...7).contains(highestUnlockedLevel),
              highestUnlockedLevel >= currentLevel,
              actualStage == .forUnlockedLevel(highestUnlockedLevel),
              (intimacy == 0) == (highestUnlockedLevel == 0),
              highestUnlockedLevel != 7 || intimacy == 816,
              adoption == .adopted || (intimacy == 0 && highestUnlockedLevel == 0),
              (headPatDay == nil) == (headPatCount == 0),
              headPatDay.map({ Self.civilDate($0) != nil }) ?? true,
              todayCounts.isValid, !needsFrozenCare || todayCounts == PetDailyCounts(),
              todayCounts.play == 0 || highestUnlockedLevel >= 2,
              lastSettledDay.map({ Self.civilDate($0) != nil && (headPatDay == nil || headPatDay == $0) }) ?? true,
              !needsFrozenCare || lastSettledDay == nil,
              drawQuota.isValid(provenScore: provenPeak, unlockedLevel: highestUnlockedLevel) else { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case adoption, intimacy, highestUnlockedLevel, actualStage, appearanceMode, appearanceRevision
        case headPatDay, headPatCount, todayCounts, lastSettledDay
        case drawQuota, eventDeviceID, pendingEvents, pendingInheritance, giftReceipts
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(adoption, forKey: .adoption)
        try container.encode(intimacy, forKey: .intimacy)
        try container.encode(highestUnlockedLevel, forKey: .highestUnlockedLevel)
        try container.encode(actualStage, forKey: .actualStage)
        try container.encode(appearanceMode, forKey: .appearanceMode)
        try container.encode(appearanceRevision, forKey: .appearanceRevision)
        try container.encode(headPatDay, forKey: .headPatDay)
        try container.encode(headPatCount, forKey: .headPatCount)
        try container.encode(todayCounts, forKey: .todayCounts)
        try container.encode(lastSettledDay, forKey: .lastSettledDay)
        try container.encode(drawQuota, forKey: .drawQuota)
        try container.encode(eventDeviceID, forKey: .eventDeviceID)
        try container.encode(pendingEvents, forKey: .pendingEvents)
        try container.encodeIfPresent(pendingInheritance, forKey: .pendingInheritance)
        if !giftReceipts.isEmpty { try container.encode(giftReceipts, forKey: .giftReceipts) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pendingInheritance = try container.decodeIfPresent(PetPendingInheritance.self, forKey: .pendingInheritance)
        if container.contains(.giftReceipts) {
            giftReceipts = try container.decode([PetGiftReceipt].self, forKey: .giftReceipts)
        }
        adoption = try container.decode(AdoptionPhase.self, forKey: .adoption)
        intimacy = try container.decode(Int.self, forKey: .intimacy)
        highestUnlockedLevel = try container.decode(Int.self, forKey: .highestUnlockedLevel)
        actualStage = try container.decode(GrowthStage.self, forKey: .actualStage)
        appearanceMode = try container.decode(AppearanceMode.self, forKey: .appearanceMode)
        appearanceRevision = try container.decode(Int.self, forKey: .appearanceRevision)
        headPatDay = try container.decodeIfPresent(String.self, forKey: .headPatDay)
        let legacyHeadCount = try container.contains(.headPatCount)
            ? container.decode(Int.self, forKey: .headPatCount) : 0
        if container.contains(.todayCounts) {
            todayCounts = try container.decode(PetDailyCounts.self, forKey: .todayCounts)
            lastSettledDay = try container.decodeIfPresent(String.self, forKey: .lastSettledDay)
            drawQuota = try container.decode(PetDrawQuota.self, forKey: .drawQuota)
            eventDeviceID = try container.decodeIfPresent(String.self, forKey: .eventDeviceID)
            pendingEvents = try container.decode([PetSyncEvent].self, forKey: .pendingEvents)
        } else {
            todayCounts.petHead = legacyHeadCount
            drawQuota.grant(through: provenPeak)
        }

        guard hasValidGrowth, headPatCount == legacyHeadCount,
              container.contains(.headPatDay) == container.contains(.headPatCount),
              appearanceRevision >= -1, appearanceRevision != -1 || appearanceMode == .automatic,
              pendingInheritance.map({ (0...1).contains($0.version) && $0.growth.isValid && eventDeviceID != nil }) ?? true,
              eventDeviceID.map({ UUID(uuidString: $0) != nil }) ?? true,
              giftReceipts.isEmpty || eventDeviceID != nil,
              giftReceipts.allSatisfy({ $0.gift.isValid }),
              Set(giftReceipts.map { Data($0.gift.giftId.utf8) }).count == giftReceipts.count,
              Set(pendingEvents.map(\.eventId)).count == pendingEvents.count else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "领养或成长存档数据不一致，已保留原存档。"))
        }
    }
}
