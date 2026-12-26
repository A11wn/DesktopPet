import Foundation

enum PetLifecycleStoreError: LocalizedError {
    case unsupportedVersion(Int)
    case invalidSave

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return "此领养存档使用不受支持的版本（\(version)）。请使用匹配的雪糕版本；原存档未修改。"
        case .invalidSave:
            return "无法读取雪糕的领养与成长存档。原存档已保留，请检查或恢复存档后重试。"
        }
    }
}

enum PetGiftStoreError: LocalizedError {
    case otherDevice, invalidGift, conflictingGift, missingCredit

    var errorDescription: String? {
        switch self {
        case .otherDevice: return "礼盒与这台 Mac 的云存档不匹配。"
        case .invalidGift: return "礼盒内容无效，请重新同步。"
        case .conflictingGift: return "同一礼盒编号的内容不同，请核对投递记录。"
        case .missingCredit: return "本机还没有这份礼盒的领取记录。"
        }
    }
}

/// The application owns one instance on the main thread. Each mutation is a
/// copy/write/commit transaction, so failed disk writes never advance live state.
final class PetLifecycleStore {
    private static let careSchemaVersion = 4
    private static let giftSchemaVersion = 5
    private let url: URL
    private var needsMigration = false
    private(set) var state: PetLifecycleState

    private struct Header: Decodable { let schemaVersion: Int }
    private struct Save: Codable {
        let schemaVersion: Int
        let state: PetLifecycleState

        private enum CodingKeys: String, CodingKey { case schemaVersion, state }
        private enum CareKeys: String, CodingKey, CaseIterable {
            case headPatDay, headPatCount, todayCounts, lastSettledDay
            case drawQuota, eventDeviceID, pendingEvents
        }

        // Validate retired v3 fields before discarding them. They never enter
        // the live state, the current save, or a heartbeat.
        private enum Version3Keys: String, CodingKey { case stats, needsEnergyRest, lastCareAt }
        private struct Version3Stats: Decodable {
            let satiety: Double, water: Double, mood: Double, energy: Double
            var isValid: Bool { [satiety, water, mood, energy].allSatisfy { (0...100).contains($0) } }
        }

        init(schemaVersion: Int, state: PetLifecycleState) {
            self.schemaVersion = schemaVersion
            self.state = state
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            if schemaVersion >= 2 {
                let care = try container.nestedContainer(keyedBy: CareKeys.self, forKey: .state)
                let required: [CareKeys] = schemaVersion == 2 ? [.headPatDay, .headPatCount] : CareKeys.allCases
                guard required.allSatisfy(care.contains) else {
                    throw DecodingError.dataCorruptedError(forKey: .state, in: container,
                        debugDescription: "养成存档字段缺失，已保留原存档。")
                }
            }
            state = try container.decode(PetLifecycleState.self, forKey: .state)
            guard state.giftReceipts.isEmpty == (schemaVersion < PetLifecycleStore.giftSchemaVersion) else {
                throw PetLifecycleStoreError.invalidSave
            }
            if schemaVersion == 3 {
                let legacy = try container.nestedContainer(keyedBy: Version3Keys.self, forKey: .state)
                let stats = try legacy.decode(Version3Stats.self, forKey: .stats)
                let resting = try legacy.decode(Bool.self, forKey: .needsEnergyRest)
                let lastCareAt = try legacy.decode(Date?.self, forKey: .lastCareAt)
                guard stats.isValid, resting ? stats.energy < 60 : stats.energy > 0,
                      (state.lastSettledDay == nil) == (lastCareAt == nil) else {
                    throw DecodingError.dataCorruptedError(forKey: .state, in: container,
                        debugDescription: "旧版养成存档数据不一致，已保留原存档。")
                }
            }
        }
    }

    init(url: URL) throws {
        self.url = url
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            state = PetLifecycleState()
            return
        }
        let decoder = JSONDecoder()
        let version: Int
        do { version = try decoder.decode(Header.self, from: data).schemaVersion }
        catch { throw PetLifecycleStoreError.invalidSave }
        guard (1...Self.giftSchemaVersion).contains(version) else { throw PetLifecycleStoreError.unsupportedVersion(version) }
        do { state = try decoder.decode(Save.self, from: data).state }
        catch { throw PetLifecycleStoreError.invalidSave }
        let restoredLevel = state.restoreEarnedLevelFloor()
        needsMigration = version < Self.careSchemaVersion || restoredLevel
    }

    static func defaultURL() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: false)
        return directory.appendingPathComponent("invalid.example.DesktopPet", isDirectory: true)
            .appendingPathComponent("lifecycle.json", isDirectory: false)
    }

    /// Normal startup upgrades a validated save even if no interaction occurs.
    /// Merely reading a file or opening a new, empty store has no write effect.
    func migrateIfNeeded() throws {
        if needsMigration { try persist(state) }
    }

    private func persist(_ candidate: PetLifecycleState) throws {
        if !state.giftReceipts.isEmpty {
            // A local reset or a restored growth snapshot must never transfer or
            // discard already credited items, including ones awaiting a server reply.
            guard let owner = state.eventDeviceID, let nextOwner = candidate.eventDeviceID,
                  UUID(uuidString: owner) == UUID(uuidString: nextOwner) else {
                throw PetGiftStoreError.otherDevice
            }
            guard state.giftReceipts.count <= candidate.giftReceipts.count,
                  zip(state.giftReceipts, candidate.giftReceipts).allSatisfy({ previous, next in
                next.gift == previous.gift && next.gift.giftId.utf8.elementsEqual(previous.gift.giftId.utf8)
                    && (!previous.acknowledged || next.acknowledged)
            }) else { throw PetGiftStoreError.conflictingGift }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // v4 clients may continue to open saves until their first gift. After
        // crediting one, an older client must reject the save rather than erase the receipt.
        let version = candidate.giftReceipts.isEmpty ? Self.careSchemaVersion : Self.giftSchemaVersion
        let data = try encoder.encode(Save(schemaVersion: version, state: candidate))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        state = candidate
        needsMigration = false
    }

    @discardableResult
    func transaction(_ change: (inout PetLifecycleState) -> Void) throws -> Bool {
        var candidate = state
        change(&candidate)
        guard candidate != state else { return false }
        try persist(candidate)
        return true
    }

    private func requireGiftDevice(_ deviceId: String) throws {
        guard let identity = UUID(uuidString: deviceId),
              let owner = state.eventDeviceID, UUID(uuidString: owner) == identity else {
            throw PetGiftStoreError.otherDevice
        }
    }

    @discardableResult
    func creditGift(_ gift: PetGift, deviceId: String) throws -> Bool {
        try requireGiftDevice(deviceId)
        guard gift.isValid else { throw PetGiftStoreError.invalidGift }
        if let receipt = state.giftReceipts[gift.giftId] {
            guard receipt.gift == gift else {
                throw PetGiftStoreError.conflictingGift
            }
            return false
        }
        return try transaction {
            $0.giftReceipts.append(PetGiftReceipt(gift: gift, acknowledged: false))
        }
    }

    @discardableResult
    func acknowledgeGift(_ giftId: String, deviceId: String) throws -> Bool {
        try requireGiftDevice(deviceId)
        guard let index = state.giftReceipts.firstIndex(where: { $0.gift.giftId.utf8.elementsEqual(giftId.utf8) }) else {
            throw PetGiftStoreError.missingCredit
        }
        return try transaction { $0.giftReceipts[index].acknowledged = true }
    }
}
