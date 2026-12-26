import Darwin
import Foundation
import Security

/// Legacy login-keychain ACLs can prompt even when a SecItem query has a noninteractive LAContext.
/// Scope the process setting to the synchronous call and restore its previous value.
enum PetKeychainAccess {
    private static let lock = NSLock()

    static func withoutPrompt(_ operation: () -> OSStatus) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        var allowed = DarwinBoolean(false)
        let status = SecKeychainGetUserInteractionAllowed(&allowed)
        guard status == errSecSuccess else { return status }
        guard allowed.boolValue else { return operation() }
        let disabled = SecKeychainSetUserInteractionAllowed(false)
        guard disabled == errSecSuccess else { return disabled }
        defer { SecKeychainSetUserInteractionAllowed(true) }
        return operation()
    }
}

/// Only a confirmed keychain miss permits minting an ID. Locked keychains and
/// damaged entries never silently create a second device on the server.
struct PetDeviceIdentity {
    private let service: String
    private let keychain: SecKeychain?

    init(service: String = "invalid.example.DesktopPet.identity", keychain: SecKeychain? = nil) {
        self.service = service
        self.keychain = keychain
    }

    func loadOrCreate() throws -> String {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "deviceId"
        ]
        func read() throws -> String? {
            var query = attributes
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            if let keychain { query[kSecMatchSearchList as String] = [keychain] }
            var item: CFTypeRef?
            let status = PetKeychainAccess.withoutPrompt { SecItemCopyMatching(query as CFDictionary, &item) }
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
            guard let data = item as? Data, let id = String(data: data, encoding: .utf8) else {
                throw PetSyncError.invalidIdentity
            }
            return id
        }
        return try Self.resolve(read: read) { id in
            var item = attributes
            if let keychain { item[kSecUseKeychain as String] = keychain }
            item[kSecAttrLabel as String] = "雪糕设备标识"
            item[kSecValueData as String] = Data(id.utf8)
            let status = PetKeychainAccess.withoutPrompt { SecItemAdd(item as CFDictionary, nil) }
            if status == errSecDuplicateItem { return false }
            guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
            return true
        }
    }

    static func resolve(read: () throws -> String?, insert: (String) throws -> Bool) throws -> String {
        func existing() throws -> String? {
            guard let id = try read() else { return nil }
            guard UUID(uuidString: id) != nil else { throw PetSyncError.invalidIdentity }
            return id
        }
        if let id = try existing() { return id }
        let id = UUID().uuidString.lowercased()
        if try insert(id) { return id }
        // Another launch/process may have created the identity after our read.
        if let id = try existing() { return id }
        throw PetSyncError.keychain(errSecDuplicateItem)
    }
}

enum PetSyncError: LocalizedError {
    case keychain(OSStatus)
    case invalidIdentity
    case otherDevice
    case invalidConfiguration
    case invalidResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "暂时无法访问雪糕的钥匙串记录（\(status)）。"
        case .invalidIdentity: return "钥匙串中的雪糕设备标识无效，原记录已保留。"
        case .otherDevice: return "此存档的待传记录属于另一台设备，请使用换机继承流程。"
        case .invalidConfiguration: return "雪糕云端同步需要有效的 HTTPS 服务地址和客户端凭据。"
        case .invalidResponse: return "雪糕云端响应格式无效，未确认的记录将稍后重试。"
        case .http(let code): return "雪糕云端暂时无法同步（HTTP \(code)）。"
        }
    }
}

struct PetSyncEvent: Codable, Equatable {
    let eventId: UUID
    let eventType: String
    let deltaScore: Int
    let detail: [String: String]
    let clientTimestamp: String

    init(_ type: String, deltaScore: Int = 0, detail: [String: String] = [:], at: Date = Date()) {
        eventId = UUID()
        eventType = type
        self.deltaScore = deltaScore
        self.detail = detail
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        clientTimestamp = clock.string(from: at)
    }
}

enum PetRuntimeMode: String, Encodable { case desktop, pinned, sleeping }

struct PetGiftSummary: Decodable, Equatable {
    let giftId: String
    let title: String?
}

/// v1.0 has no equipped outfits. A future outfit cannot be faithfully
/// restored by this client, so decoding accepts only an explicit null.
private struct PetUnequipped: Codable {
    init() {}
    init(from decoder: Decoder) throws {
        guard try decoder.singleValueContainer().decodeNil() else { throw PetSyncError.invalidResponse }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encodeNil()
    }
}

