import AppKit
import CryptoKit
import Foundation
import Sparkle

// A check for update information reads the feed without installing an update.
final class FeedProbe: NSObject, SPUUpdaterDelegate {
    let url: String
    var signingStatus: Int?
    var outcome: String?

    init(url: String) { self.url = url }

    func feedURLString(for updater: SPUUpdater) -> String? { url }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        signingStatus = appcast.signingValidationStatus.rawValue
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        outcome = "offered \(item.versionString) \(item.displayVersionString)"
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        outcome = "no-update"
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        if outcome == nil {
            let detail = error as NSError
            outcome = "error \(detail.domain) \(detail.code)"
        }
    }
}

func probe(_ bundle: Bundle, feed: String) throws {
    let observer = FeedProbe(url: feed)
    let driver = SPUStandardUserDriver(hostBundle: bundle, delegate: nil)
    let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: observer)
    try updater.start()
    updater.checkForUpdateInformation()
    let deadline = Date(timeIntervalSinceNow: 40)
    withExtendedLifetime((observer, driver, updater)) {
        while observer.outcome == nil && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }
    print("feed-status \(observer.signingStatus ?? -1) \(observer.outcome ?? "timeout")")
}

enum CheckError: Error { case arguments, invalidSignature, acceptedAlteredArchive }
let args = CommandLine.arguments
switch args.dropFirst().first {
case "archive":
    guard args.count == 5, let key = Data(base64Encoded: args[3]),
          let signature = Data(base64Encoded: args[4]) else { throw CheckError.arguments }
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    var data = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    guard !data.isEmpty, publicKey.isValidSignature(signature, for: data) else { throw CheckError.invalidSignature }
    data[0] ^= 1
    guard !publicKey.isValidSignature(signature, for: data) else { throw CheckError.acceptedAlteredArchive }
    print("archive-verified tampered-archive-rejected")
case "probe":
    guard args.count == 4, let host = Bundle(path: args[2]) else { throw CheckError.arguments }
    try probe(host, feed: args[3])
default:
    throw CheckError.arguments
}
