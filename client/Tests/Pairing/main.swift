import Foundation

private var checks = 0
private func check(_ result: @autoclosure () -> Bool, _ message: String) {
    precondition(result(), message)
    checks += 1
}

private final class Credentials: PetPairingCredentialStore {
    var records: [String: PetPairingRecord] = [:]
    var offline = false
    var failConfirmation = false

    func read(account: String) throws -> PetPairingRecord? {
        if offline { throw PetSyncError.keychain(-1) }
        return records[account]
    }

    func insert(_ record: PetPairingRecord, account: String) throws -> Bool {
        guard records[account] == nil else { return false }
        records[account] = record
        return true
    }

    func replace(_ record: PetPairingRecord, account: String) throws {
        if record.paired && failConfirmation { throw PetSyncError.keychain(-1) }
        records[account] = record
    }
}

private final class PairService: URLProtocol {
    enum Reply {
        case offline
        case response(Int, UUID, Bool)
    }

    static var requests: [URLRequest] = []
    static var replies: [Reply] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        guard !Self.replies.isEmpty else { preconditionFailure("unexpected invitation request") }
        switch Self.replies.removeFirst() {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        case let .response(status, id, paired):
            let result = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            let body = try! JSONSerialization.data(withJSONObject: ["paired": paired, "deviceId": id.uuidString])
            client?.urlProtocol(self, didReceive: result, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

private let endpoint = URL(string: "https://cloud.invalid")!
private let options = URLSessionConfiguration.ephemeral
options.protocolClasses = [PairService.self]
private let session = URLSession(configuration: options)
private let keychain = Credentials()
private func makeClient(_ url: URL = endpoint) -> PetCloudPairing {
    PetCloudPairing(baseURL: url, credentials: keychain, session: session)
}
private let first = UUID()
private let second = UUID()
private let invitation = String(repeating: "a", count: 43)
private let renewed = String(repeating: "B", count: 43)

private func connect(_ client: PetCloudPairing, id: UUID = first,
                     invitation: String? = nil) -> Result<PetSyncConfiguration?, Error> {
    var result: Result<PetSyncConfiguration?, Error>?
    client.connect(deviceId: id.uuidString, invitation: invitation) {
        check(Thread.isMainThread, "pairing callbacks use the main thread")
        result = $0
    }
    let deadline = Date().addingTimeInterval(3)
    while result == nil && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    guard let result else { preconditionFailure("pairing did not finish") }
    return result
}

private func failed(_ result: Result<PetSyncConfiguration?, Error>) -> Bool {
    if case .failure = result { return true }
    return false
}

private func requestBody(_ request: URLRequest) -> [String: Any] {
    if let body = request.httpBody {
        return try! JSONSerialization.jsonObject(with: body) as! [String: Any]
    }
    let stream = request.httpBodyStream!
    stream.open()
    defer { stream.close() }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
    while true {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(contentsOf: buffer.prefix(read))
    }
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

let local = try connect(makeClient()).get()
check(local == nil && keychain.records.isEmpty && PairService.requests.isEmpty, "no invitation leaves a fresh device offline")
check(failed(connect(makeClient(), invitation: "")), "blank invitation rejected")
check(failed(connect(makeClient(), invitation: String(repeating: "é", count: 43))), "invitation accepts only URL-safe ASCII")
check(failed(connect(makeClient(URL(string: "http://cloud.invalid")!), invitation: invitation)), "cleartext endpoint rejected")
keychain.offline = true
check(failed(connect(makeClient(), invitation: invitation)), "locked keychain prevents pairing")
check(keychain.records.isEmpty && PairService.requests.isEmpty, "validation failures generate neither bindings nor network traffic")
keychain.offline = false

PairService.replies = [.offline]
check(failed(connect(makeClient(), invitation: "  " + invitation + "\n")), "lost response leaves invitation pending")
let a = PairService.requests[0]
let token = a.value(forHTTPHeaderField: "X-Pet-Token")!
let payload = requestBody(a)
check(a.httpMethod == "POST" && a.url?.absoluteString == "https://cloud.invalid/api/pet/pair", "pair uses the expected HTTPS route")
check(token.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil, "local token uses the accepted 32-byte encoding")
check(payload["inviteCode"] as? String == invitation && payload["enableCloudSave"] as? Bool == true &&
      payload["deviceId"] as? String == first.uuidString.lowercased(), "request includes consent, cleaned invitation and saved ID")
check(keychain.records.values.first == PetPairingRecord(token: token, invitation: invitation, paired: false),
      "pending token and invitation survive transport failure")
PairService.replies = [.response(200, second, true), .response(200, first, false)]
check(failed(connect(makeClient())), "a different device's response cannot activate the account")
check(failed(connect(makeClient())), "a response without paired=true cannot activate the account")
keychain.failConfirmation = true
PairService.replies = [.response(200, first, true)]
check(failed(connect(makeClient())), "local write failure keeps the request recoverable")
check(keychain.records.values.first?.invitation == invitation, "an uncommitted confirmation can be retried")
keychain.failConfirmation = false
PairService.replies = [.response(200, first, true)]
let paired = try connect(makeClient()).get()
check(paired?.baseURL == endpoint, "reopening after a lost response reuses the server binding")
check(PairService.requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Pet-Token") == token },
      "all retries retain the same device credential")
check(keychain.records.values.first == PetPairingRecord(token: token, invitation: nil, paired: true),
      "successful binding erases the invitation from the keychain")
let requests = PairService.requests.count
let reopened = try connect(makeClient()).get()
let other = try connect(makeClient(), id: second).get()
let anotherEndpoint = try connect(makeClient(URL(string: "https://different.invalid")!)).get()
check(reopened != nil && other == nil && anotherEndpoint == nil && PairService.requests.count == requests,
      "restored binding is scoped to its device and endpoint")

PairService.replies = [.response(403, second, false)]
check(failed(connect(makeClient(), id: second, invitation: invitation)), "definitively rejected invitation is reported")
let secondToken = PairService.requests.last!.value(forHTTPHeaderField: "X-Pet-Token")!
check(token != secondToken && keychain.records.count == 2, "a different device gets a separate token")
let oldCount = PairService.requests.count
check(failed(connect(makeClient(), id: second)) && PairService.requests.count == oldCount,
      "restarts do not repeatedly submit an expired invitation")
PairService.replies = [.response(201, second, true)]
let repaired = try connect(makeClient(), id: second, invitation: renewed).get()
check(repaired != nil && PairService.requests.last!.value(forHTTPHeaderField: "X-Pet-Token") == secondToken,
      "a fresh invitation reuses the persisted token and completes first pairing")
check(requestBody(PairService.requests.last!)["inviteCode"] as? String == renewed, "fresh invitation reaches the pairing endpoint")

// Exercise the same Info.plist loading path used by the installed application.
private let fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
private let suite = "PetPairingTests." + UUID().uuidString
private let prefs = UserDefaults(suiteName: suite)!
defer {
    prefs.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: fixtureRoot)
}
private let buildCode = String(repeating: "x", count: 43)
private let releaseID = "invalid.example.DesktopPet"
private func configured(_ id: String = releaseID, code: String = buildCode, base: URL = endpoint) throws -> PetCloudPairing {
    let app = fixtureRoot.appendingPathComponent(UUID().uuidString + ".app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
                "DesktopPetAPIBaseURL": base.absoluteString, "DesktopPetAutoPairCode": code]
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    return PetCloudPairing(bundle: Bundle(url: app)!, defaults: prefs, credentials: keychain, session: session)
}

let autoDevice = UUID(), peer = UUID()
let beforeAuto = PairService.requests.count
for id in [releaseID + ".status-smoke", releaseID + ".t28-desktop", releaseID + ".t29-rehearsal"] {
    let rehearsal = try configured(id)
    check(!rehearsal.hasAutomaticRegistration && failed(connect(rehearsal, id: autoDevice)), "copied release configuration stays isolated in " + id)
}
let invalidCode = try configured(code: "not-a-production-code")
let unconfigured = try connect(invalidCode, id: autoDevice).get()
check(!invalidCode.hasAutomaticRegistration && unconfigured == nil, "an incomplete release configuration leaves new devices local")
let insecure = try configured(base: URL(string: "http://cloud.invalid")!)
check(!insecure.hasAutomaticRegistration && failed(connect(insecure, id: autoDevice)), "embedded code never travels over HTTP")

let auto = try configured()
check(auto.hasAutomaticRegistration && !auto.isPaused, "fresh release enables automatic registration")
auto.isPaused = true
let paused = try configured()
let skipped = try connect(paused, id: autoDevice).get()
check(paused.isPaused && skipped == nil && keychain.records.count == 2 && PairService.requests.count == beforeAuto,
      "explicit pause survives relaunch and prevents all credential creation and requests")
paused.isPaused = false
PairService.replies = [.offline, .response(429, autoDevice, false), .response(200, autoDevice, true)]
check(failed(connect(auto, id: autoDevice)), "offline first launch leaves an automatic registration pending")
let autoRequest = PairService.requests.last!
let autoToken = autoRequest.value(forHTTPHeaderField: "X-Pet-Token")!
let autoBody = requestBody(autoRequest)
check(autoToken != buildCode && autoBody["autoPairCode"] as? String == buildCode && autoBody["inviteCode"] == nil,
      "request separates the installation code from a random per-device token and one-time invites")
check(keychain.records.values.contains(PetPairingRecord(token: autoToken, invitation: nil, paired: false)),
      "the pending automatic record persists just the device token")
let retryClient = try configured()
check(failed(connect(retryClient, id: autoDevice)), "a rate-limited automatic retry remains recoverable")
let recovered = try connect(configured(), id: autoDevice).get()
check(recovered != nil && PairService.requests.suffix(3).allSatisfy { $0.value(forHTTPHeaderField: "X-Pet-Token") == autoToken },
      "automatic retries after relaunch reuse the original token")
auto.isPaused = true
let countBeforeResume = PairService.requests.count
let pausedBinding = try connect(configured(), id: autoDevice).get()
check(pausedBinding == nil, "an already paired device also stays paused")
auto.isPaused = false
let resumedBinding = try connect(configured(), id: autoDevice).get()
let legacyBinding = try connect(configured(), id: first).get()
check(resumedBinding != nil && legacyBinding != nil && PairService.requests.count == countBeforeResume,
      "resume and upgrade reuse existing bindings without registering again")
PairService.replies = [.response(201, peer, true)]
let autoPeer = try connect(configured(), id: peer).get()
check(autoPeer != nil && PairService.requests.last!.value(forHTTPHeaderField: "X-Pet-Token") != autoToken &&
      requestBody(PairService.requests.last!)["autoPairCode"] as? String == buildCode, "two Macs share only the build code")
print("PASS: \(checks) local cloud pairing and credential persistence checks")
