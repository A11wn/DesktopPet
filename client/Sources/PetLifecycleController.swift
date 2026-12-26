import AppKit

/// Connects durable adoption/growth state to the window. Network authorization
/// belongs to T23: only its authenticated response consumer may call the sync API.
final class PetLifecycleController {
    let store: PetLifecycleStore
    let desktop: DesktopPetController
    private(set) var behavior: PetBehaviorController?
    private let catalog: AnimationCatalog
    private let folder: URL
    private var careTimer: Timer?
    private var clockObservers: [NSObjectProtocol] = []
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    var state: PetLifecycleState { store.state }

    init(store: PetLifecycleStore, catalog: AnimationCatalog, folder: URL,
         preferences: UserDefaults?, invisible: Bool = false) throws {
        self.store = store
        self.catalog = catalog
        self.folder = folder
        try store.migrateIfNeeded()
        try store.transaction { _ = $0.settleCare(at: Date(), calendar: .current) }
        let id = Self.shotID(for: store.state)
        guard let shot = catalog.shots.first(where: { $0.id == id }) else { throw CocoaError(.fileReadCorruptFile) }
        desktop = DesktopPetController(shot: shot, url: folder.appendingPathComponent(shot.file),
            preferences: preferences, prominentlyPlaced: store.state.adoption != .adopted,
            initiallyPinned: store.state.adoption != .adopted, invisible: invisible)
        desktop.video.onClick = { [weak self] point, timestamp in
            self?.handleClick(at: point, timestamp: timestamp)
        }
        desktop.video.onPlaybackError = { [weak self] message in self?.onError?(message) }
        // An interrupted opening is replayed once, and never skips the kitten introduction.
        if state.adoption == .opening { presentCurrentState(force: true) }
        updateInteraction()
        behavior = PetBehaviorController(lifecycle: self, catalog: catalog, folder: folder, invisible: invisible)
        // Civil-time settlement also runs while the pet is hidden or paused.
        let firstMinute = Calendar.current.dateInterval(of: .minute, for: Date())?.end ?? Date().addingTimeInterval(60)
        let timer = Timer(fire: firstMinute, interval: 60, repeats: true) { [weak self] _ in self?.checkpoint() }
        RunLoop.main.add(timer, forMode: .common)
        careTimer = timer
        for name in [NSNotification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.checkpoint()
            })
        }
    }

    private static func shotID(for state: PetLifecycleState) -> String {
        switch state.adoption {
        case .waiting: return "S01"
        case .opening: return "S02"
        case .adopted: return state.displayedStage.idleShotID
        }
    }

    func handleClick(at point: CGPoint, timestamp: TimeInterval? = nil) {
        do {
            switch state.adoption {
            case .waiting:
                if try store.transaction({ $0.beginAdoption() }) { presentCurrentState(force: true) }
            case .opening: break
            case .adopted:
                guard desktop.canReceivePointerInput, let behavior else { return }
                behavior.handleBodyClick(onHead: desktop.video.isHead(at: point), timestamp: timestamp)
            }
            updateInteraction()
            onChange?()
        } catch { onError?(error.localizedDescription) }
    }

    /// Apply an explicit score adjustment through the same reward ledger as care.
    func updateIntimacy(_ value: Int) throws {
        let previousScore = state.intimacy
        let previousUnlock = state.highestUnlockedLevel
        if try store.transaction({ $0.updateIntimacy(value) }) {
            behavior?.refreshLifecycle()
            behavior?.showLevelUp(from: previousScore, previousUnlock: previousUnlock)
            onChange?()
        }
    }

    /// Local application boundary, not an authentication mechanism. There is no
    /// URL scheme, menu, CLI, or client write endpoint for administrator settings.
    func applySynchronizedAppearance(_ mode: AppearanceMode, revision: Int) throws {
        if try store.transaction({ $0.applySynchronizedAppearance(mode, revision: revision) }) {
            behavior?.refreshLifecycle()
            onChange?()
        }
    }

    func refreshAfterInheritance() {
        let wasCarrier = desktop.currentShot.id == "S01" || desktop.currentShot.id == "S02"
        behavior?.resetAfterInheritance()
        if wasCarrier || state.adoption != .adopted { desktop.setPinned(state.adoption != .adopted) }
        presentCurrentState(force: true)
        checkpoint()
        onChange?()
    }

    private func completeOpening() {
        do {
            guard try store.transaction({ $0.completeAdoption() }) else { return }
            presentCurrentState(force: true)
            desktop.setPinned(false)
            behavior?.refreshLifecycle()
            onChange?()
        } catch { onError?(error.localizedDescription) }
    }

    /// Commit the event, allowance, reward, score and any preceding midnight
    /// settlement together. Only the actual interaction gain reaches the UI.
    @discardableResult
    func recordInteraction(_ interaction: PetCareInteraction) throws -> Int {
        let now = Date()
        var awarded = 0
        if try store.transaction({
            awarded = $0.recordInteraction(interaction, at: now, calendar: .current)
        }) {
            behavior?.refreshLifecycle()
            updateInteraction()
            onChange?()
        }
        return awarded
    }

    func checkpoint() {
        do {
            if try store.transaction({ _ = $0.settleCare() }) {
                behavior?.refreshLifecycle()
                onChange?()
            }
        } catch { onError?(error.localizedDescription) }
    }

    func stop() {
        careTimer?.invalidate()
        careTimer = nil
        clockObservers.forEach { NotificationCenter.default.removeObserver($0) }
        clockObservers.removeAll()
        checkpoint()
        behavior?.stop()
        desktop.stop()
    }

    private func presentCurrentState(force: Bool = false) {
        let id = Self.shotID(for: state)
        guard force || desktop.currentShot.id != id else { updateInteraction(); return }
        guard let shot = catalog.shots.first(where: { $0.id == id }) else {
            onError?("缺少雪糕动画 \(id)，请重新构建应用。")
            return
        }
        let opening = state.adoption == .opening
        desktop.present(shot: shot, url: folder.appendingPathComponent(shot.file), loops: !opening,
                        onCompletion: opening ? { [weak self] in self?.completeOpening() } : nil)
        updateInteraction()
    }

    func updateInteraction() {
        let napping = behavior?.inNapCycle == true
        desktop.video.allowsDragging = state.adoption == .adopted && !napping
        switch state.adoption {
        case .waiting: desktop.video.setAccessibilityLabel("雪糕的猫包，点击接她回家")
        case .opening: desktop.video.setAccessibilityLabel("雪糕正在走出猫包")
        case .adopted:
            if napping {
                switch behavior?.sleepPhase {
                case "entering": desktop.video.setAccessibilityLabel("雪糕正在入窝")
                case "sleeping": desktop.video.setAccessibilityLabel("雪糕在打盹，点一下叫醒她")
                default: desktop.video.setAccessibilityLabel("雪糕正在醒来")
                }
            } else {
                desktop.video.setAccessibilityLabel(state.intimacy == 0 ? "雪糕，摸摸头认识一下，也可以按住拖动" : "雪糕，可以按住拖动")
            }
        }
    }
}
