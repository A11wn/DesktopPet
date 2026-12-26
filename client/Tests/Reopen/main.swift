import Foundation

let args = CommandLine.arguments
let lock = URL(fileURLWithPath: args[1])
let status = URL(fileURLWithPath: args[2])
func writeStatus(_ name: String, _ value: String) throws {
    try value.write(to: status.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

try writeStatus("ready", "")
let start = status.deletingLastPathComponent().appendingPathComponent("start")
while !FileManager.default.fileExists(atPath: start.path) { Thread.sleep(forTimeInterval: 0.01) }
var requests = 0
let owner = try PetInstanceGate.acquire(at: lock) {
    requests += 1
    try! writeStatus("requests", String(requests))
}
if let owner {
    try writeStatus("role", "owner")
    withExtendedLifetime(owner) { RunLoop.main.run() }
} else {
    try writeStatus("role", "forwarded")
}