struct PetHeartbeat: Encodable {
    let deviceId: String
    let deviceModel: String
    let appVersion: String
    let adopted: Bool
    let actualStage: String
    let displayStage: String
    let appliedAppearanceVersion: Int
    let level: Int
    let maxUnlockedLevel: Int
    let intimacy: Int
    let todayCounts: [String: Int]
    let mode: PetRuntimeMode
    let drawQuota: PetDrawQuota
    let growthSnapshot: PetGrowthSnapshot
    let appliedInheritanceId: UUID?
    // Synthesized Encodable omits a nil Optional. The agreed heartbeat includes
    // currentOutfit even for a v1.0 pet, explicitly encoded as JSON null.
    private let currentOutfit = PetUnequipped()

    init(deviceId: String, state: PetLifecycleState, mode: PetRuntimeMode,
         at date: Date = Date(), calendar: Calendar = .current) {
        self.deviceId = deviceId
        deviceModel = Self.hardwareModel
        appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        self.mode = mode
        let day = PetLifecycleState.localDayKey(for: date, calendar: calendar) ?? ""
        var growth = state.pendingInheritance?.growth ?? state.growthSnapshot(asOfDay: day)
        // A v0 source only has the projected counters. A retry after midnight
        // must still confirm that exact summary before sending today's progress.
        if state.pendingInheritance?.version != 0 { growth.asOfDay = day }
        growthSnapshot = growth
        appliedInheritanceId = state.pendingInheritance?.id
        adopted = growth.adoption == .adopted
        actualStage = adopted ? growth.actualStage.rawValue : "carrier"
        displayStage = adopted ? (state.appearanceMode.fixedStage ?? growth.actualStage).rawValue : "carrier"
        appliedAppearanceVersion = state.appearanceRevision
        level = PetLifecycleState.level(for: growth.intimacy)
        maxUnlockedLevel = growth.highestUnlockedLevel
        intimacy = growth.intimacy
        let counts = growth.projectedCounts
        todayCounts = ["petHead": counts.petHead, "feed": counts.feed,
                       "water": counts.water, "play": counts.play]
        drawQuota = growth.drawQuota
    }

    private static let hardwareModel: String = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: bytes)
    }()
}

private struct PetInheritanceCommand: Decodable {
    let id: UUID
    let version: Int
    let state: Summary

    struct Summary: Decodable {
        let adopted: Bool
        let actualStage: String
        let maxUnlockedLevel: Int
        let level: Int
        let intimacy: Int
        let todayCounts: PetDailyCounts
        let drawQuota: PetDrawQuota
        let currentOutfit: PetUnequipped
        let growthSnapshot: PetGrowthSnapshot?
    }

    func validated(on day: String) throws -> PetPendingInheritance {
        let growth: PetGrowthSnapshot
        switch (version, state.growthSnapshot) {
        case (1, .some(let raw)):
            growth = raw
        case (0, nil):
            // Old heartbeats never distinguished an unopened carrier from an
            // opening one, nor supplied allowance dates. Anchor those counters
            // to the day of restoration without inventing historical decay.
            let stage = GrowthStage(rawValue: state.actualStage) ?? .kitten
            growth = PetGrowthSnapshot(version: 1, asOfDay: day,
                adoption: state.adopted ? .adopted : .waiting, intimacy: state.intimacy,
                highestUnlockedLevel: state.maxUnlockedLevel, actualStage: stage, todayCounts: state.todayCounts,
                headPatDay: state.todayCounts.petHead == 0 ? nil : day, headPatCount: state.todayCounts.petHead,
                lastSettledDay: state.intimacy > 0 ? day : nil, drawQuota: state.drawQuota)
        default: throw PetSyncError.invalidResponse
        }
        guard growth.isValid,
              state.adopted == (growth.adoption == .adopted),
              state.actualStage == (state.adopted ? growth.actualStage.rawValue : "carrier"),
              state.level == PetLifecycleState.level(for: growth.intimacy),
              state.maxUnlockedLevel == growth.highestUnlockedLevel, state.intimacy == growth.intimacy,
              state.drawQuota == growth.drawQuota, state.todayCounts == growth.projectedCounts else {
            throw PetSyncError.invalidResponse
        }
        return PetPendingInheritance(id: id, version: version, growth: growth)
    }
}

struct PetSyncConfiguration {
    let baseURL: URL
    fileprivate let token: String

