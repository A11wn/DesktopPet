import Foundation

struct AnimationCatalog: Decodable {
    struct Shot: Decodable {
        let id: String
        let file: String
        let name: String
        let stage: String
        let sha256: String
        let size: [Double]
        let foot: [Double]
        let scale: Double
        let geometryStatus: String
        let duration: Double
        var canvasSize: CGSize { CGSize(width: size[0] * scale, height: size[1] * scale) }
        var footOffset: CGPoint { CGPoint(x: foot[0] * scale, y: (size[1] - foot[1]) * scale) }
    }
    let version: String
    let shots: [Shot]

    static func load(from folder: URL) throws -> AnimationCatalog {
        let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: folder.appendingPathComponent("catalog.json")))
        guard catalog.shots.count == 28, Set(catalog.shots.map(\.id)).count == 28,
              catalog.shots.allSatisfy({ $0.size.count == 2 && $0.foot.count == 2 && $0.scale > 0 && $0.size.allSatisfy { $0 > 0 } && $0.file == $0.id + ".mov" && FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path) }) else {
            throw NSError(domain: "DesktopPet.Assets", code: 1, userInfo: [NSLocalizedDescriptionKey: "动画资源不完整，请重新构建雪糕。"])
        }
        return catalog
    }
}
