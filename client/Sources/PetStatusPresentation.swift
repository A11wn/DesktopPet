import Foundation

struct PetStatusQuickAction {
    let action: PetAction
    let title: String
    let symbolName: String
    let hint: String
    var enabled: Bool { hint.isEmpty }

    init(_ action: PetAction, title: String, symbol: String, state: PetLifecycleState,
         current: PetAction, isEnteringSleep: Bool, hidden: Bool, paused: Bool, playbackAvailable: Bool) {
        self.action = action
        self.title = title
        symbolName = symbol
        if state.adoption != .adopted { hint = "先打开桌面上的猫包" }
        else if isEnteringSleep { hint = "雪糕正在入窝" }
        else if current == .sleep { hint = "轻点桌面上的雪糕就能叫醒她" }
        else if current == .wake { hint = "雪糕正在伸懒腰" }
        else if !action.isUnlocked(in: state) { hint = "Lv.\(action.requiredLevel) 解锁" }
        else if hidden { hint = "先显示雪糕" }
        else if paused { hint = "先继续播放" }
        else if !playbackAvailable { hint = "等桌面恢复后再来" }
        else if current == .lift { hint = "先把雪糕放下来" }
        else if current == action { hint = "正在\(title)" }
        else { hint = "" }
    }
}

/// The menu reads this value. Opening it cannot settle care, send a greeting,
/// change the current action, or alter any growth/appearance settings.
struct PetStatusSnapshot {
    let adoption: AdoptionPhase
    let level: Int
    let maxUnlockedLevel: Int
    let intimacy: Int
    let levelText: String
    let affinityText: String
    let affinityProgress: Double
    let todayCounts: PetDailyCounts
    let stageText: String
    let activityText: String
    let bubble: String
    let quickActions: [PetStatusQuickAction]
    let pendingGiftCount: Int

    var symbolName: String { pendingGiftCount > 0 ? "gift.fill" : "pawprint.fill" }

    var toolTip: String {
        var parts = ["雪糕", activityText]
        if pendingGiftCount > 0 { parts.append("待拆礼盒 \(pendingGiftCount) 份") }
        return parts.joined(separator: " · ")
    }

    init(state: PetLifecycleState, action: PetAction = .idle, isEnteringSleep: Bool = false, hidden: Bool = false,
         paused: Bool = false, pendingGiftCount: Int = 0, playbackAvailable: Bool = true,
         at date: Date = Date(), calendar: Calendar = .current) {
        adoption = state.adoption
        level = state.currentLevel
        maxUnlockedLevel = state.highestUnlockedLevel
        intimacy = state.intimacy
        let thresholds = PetLifecycleState.levelThresholds
        let start = thresholds[level]
        let goal = thresholds[min(level + 1, thresholds.count - 1)]
        levelText = "Lv.\(level) \(PetLifecycleState.levelTitles[level])"
        affinityText = "\(intimacy) / \(goal)"
        affinityProgress = goal == start ? 1 : min(1, max(0, Double(intimacy - start) / Double(goal - start)))
        todayCounts = state.dailyCounts(at: date, calendar: calendar)
        stageText = adoption == .adopted ? state.displayedStage.title : ""
        self.pendingGiftCount = max(0, pendingGiftCount)

        if hidden { activityText = "已隐藏" }
        else if paused { activityText = "已暂停" }
        else if !playbackAvailable { activityText = "等待桌面恢复" }
        else if adoption == .waiting { activityText = "等待领养" }
        else if adoption == .opening { activityText = "正在出猫包" }
        else if isEnteringSleep { activityText = "正在入窝" }
        else { activityText = Self.activity(for: action) }

        if hidden { bubble = "想见咪时，点一下「显示雪糕」就好！" }
        else if paused || !playbackAvailable { bubble = "暂停啦，等人回来！" }
        else if adoption == .waiting { bubble = "轻轻点一下桌面上的猫包，接咪回家吧！" }
        else if adoption == .opening { bubble = "咪出来啦！" }
        else if isEnteringSleep { bubble = "咪先钻进窝里！" }
        else if action == .sleep { bubble = "呼噜……轻点桌面上的雪糕，就能叫醒她！" }
        else if action == .wake { bubble = "睡醒啦，伸个懒腰！" }
        else if state.intimacy == 0 { bubble = "摸一下咪，就当认识啦！" }
        else if pendingGiftCount > 0 { bubble = "有礼盒在等人呢！" }
        else { bubble = "咪在这儿！" }

        let choices: [(PetAction, String, String)] = [
            (.feed, "喂食", "fork.knife"), (.water, "添水", "drop.fill"), (.play, "玩球", "tennisball.fill")
        ]
        quickActions = choices.map {
            PetStatusQuickAction($0.0, title: $0.1, symbol: $0.2, state: state, current: action, isEnteringSleep: isEnteringSleep,
                                 hidden: hidden, paused: paused, playbackAvailable: playbackAvailable)
        }
    }

    private static func activity(for action: PetAction) -> String {
        switch action {
        case .idle: return "陪着你"
        case .walk: return "散步中"
        case .pet: return "享受摸头"
        case .lift: return "被抱起来啦"
        case .feed: return "吃饭中"
        case .water: return "喝水中"
        case .play: return "玩球中"
        case .chase: return "追光标中"
        case .sleep: return "睡觉中"
        case .wake: return "伸个懒腰"
        case .affection: return "撒娇中"
        case .memories, .wardrobe, .chat: return action.title
        }
    }
}