    init(baseURL: URL, token: String) throws {
        guard Self.isValidEndpoint(baseURL),
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token.rangeOfCharacter(from: .newlines) == nil else {
            throw PetSyncError.invalidConfiguration
        }
        self.baseURL = baseURL
        self.token = token
    }

    static func isValidEndpoint(_ baseURL: URL) -> Bool {
        guard let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }
}

final class PetSyncSessionDelegate: NSObject, URLSessionTaskDelegate {
    static func makeSession() -> URLSession {
        let options = URLSessionConfiguration.ephemeral
        options.timeoutIntervalForRequest = 15
        options.timeoutIntervalForResource = 30
        options.httpShouldSetCookies = false
        options.urlCache = nil
        return URLSession(configuration: options, delegate: PetSyncSessionDelegate(), delegateQueue: nil)
    }

    // Keep the client token and device data confined to the configured endpoint.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// All store access, callbacks and request sequencing stay on the main thread.
/// A failed request or local acknowledgment write leaves the original event IDs
/// on disk. Only IDs in the transmitted batch can be removed on success.
final class PetSyncClient {
    var onAppearance: ((AppearanceMode, Int) throws -> Void)?
    var onPendingGifts: (([PetGiftSummary]) -> Void)?
    var onInheritanceApplied: (() -> Void)?
    var onError: ((Error) -> Void)?
    private let configuration: PetSyncConfiguration
    private let deviceId: String
    private let store: PetLifecycleStore
    private let session: URLSession
    private var inFlight = false
    // Gift IDs are opaque SQLite TEXT keys; remain byte-exact even for Unicode.
    private var fetchedGifts: [Data: PetGift] = [:]
    private var giftSummaries: [PetGiftSummary] = []
    private var claimCallbacks: [Data: [(Result<Void, Error>) -> Void]] = [:]

    init(configuration: PetSyncConfiguration, deviceId: String, store: PetLifecycleStore,
         session: URLSession? = nil) {
        self.configuration = configuration
        self.deviceId = deviceId
        self.store = store
        self.session = session ?? PetSyncSessionDelegate.makeSession()
    }

    func synchronize(mode: PetRuntimeMode, completion: ((Bool) -> Void)? = nil) {
        guard !inFlight else { completion?(false); return }
        inFlight = true
        func finish(_ error: Error?) {
            self.inFlight = false
            if let error { self.onError?(error) }
            completion?(error == nil)
        }
        do {
            let identity = try boundIdentity()
            // An ACK may have been lost after the server removed the gift
            // from its mailbox. Retry from disk independently of its summaries.
            retryGiftClaims(store.state.pendingGiftClaimIDs[...]) { claimError in
                do {
                    try self.sendHeartbeat(mode: mode, identity: identity) {
                        finish($0 ?? claimError)
                    }
                } catch { finish(error) }
            }
        } catch { finish(error) }
    }

    private func boundIdentity() throws -> UUID {
        guard let identity = UUID(uuidString: deviceId) else { throw PetSyncError.invalidIdentity }
        if let owner = store.state.eventDeviceID, UUID(uuidString: owner) != identity {
            throw PetSyncError.otherDevice
        }
        if store.state.eventDeviceID == nil { try store.transaction { $0.eventDeviceID = self.deviceId } }
        return identity
    }

    private func publishGifts(_ summaries: [PetGiftSummary]) {
        giftSummaries = summaries.filter { store.state.giftReceipts[$0.giftId] == nil }
        onPendingGifts?(giftSummaries)
    }

    private struct Mailbox: Decodable {
        let deviceId: UUID
        let pendingGifts: [PetGift]
    }

    func fetchPendingGifts(completion: @escaping (Result<[PetGift], Error>) -> Void) {
        do {
            let owner = try boundIdentity()
            let url = configuration.baseURL.appendingPathComponent("api/pet/gifts/pending")
                .appending(queryItems: [URLQueryItem(name: "deviceId", value: deviceId)])
            request(url, body: nil) { result in
                do {
                    let (code, data) = try result.get()
                    guard code == 200 else { throw PetSyncError.invalidResponse }
                    let mailbox = try JSONDecoder().decode(Mailbox.self, from: data)
                    guard mailbox.deviceId == owner else { throw PetSyncError.otherDevice }
                    guard mailbox.pendingGifts.allSatisfy(\.isValid),
                          Set(mailbox.pendingGifts.map { Data($0.giftId.utf8) }).count == mailbox.pendingGifts.count else {
                        throw PetSyncError.invalidResponse
                    }
                    let available = mailbox.pendingGifts.filter { self.store.state.giftReceipts[$0.giftId] == nil }
                    self.fetchedGifts = Dictionary(uniqueKeysWithValues: available.map { (Data($0.giftId.utf8), $0) })
                    self.publishGifts(available.map { PetGiftSummary(giftId: $0.giftId, title: $0.title) })
                    completion(.success(available))
                } catch { completion(.failure(error)) }
            }
        } catch { completion(.failure(error)) }
    }

