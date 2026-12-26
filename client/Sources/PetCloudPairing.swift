import Foundation
import Security

/// Persist the per-device token before contacting the server so a lost reply
/// can be recovered after relaunch. Only one-time invitations are stored here.
struct PetPairingRecord: Codable, Equatable {
    let token: String
    let invitation: String?
    let paired: Bool
}

protocol PetPairingCredentialStore {
    func read(account: String) throws -> PetPairingRecord?
    func insert(_ record: PetPairingRecord, account: String) throws -> Bool
    func replace(_ record: PetPairingRecord, account: String) throws
}

struct PetPairingKeychain: PetPairingCredentialStore {
    private let service: String

    init(service: String = "invalid.example.DesktopPet.cloud-pairing") {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read(account: String) throws -> PetPairingRecord? {
        var fields = query(account)
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = PetKeychainAccess.withoutPrompt { SecItemCopyMatching(fields as CFDictionary, &result) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
        guard let data = result as? Data,
              let record = try? JSONDecoder().decode(PetPairingRecord.self, from: data) else {
            throw PetPairingError.damagedRecord
        }
        return record
    }

    func insert(_ record: PetPairingRecord, account: String) throws -> Bool {
        var fields = query(account)
        fields[kSecAttrLabel as String] = "雪糕云存档配对凭据"
        fields[kSecValueData as String] = try JSONEncoder().encode(record)
        let status = PetKeychainAccess.withoutPrompt { SecItemAdd(fields as CFDictionary, nil) }
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
        return true
    }

    func replace(_ record: PetPairingRecord, account: String) throws {
        let update = [kSecValueData as String: try JSONEncoder().encode(record)]
        let status = PetKeychainAccess.withoutPrompt { SecItemUpdate(query(account) as CFDictionary, update as CFDictionary) }
        guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
    }
}

enum PetPairingError: LocalizedError {
    case invalidInvitation, invitationRejected, deviceConflict, damagedRecord, busy

    var errorDescription: String? {
        switch self {
        case .invalidInvitation: return "请粘贴完整的 43 位云存档邀请码。"
        case .invitationRejected: return "邀请码无效或已过期，请输入管理员新签发的邀请码。"
        case .deviceConflict: return "这个设备标识或凭据已有其他绑定，请联系管理员核对设备档案。"
        case .damagedRecord: return "钥匙串中的云存档配对记录无效，请核对原设备记录。"
        case .busy: return "正在连接云存档，请稍候。"
        }
    }
}

final class PetCloudPairing {
    private let baseURL: URL?
    private let autoPairCode: String?
    private let defaults: UserDefaults
    private let credentials: PetPairingCredentialStore
    private let session: URLSession
    private var inFlight = false

    convenience init(bundle: Bundle = .main, defaults: UserDefaults = .standard,
                     credentials: PetPairingCredentialStore = PetPairingKeychain(),
                     session: URLSession = PetSyncSessionDelegate.makeSession()) {
        // Rehearsals can be copied from a configured app before being re-signed.
        let release = bundle.bundleIdentifier == "invalid.example.DesktopPet"
        let endpoint = bundle.object(forInfoDictionaryKey: "DesktopPetAPIBaseURL") as? String
        let code = bundle.object(forInfoDictionaryKey: "DesktopPetAutoPairCode") as? String
        self.init(baseURL: release ? endpoint.flatMap(URL.init(string:)) : nil,
                  autoPairCode: release ? code : nil, defaults: defaults, credentials: credentials, session: session)
    }

    init(baseURL: URL?, autoPairCode: String? = nil, defaults: UserDefaults = .standard,
         credentials: PetPairingCredentialStore = PetPairingKeychain(),
         session: URLSession = PetSyncSessionDelegate.makeSession()) {
        self.baseURL = baseURL
        self.autoPairCode = autoPairCode.flatMap { Self.validSecret($0) ? $0 : nil }
        self.defaults = defaults
        self.credentials = credentials
        self.session = session
    }

    var hasAutomaticRegistration: Bool {
        autoPairCode != nil && baseURL.map(PetSyncConfiguration.isValidEndpoint) == true
    }

    var isPaused: Bool {
        get { (defaults.object(forKey: "DesktopPetCloudSyncEnabled") as? Bool) == false }
        set { defaults.set(!newValue, forKey: "DesktopPetCloudSyncEnabled") }
    }

    private static func validSecret(_ value: String) -> Bool {
        let bytes = value.utf8
        return bytes.count == 43 && bytes.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func newToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw PetSyncError.keychain(status) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func record(account: String, invitation: String?) throws -> PetPairingRecord? {
        var saved = try credentials.read(account: account)
        if saved == nil {
            guard invitation != nil || autoPairCode != nil else { return nil }
            let pending = PetPairingRecord(token: try Self.newToken(), invitation: invitation, paired: false)
            if try credentials.insert(pending, account: account) { return pending }
            saved = try credentials.read(account: account)
        }
        guard let saved, Self.validSecret(saved.token),
              saved.invitation.map(Self.validSecret) != false,
              !saved.paired || saved.invitation == nil else { throw PetPairingError.damagedRecord }
        if !saved.paired, let invitation, invitation != saved.invitation {
            let updated = PetPairingRecord(token: saved.token, invitation: invitation, paired: false)
            try credentials.replace(updated, account: account)
            return updated
        }
        return saved
    }

    func connect(deviceId: String, invitation: String? = nil,
                 completion: @escaping (Result<PetSyncConfiguration?, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isPaused else { completion(.success(nil)); return }
        guard !inFlight else { completion(.failure(PetPairingError.busy)); return }
        do {
            guard let id = UUID(uuidString: deviceId) else { throw PetSyncError.invalidIdentity }
            guard let baseURL, PetSyncConfiguration.isValidEndpoint(baseURL) else { throw PetSyncError.invalidConfiguration }
            let account = baseURL.absoluteString + "|" + id.uuidString.lowercased()
            let code = invitation?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let code, !Self.validSecret(code) { throw PetPairingError.invalidInvitation }
            guard let saved = try record(account: account, invitation: code) else { completion(.success(nil)); return }
            let config = try PetSyncConfiguration(baseURL: baseURL, token: saved.token)
            if saved.paired { completion(.success(config)); return }
            guard saved.invitation != nil || autoPairCode != nil else { throw PetPairingError.invitationRejected }
            var request = URLRequest(url: baseURL.appendingPathComponent("api/pet/pair"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(saved.token, forHTTPHeaderField: "X-Pet-Token")
            request.httpBody = try JSONEncoder().encode(PairRequest(deviceId: id.uuidString.lowercased(),
                inviteCode: saved.invitation, autoPairCode: saved.invitation == nil ? autoPairCode : nil))
            inFlight = true
            session.dataTask(with: request) { data, response, error in
                DispatchQueue.main.async {
                    self.inFlight = false
                    do {
                        if let error { throw error }
                        guard let response = response as? HTTPURLResponse else { throw PetSyncError.invalidResponse }
                        switch response.statusCode {
                        case 200, 201:
                            guard let data, let reply = try? JSONDecoder().decode(PairReply.self, from: data),
                                  reply.paired, reply.deviceId == id else { throw PetSyncError.invalidResponse }
                            try self.credentials.replace(PetPairingRecord(token: saved.token, invitation: nil, paired: true),
                                                         account: account)
                            completion(.success(config))
                        case 403, 409:
                            // Stop automatic retries of a definitively rejected invitation.
                            // A fresh invitation will reuse the already persisted device token.
                            if saved.invitation != nil {
                                try self.credentials.replace(PetPairingRecord(token: saved.token, invitation: nil, paired: false),
                                                             account: account)
                            }
                            if response.statusCode == 409 { throw PetPairingError.deviceConflict }
                            if saved.invitation != nil { throw PetPairingError.invitationRejected }
                            throw PetSyncError.http(response.statusCode)
                        default: throw PetSyncError.http(response.statusCode)
                        }
                    } catch { completion(.failure(error)) }
                }
            }.resume()
        } catch { completion(.failure(error)) }
    }

    private struct PairRequest: Encodable {
        let deviceId: String
        let inviteCode: String?
        let autoPairCode: String?
        let enableCloudSave = true
    }

    private struct PairReply: Decodable {
        let deviceId: UUID
        let paired: Bool
    }
}
