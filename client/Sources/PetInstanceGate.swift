import Darwin
import Foundation

/// A single live owner per lock file. A second launch appends a byte to request
/// a reveal, including launches that arrive before the owner's run loop starts.
final class PetInstanceGate {
    private let changes: DispatchSourceFileSystemObject

    static func acquire(at url: URL, onReopen: @escaping () -> Void) throws -> PetInstanceGate? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError() }
        do {
            // Read before election so requests made as we become owner are observed.
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw posixError() }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK else { throw posixError() }
                var request: UInt8 = 1
                guard write(fd, &request, 1) == 1 else { throw posixError() }
                // If the owner quit during handoff, take its place.
                if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                    guard errno == EWOULDBLOCK else { throw posixError() }
                    close(fd)
                    return nil
                }
            }
            return PetInstanceGate(fd: fd, initialSize: info.st_size, onReopen: onReopen)
        } catch {
            close(fd)
            throw error
        }
    }

    private init(fd: Int32, initialSize: off_t, onReopen: @escaping () -> Void) {
        changes = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
        var seen = initialSize
        let receive: () -> Void = {
            var info = stat()
            if fstat(fd, &info) == 0 && info.st_size != seen {
                seen = info.st_size
                onReopen()
            }
        }
        changes.setRegistrationHandler(handler: receive)
        changes.setEventHandler(handler: receive)
        changes.setCancelHandler { close(fd) }
        changes.resume()
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    deinit { changes.cancel() }
}