    func claimGift(_ gift: PetGift, completion: @escaping (Result<Void, Error>) -> Void) {
        do {
            _ = try boundIdentity()
            // Credit only immutable contents fetched for this device or
            // previously saved by this device before a crashed/failed ACK.
            let key = Data(gift.giftId.utf8)
            guard let original = fetchedGifts[key] ?? store.state.giftReceipts[gift.giftId]?.gift,
                  original == gift else {
                throw PetSyncError.invalidResponse
            }
            _ = try store.creditGift(original, deviceId: deviceId)
            fetchedGifts.removeValue(forKey: key)
            if giftSummaries.contains(where: { $0.giftId.utf8.elementsEqual(gift.giftId.utf8) }) {
                publishGifts(giftSummaries)
            }
            sendGiftClaim(gift.giftId, completion: completion)
        } catch { completion(.failure(error)) }
    }

    private struct GiftClaim: Encodable { let deviceId: String; let giftId: String }
    private struct GiftAcknowledgment: Decodable { let deviceId: UUID; let giftId: String; let claimed: Bool }

    private func sendGiftClaim(_ id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let key = Data(id.utf8)
        if claimCallbacks[key] != nil {
            claimCallbacks[key]?.append(completion)
            return
        }
        claimCallbacks[key] = [completion]
        func finish(_ result: Result<Void, Error>) {
            let callbacks = self.claimCallbacks.removeValue(forKey: key) ?? []
            for callback in callbacks { callback(result) }
        }
        do {
            let owner = try boundIdentity()
            try post("api/pet/gifts/claim", body: GiftClaim(deviceId: deviceId, giftId: id)) { result in
                do {
                    let (code, data) = try result.get()
                    guard code == 200 else { throw PetSyncError.invalidResponse }
                    let receipt = try JSONDecoder().decode(GiftAcknowledgment.self, from: data)
                    guard receipt.deviceId == owner else { throw PetSyncError.otherDevice }
                    guard receipt.giftId.utf8.elementsEqual(id.utf8), receipt.claimed else {
                        throw PetSyncError.invalidResponse
                    }
                    _ = try self.store.acknowledgeGift(id, deviceId: self.deviceId)
                    finish(.success(()))
                } catch { finish(.failure(error)) }
            }
        } catch { finish(.failure(error)) }
    }

    private func retryGiftClaims(_ ids: ArraySlice<String>, firstError: Error? = nil,
                                 finish: @escaping (Error?) -> Void) {
        guard let id = ids.first else { finish(firstError); return }
        sendGiftClaim(id) { result in
            switch result {
            case .success: self.retryGiftClaims(ids.dropFirst(), firstError: firstError, finish: finish)
            case .failure(let error): self.retryGiftClaims(ids.dropFirst(), firstError: firstError ?? error, finish: finish)
            }
        }
    }

