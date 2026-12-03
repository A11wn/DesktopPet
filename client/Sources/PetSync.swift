import Darwin
import Foundation
import Security

/// Only a confirmed keychain miss permits minting an ID. Locked keychains and
/// damaged entries never silently create a second device on the server.
struct PetDeviceIdentity {
    private let service: String
    private let keychain: SecKeychain?

    init(service: String = "com.allwn.DesktopPet.identity", keychain: SecKeychain? = nil) {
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
            let status = SecItemCopyMatching(query as CFDictionary, &item)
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
            let status = SecItemAdd(item as CFDictionary, nil)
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
            return "暂时无法读取雪糕的钥匙串设备标识（\(status)）。"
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
    let drawQuota: DrawQuota
    // Synthesized Encodable omits a nil Optional. The agreed heartbeat includes
    // currentOutfit even for a v1.0 pet, explicitly encoded as JSON null.
    private let currentOutfit = Unequipped()
    private struct Unequipped: Encodable {
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        }
    }

    struct DrawQuota: Encodable {
        let awardedThresholds: [Int]
        let remaining: Int
    }

    init(deviceId: String, state: PetLifecycleState, mode: PetRuntimeMode,
         at date: Date = Date(), calendar: Calendar = .current) {
        self.deviceId = deviceId
        deviceModel = Self.hardwareModel
        appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        adopted = state.adoption == .adopted
        actualStage = adopted ? state.actualStage.rawValue : "carrier"
        displayStage = adopted ? state.displayedStage.rawValue : "carrier"
        appliedAppearanceVersion = state.appearanceRevision
        level = state.currentLevel
        maxUnlockedLevel = state.highestUnlockedLevel
        intimacy = state.intimacy
        let counts = state.dailyCounts(at: date, calendar: calendar)
        todayCounts = ["petHead": counts.petHead, "feed": counts.feed,
                       "water": counts.water, "play": counts.play]
        self.mode = mode
        drawQuota = DrawQuota(awardedThresholds: state.drawQuota.awardedThresholds.sorted(),
                              remaining: state.drawQuota.remaining)
    }

    private static let hardwareModel: String = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: bytes)
    }()
}

struct PetSyncConfiguration {
    let baseURL: URL
    fileprivate let token: String

    init(baseURL: URL, token: String) throws {
        guard let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token.rangeOfCharacter(from: .newlines) == nil else {
            throw PetSyncError.invalidConfiguration
        }
        self.baseURL = baseURL
        self.token = token
    }

    static func configured() throws -> PetSyncConfiguration? {
        let address = Bundle.main.object(forInfoDictionaryKey: "DesktopPetAPIBaseURL") as? String
        let token = Bundle.main.object(forInfoDictionaryKey: "DesktopPetAPIToken") as? String
        if address == nil, token == nil { return nil }
        guard let address, let base = URL(string: address), let token else {
            throw PetSyncError.invalidConfiguration
        }
        return try Self(baseURL: base, token: token)
    }
}

private final class PetSyncSessionDelegate: NSObject, URLSessionTaskDelegate {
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
    var onError: ((Error) -> Void)?
    private let configuration: PetSyncConfiguration
    private let deviceId: String
    private let store: PetLifecycleStore
    private let session: URLSession
    private var inFlight = false

    init(configuration: PetSyncConfiguration, deviceId: String, store: PetLifecycleStore,
         session: URLSession? = nil) {
        self.configuration = configuration
        self.deviceId = deviceId
        self.store = store
        if let session { self.session = session }
        else {
            let options = URLSessionConfiguration.ephemeral
            options.timeoutIntervalForRequest = 15
            options.timeoutIntervalForResource = 30
            options.httpShouldSetCookies = false
            options.urlCache = nil
            self.session = URLSession(configuration: options, delegate: PetSyncSessionDelegate(), delegateQueue: nil)
        }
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
            guard let identity = UUID(uuidString: deviceId) else { throw PetSyncError.invalidIdentity }
            if let owner = store.state.eventDeviceID, UUID(uuidString: owner) != identity {
                throw PetSyncError.otherDevice
            }
            if store.state.eventDeviceID == nil { try store.transaction { $0.eventDeviceID = self.deviceId } }
            let heartbeat = PetHeartbeat(deviceId: deviceId, state: store.state, mode: mode)
            try post("api/pet/heartbeat", body: heartbeat) { result in
                do {
                    let (_, data) = try result.get()
                    if !data.isEmpty {
                        let reply = try JSONDecoder().decode(HeartbeatReply.self, from: data)
                        if let owner = reply.deviceId, UUID(uuidString: owner) != identity {
                            throw PetSyncError.otherDevice
                        }
                        if let command = reply.appearanceControl {
                            let mode: AppearanceMode?
                            if command.mode == "auto" { mode = .automatic }
                            else { mode = GrowthStage(rawValue: command.mode).flatMap { AppearanceMode(rawValue: $0.rawValue) } }
                            guard let mode, command.version >= 0 else { throw PetSyncError.invalidResponse }
                            try self.onAppearance?(mode, command.version)
                        }
                        if let gifts = reply.pendingGifts { self.onPendingGifts?(gifts) }
                    }
                    try self.sendEvents(finish)
                } catch { finish(error) }
            }
        } catch { finish(error) }
    }

    private struct HeartbeatReply: Decodable {
        let deviceId: String?
        let appearanceControl: Appearance?
        let pendingGifts: [PetGiftSummary]?
        struct Appearance: Decodable { let mode: String; let version: Int }

        private enum CodingKeys: String, CodingKey { case deviceId, appearanceControl, pendingGifts }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId)
            appearanceControl = try container.decodeIfPresent(Appearance.self, forKey: .appearanceControl)
            // [] is an authoritative empty mailbox. Older servers may omit this
            // field; an absent or invalid summary preserves the last known list
            // without interrupting independent care-event delivery.
            if let gifts = try? container.decode([PetGiftSummary].self, forKey: .pendingGifts),
               gifts.allSatisfy({ !$0.giftId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                var seen = Set<String>()
                pendingGifts = gifts.filter { seen.insert($0.giftId).inserted }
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
        var request = URLRequest(url: configuration.baseURL.appendingPathComponent(route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.token, forHTTPHeaderField: "X-Pet-Token")
        request.httpBody = try JSONEncoder().encode(body)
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
