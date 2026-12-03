import Foundation
import CoreGraphics

/// Actions describe intent independently of the displayed growth stage. Unlocks
/// always come from historical real progress; appearance selects footage only.
enum PetAction: String, CaseIterable {
    case idle, walk, pet, lift, feed, water, play, chase, sleep, wake, affection
    case memories, wardrobe, chat

    var title: String {
        switch self {
        case .idle: return "休息一下"
        case .walk: return "散步"
        case .pet: return "摸摸头"
        case .lift: return "抱起来"
        case .feed: return "喂猫粮"
        case .water: return "添水"
        case .play: return "玩小球"
        case .chase: return "逗猫"
        case .sleep: return "回窝睡觉"
        case .wake: return "叫醒"
        case .affection: return "撒娇"
        case .memories: return "回忆小屋"
        case .wardrobe: return "衣柜与礼物"
        case .chat: return "聊聊天"
        }
    }

    var requiredLevel: Int {
        switch self {
        case .idle, .walk, .pet, .lift, .sleep, .wake: return 0
        case .feed, .water: return 1
        case .play, .chase: return 2
        case .memories: return 3
        case .affection: return 4
        case .wardrobe: return 5
        case .chat: return 7
        }
    }

    func shotID(for stage: GrowthStage) -> String? {
        let index: Int
        switch stage {
        case .kitten: index = 0
        case .youth: index = 1
        case .adult: index = 2
        }
        switch self {
        case .idle: return ["S03", "S11", "S20"][index]
        case .walk, .chase: return ["S04", "S12", "S21"][index]
        case .pet: return ["S05", "S13", "S22"][index]
        case .lift: return ["S06", "S14", "S23"][index]
        case .feed: return ["S07", "S15", "S24"][index]
        case .water: return ["S08", "S16", "S25"][index]
        case .sleep, .wake: return ["S09", "S17", "S26"][index]
        case .play: return ["S10", "S18", "S27"][index]
        // No kitten roll footage exists. Its unlocked affectionate response is
        // the same kitten's head nuzzle, never a change of age or a relock.
        case .affection: return ["S05", "S19", "S28"][index]
        case .memories, .wardrobe, .chat: return nil
        }
    }

    func isUnlocked(in lifecycle: PetLifecycleState) -> Bool {
        lifecycle.adoption == .adopted && lifecycle.highestUnlockedLevel >= requiredLevel
    }

    var careInteraction: PetCareInteraction? {
        switch self {
        case .pet: return .petHead
        case .feed: return .feed
        case .water: return .water
        case .play: return .playBall
        case .chase: return .playCursor
        case .affection: return .rollCute
        default: return nil
        }
    }
}

/// A nap owns the animation from entering the bed through the last wake frame.
struct PetBehaviorState {
    private(set) var action: PetAction = .idle

    @discardableResult
    mutating func request(_ requested: PetAction, lifecycle: PetLifecycleState) -> Bool {
        guard requested.isUnlocked(in: lifecycle), requested != action else { return false }
        if action == .lift && requested != .idle { return false }
        if action == .sleep && requested != .wake { return false }
        if action == .wake { return false }
        if requested == .wake && action != .sleep { return false }
        action = requested
        return true
    }

    /// Supplying the completed action protects against callbacks from an action
    /// that was interrupted by a newer one. complete() is an explicit cancel.
    mutating func complete(_ expectedAction: PetAction? = nil) {
        guard expectedAction == nil || expectedAction == action else { return }
        action = .idle
    }

    static func bubblesAllowed(_ lifecycle: PetLifecycleState) -> Bool {
        lifecycle.adoption == .adopted && lifecycle.highestUnlockedLevel >= 6
    }

    static func levelUpMessage(from previousScore: Int, previousUnlock: Int,
                               to state: PetLifecycleState) -> String? {
        let level = state.currentLevel
        guard level > PetLifecycleState.level(for: previousScore) else { return nil }
        let title = "Lv.\(level) \(PetLifecycleState.levelTitles[level])"
        if level <= previousUnlock { return "又升到 \(title) 啦～" }

        let adultUnlock = "可以通过抽奖给咪换好玩玩具和好吃零食啦～"
        let unlock: String
        switch level {
        case 1: unlock = "可以喂咪吃饭、给咪添水啦～"
        case 2: unlock = "可以陪咪玩球、追光标啦～"
        case 3: unlock = "回忆小屋入口解锁啦～"
        case 4: unlock = "可以看咪翻肚皮撒娇啦～"
        case 5: unlock = adultUnlock
        case 6: unlock = "咪会主动找人说说话啦～"
        case 7: unlock = "满级啦，咪们的专属对话入口解锁啦～"
        default: return nil
        }
        var message = "升到 \(title) 啦，\(unlock)"
        // An explicit score adjustment can cross adulthood and land past Lv.5.
        if previousUnlock < 5 && level > 5 { message += adultUnlock }
        return message
    }
}

