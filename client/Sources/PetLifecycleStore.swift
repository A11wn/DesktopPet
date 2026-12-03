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

/// The application owns one instance on the main thread. Each mutation is a
/// copy/write/commit transaction, so failed disk writes never advance live state.
final class PetLifecycleStore {
    private static let schemaVersion = 4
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
        guard (1...Self.schemaVersion).contains(version) else { throw PetLifecycleStoreError.unsupportedVersion(version) }
        do { state = try decoder.decode(Save.self, from: data).state }
        catch { throw PetLifecycleStoreError.invalidSave }
        let restoredLevel = state.restoreEarnedLevelFloor()
        needsMigration = version < Self.schemaVersion || restoredLevel
    }

    static func defaultURL() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: false)
        return directory.appendingPathComponent("com.allwn.DesktopPet", isDirectory: true)
            .appendingPathComponent("lifecycle.json", isDirectory: false)
    }

    /// Normal startup upgrades a validated save even if no interaction occurs.
    /// Merely reading a file or opening a new, empty store has no write effect.
    func migrateIfNeeded() throws {
        if needsMigration { try persist(state) }
    }

    private func persist(_ candidate: PetLifecycleState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Save(schemaVersion: Self.schemaVersion, state: candidate))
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
}