    private func sendHeartbeat(mode: PetRuntimeMode, identity: UUID,
                               finish: @escaping (Error?) -> Void) throws {
        let heartbeat = PetHeartbeat(deviceId: deviceId, state: store.state, mode: mode)
        try post("api/pet/heartbeat", body: heartbeat) { result in
            do {
                let (_, data) = try result.get()
                let reply = data.isEmpty ? nil : try JSONDecoder().decode(HeartbeatReply.self, from: data)
                if let owner = reply?.deviceId, UUID(uuidString: owner) != identity { throw PetSyncError.otherDevice }
                let day = PetLifecycleState.localDayKey(for: Date(), calendar: .current) ?? ""
                let pending = try reply?.inheritanceSnapshot?.validated(on: day)
                if heartbeat.appliedInheritanceId != nil || pending != nil {
                    // A successful restore acknowledgment comes from this exact
                    // device and no longer lists the same command as pending.
                    guard let owner = reply?.deviceId, UUID(uuidString: owner) == identity,
                          pending == nil || pending?.id != heartbeat.appliedInheritanceId else {
                        throw PetSyncError.invalidResponse
                    }
                }
                if let command = reply?.appearanceControl {
                    let mode = command.mode == "auto" ? AppearanceMode.automatic : AppearanceMode(rawValue: command.mode)
                    guard let mode, command.mode != "automatic", command.version >= 0 else { throw PetSyncError.invalidResponse }
                    try self.onAppearance?(mode, command.version)
                }
                if let gifts = reply?.pendingGifts { self.publishGifts(gifts) }
                if let pending {
                    try self.store.transaction {
                        $0.restoreGrowth(pending.growth)
                        _ = $0.restoreEarnedLevelFloor()
                        $0.pendingInheritance = pending
                    }
                    try self.sendHeartbeat(mode: mode, identity: identity, finish: finish)
                    self.onInheritanceApplied?()
                    return
                }
                if heartbeat.appliedInheritanceId != nil {
                    try self.store.transaction { $0.pendingInheritance = nil }
                    let latest = PetHeartbeat(deviceId: self.deviceId, state: self.store.state, mode: mode)
                    if latest.growthSnapshot != heartbeat.growthSnapshot {
                        try self.sendHeartbeat(mode: mode, identity: identity, finish: finish)
                        return
                    }
                }
                try self.sendEvents(finish)
            } catch { finish(error) }
        }
    }

    private struct HeartbeatReply: Decodable {
        let deviceId: String?
        let appearanceControl: Appearance?
        let pendingGifts: [PetGiftSummary]?
        let inheritanceSnapshot: PetInheritanceCommand?
        struct Appearance: Decodable { let mode: String; let version: Int }

        private enum CodingKeys: String, CodingKey { case deviceId, appearanceControl, pendingGifts, inheritanceSnapshot }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId)
            inheritanceSnapshot = try container.decodeIfPresent(PetInheritanceCommand.self, forKey: .inheritanceSnapshot)
            appearanceControl = try container.decodeIfPresent(Appearance.self, forKey: .appearanceControl)
            // [] is an authoritative empty mailbox. Older servers may omit this
            // field; an absent or invalid summary preserves the last known list
            // without interrupting independent care-event delivery.
            if let gifts = try? container.decode([PetGiftSummary].self, forKey: .pendingGifts),
               gifts.allSatisfy({ !$0.giftId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                var seen = Set<Data>()
                pendingGifts = gifts.filter { seen.insert(Data($0.giftId.utf8)).inserted }
            } else {
                pendingGifts = nil
            }
        }
    }

    private struct EventBatch: Encodable {
        let deviceId: String
        let events: [PetSyncEvent]
    }

    private struct EventReceipt: Decodable {
        let acceptedEventIds: [UUID]
    }

    private func sendEvents(_ finish: @escaping (Error?) -> Void) throws {
        let events = Array(store.state.pendingEvents.prefix(100))
        guard !events.isEmpty else { finish(nil); return }
        let sent = Set(events.map(\.eventId))
        try post("api/pet/events", body: EventBatch(deviceId: deviceId, events: events)) { result in
            do {
                let (code, body) = try result.get()
                let accepted: Set<UUID>
                if code == 204 { accepted = sent }
                else if code == 200 {
                    let receipt = try JSONDecoder().decode(EventReceipt.self, from: body)
                    accepted = Set(receipt.acceptedEventIds)
                    guard accepted.isSubset(of: sent) else { throw PetSyncError.invalidResponse }
                } else { throw PetSyncError.invalidResponse }
                try self.store.transaction { $0.pendingEvents.removeAll { accepted.contains($0.eventId) } }
                finish(nil)
            } catch { finish(error) }
        }
    }

    private func post<Body: Encodable>(_ route: String, body: Body,
                                       completion: @escaping (Result<(Int, Data), Error>) -> Void) throws {
        let data = try JSONEncoder().encode(body)
        request(configuration.baseURL.appendingPathComponent(route), body: data, completion: completion)
    }

    private func request(_ url: URL, body: Data?, completion: @escaping (Result<(Int, Data), Error>) -> Void) {
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue(configuration.token, forHTTPHeaderField: "X-Pet-Token")
        session.dataTask(with: request) { data, response, error in
            let result: Result<(Int, Data), Error>
            if let error { result = .failure(error) }
            else if let response = response as? HTTPURLResponse {
                if (200..<300).contains(response.statusCode) {
                    result = .success((response.statusCode, data ?? Data()))
                } else { result = .failure(PetSyncError.http(response.statusCode)) }
            } else { result = .failure(PetSyncError.invalidResponse) }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }
}