struct PetSleepTapSequence {
    private var lastTap: TimeInterval?
    private var count = 0

    mutating func acceptTap(at timestamp: TimeInterval) -> Bool {
        guard timestamp.isFinite else { self = Self(); return false }
        if let lastTap, (0...1).contains(timestamp - lastTap) {
            count += 1
        } else {
            count = 1
        }
        lastTap = timestamp
        guard count == 10 else { return false }
        self = Self()
        return true
    }
}

/// The controller feeds enabled, monotonic time. Hovering and autonomous walks
/// are intentionally absent from the interaction reset path.
struct PetNapSchedule {
    static let idleRange: ClosedRange<TimeInterval> = 300...600
    static let napRange: ClosedRange<TimeInterval> = 600...1200
    private let idleDurationProvider: () -> TimeInterval
    private var idleDuration: TimeInterval
    private(set) var awakeIdleSeconds: TimeInterval = 0
    private var napSeconds: TimeInterval = 0
    private var napDuration: TimeInterval?
    var shouldFallAsleep: Bool { napDuration == nil && awakeIdleSeconds >= idleDuration }
    var shouldWake: Bool { napDuration.map { napSeconds >= $0 } ?? false }

    init(idleDurationProvider: @escaping () -> TimeInterval = { Double.random(in: PetNapSchedule.idleRange) }) {
        self.idleDurationProvider = idleDurationProvider
        idleDuration = Self.bounded(idleDurationProvider(), within: Self.idleRange)
    }

    private static func bounded(_ duration: TimeInterval, within range: ClosedRange<TimeInterval>) -> TimeInterval {
        duration.isFinite ? min(range.upperBound, max(range.lowerBound, duration)) : range.lowerBound
    }

    mutating func recordInteraction() {
        guard napDuration == nil else { return }
        awakeIdleSeconds = 0
        idleDuration = Self.bounded(idleDurationProvider(), within: Self.idleRange)
    }

    mutating func advanceAwake(by seconds: TimeInterval) {
        guard napDuration == nil, seconds.isFinite, seconds > 0 else { return }
        awakeIdleSeconds = min(idleDuration, awakeIdleSeconds + seconds)
    }

    mutating func beginNap(duration: TimeInterval) {
        napSeconds = 0
        napDuration = Self.bounded(duration, within: Self.napRange)
    }

    mutating func advanceNap(by seconds: TimeInterval) {
        guard let napDuration, seconds.isFinite, seconds > 0 else { return }
        napSeconds = min(napDuration, napSeconds + seconds)
    }

    mutating func finishNap() {
        napSeconds = 0
        napDuration = nil
        recordInteraction()
    }
}

enum PetMovement {
    /// Use remaining horizontal distance in points, not the much smaller per-frame movement.
    static func chaseMirrored(dx: CGFloat, currentlyMirrored: Bool) -> Bool {
        guard abs(dx) >= 4 else { return currentlyMirrored }
        return dx > 0
    }

    /// Move the frame origin toward a requested origin, without overshoot or a
    /// post-sleep jump. The controller chooses targets on the current display.
    static func step(from frame: CGRect, to target: CGPoint, speed: CGFloat,
                     delta: TimeInterval, screens: [CGRect]) -> CGRect {
        guard valid(frame) else { return .zero }
        let usableScreens = screens.filter { valid($0) && $0.width > 0 && $0.height > 0 }
        let current = WindowPlacement.constrained(frame, to: usableScreens)
        guard target.x.isFinite, target.y.isFinite, speed.isFinite, speed > 0,
              delta.isFinite, delta > 0 else { return current }
        let desired = WindowPlacement.constrained(CGRect(origin: target, size: frame.size),
            to: usableScreens, preferredPoint: CGPoint(x: current.midX, y: current.midY))
        let dx = desired.minX - current.minX, dy = desired.minY - current.minY
        let distance = hypot(dx, dy)
        let maximumDistance = speed * CGFloat(min(delta, 0.1))
        guard distance.isFinite, maximumDistance.isFinite, distance > 0 else { return current }
        let fraction = min(1, maximumDistance / distance)
        let moved = CGRect(x: current.minX + dx * fraction, y: current.minY + dy * fraction,
                           width: frame.width, height: frame.height)
        return WindowPlacement.constrained(moved, to: usableScreens,
            preferredPoint: CGPoint(x: current.midX, y: current.midY))
    }

    private static func valid(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite &&
        rect.size.height.isFinite && rect.width >= 0 && rect.height >= 0
    }
}
