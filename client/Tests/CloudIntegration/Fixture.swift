import Foundation

typealias JSON = [String: Any]

private let pipeLock = NSLock()

/// The parent process runs Flask's actual routes on a temporary SQLite database.
func fixture(_ command: JSON) -> JSON {
    pipeLock.lock()
    defer { pipeLock.unlock() }
    let line = try! JSONSerialization.data(withJSONObject: command)
    FileHandle.standardOutput.write(line + Data([10]))
    guard let input = readLine(), let reply = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? JSON else {
        fatalError("Local Flask fixture disconnected")
    }
    return reply
}

final class LocalFlask: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            guard let url = request.url, url.host == "api.w09.test" else { throw URLError(.badURL) }
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    if count < 0 { throw URLError(.cannotDecodeContentData) }
                    if count == 0 { break }
                    data.append(contentsOf: bytes.prefix(count))
                }
            }
            let body: Any = data.isEmpty ? NSNull() : try JSONSerialization.jsonObject(with: data)
            let path = url.query.map { url.path + "?" + $0 } ?? url.path
            let result = fixture(["op": "device", "method": request.httpMethod!, "path": path,
                                  "body": body, "headers": request.allHTTPHeaderFields ?? [:]])
            if result["interrupted"] as? Bool == true { throw URLError(.networkConnectionLost) }
            let response = HTTPURLResponse(url: url, statusCode: result["status"] as! Int, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: result["body"]!))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

final class TestCredentials: PetPairingCredentialStore {
    private var records: [String: PetPairingRecord] = [:]
    var pairedToken: String {
        precondition(records.count == 1 && records.values.first!.paired)
        return records.values.first!.token
    }
    func read(account: String) throws -> PetPairingRecord? { records[account] }
    func insert(_ record: PetPairingRecord, account: String) throws -> Bool {
        guard records[account] == nil else { return false }
        records[account] = record
        return true
    }
    func replace(_ record: PetPairingRecord, account: String) throws { records[account] = record }
}

func waitFor<T>(_ start: (@escaping (T) -> Void) -> Void) -> T {
    var result: [T] = []
    start { result.append($0) }
    let deadline = Date().addingTimeInterval(15)
    while result.isEmpty && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    guard let completed = result.first else { fatalError("Swift request timed out") }
    return completed
}

func check(_ value: Bool, _ message: String) {
    guard value else { fatalError(message) }
    FileHandle.standardError.write(Data("PASS \(message)\n".utf8))
}

func admin(_ method: String, _ path: String, _ body: JSON = [:]) -> JSON {
    fixture(["op": "admin", "method": method, "path": "/api/admin/devices" + path, "body": body])
}
func fault(_ kind: String) { _ = fixture(["op": "fault", "kind": kind]) }
func inspect(_ id: String) -> JSON { fixture(["op": "inspect", "id": id]) }
func rows(_ id: String) -> JSON {
    let items = admin("GET", "")["devices"] as! [JSON]
    return items.first { $0["id"] as? String == id }!
}
func assertSync(_ api: PetSyncClient, succeeds: Bool, _ description: String) {
    let result = waitFor { complete in api.synchronize(mode: .desktop, completion: complete) }
    check(result == succeeds, description)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let session: URLSession = {
    let transport = URLSessionConfiguration.ephemeral
    transport.protocolClasses = [LocalFlask.self]
    return URLSession(configuration: transport)
}()
let endpoint = URL(string: "https://api.w09.test")!

func pairing(_ id: String, credentials: TestCredentials, loseReceipt: Bool, role: String = "preview") throws -> PetSyncConfiguration {
    func connect(_ invitation: String?) -> Result<PetSyncConfiguration?, Error> {
        let pair = PetCloudPairing(baseURL: endpoint, credentials: credentials, session: session)
        return withExtendedLifetime(pair) {
            waitFor { done in pair.connect(deviceId: id, invitation: invitation, completion: done) }
        }
    }
    let before = try connect(nil).get()
    check(before == nil, "unpaired device remains local before opt-in")
    let invite = fixture(["op": "invite", "role": role])["invite"] as! String
    if loseReceipt {
        fault("pair")
        switch connect(invite) {
        case .success: fatalError("pair response loss should be visible")
        case .failure: break
        }
        guard try connect(nil).get() != nil else { fatalError("interrupted pairing did not resume") }
    } else {
        guard try connect(invite).get() != nil else { fatalError("pair returned no configuration") }
    }
    check(inspect(id)["role"] as? String == role, "device has its own \(role) pairing")
    return try connect(nil).get()!
}

func client(_ id: String, _ conf: PetSyncConfiguration, _ store: PetLifecycleStore) -> PetSyncClient {
    let api = PetSyncClient(configuration: conf, deviceId: id, store: store, session: session)
    api.onAppearance = { mode, revision in try store.transaction { $0.applySynchronizedAppearance(mode, revision: revision) } }
    return api
}

func pendingGifts(_ api: PetSyncClient) throws -> [PetGift] {
    try waitFor { api.fetchPendingGifts(completion: $0) }.get()
}

func claim(_ gift: PetGift, with api: PetSyncClient) -> Result<Void, Error> {
    waitFor { api.claimGift(gift, completion: $0) }
}
