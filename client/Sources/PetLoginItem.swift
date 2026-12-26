import Foundation
import ServiceManagement

enum PetLoginStatus: Equatable {
    case off, on, requiresApproval, unavailable
}

/// Only the normal application constructs the system-backed instance.
/// The system is the source of truth: after first setup we never re-register
/// an item that the user turned off in System Settings.
final class PetLoginItem {
    private static let initialSetupKey = "PetLoginItemInitialSetupCompleted"
    private let preferences: UserDefaults
    private let readStatus: () -> PetLoginStatus
    private let register: () throws -> Void
    private let unregister: () throws -> Void
    private let showSettings: () -> Void
    private(set) var lastError: String?

    convenience init() {
        let service = SMAppService.mainApp
        self.init(preferences: .standard, readStatus: {
            switch service.status {
            case .notRegistered: return .off
            case .enabled: return .on
            case .requiresApproval: return .requiresApproval
            case .notFound: return .unavailable
            @unknown default: return .unavailable
            }
        }, register: { try service.register() }, unregister: { try service.unregister() },
        openSettings: { SMAppService.openSystemSettingsLoginItems() })
    }

    init(preferences: UserDefaults, readStatus: @escaping () -> PetLoginStatus,
         register: @escaping () throws -> Void, unregister: @escaping () throws -> Void,
         openSettings: @escaping () -> Void) {
        self.preferences = preferences
        self.readStatus = readStatus
        self.register = register
        self.unregister = unregister
        self.showSettings = openSettings
    }

    var status: PetLoginStatus { readStatus() }

    /// Upgrades and development builds preserve the user's current local
    /// settings. A fresh installation attempts the default once; if registration
    /// fails the menu offers an explicit retry instead of prompting each launch.
    func applyInitialDefault(preserveCurrentSetting: Bool) {
        guard !preferences.bool(forKey: Self.initialSetupKey) else { return }
        preferences.set(true, forKey: Self.initialSetupKey)
        guard !preserveCurrentSetting else { return }
        let current = status
        if current == .off || current == .unavailable { change(true, from: current) }
    }

    func setEnabled(_ enabled: Bool) {
        preferences.set(true, forKey: Self.initialSetupKey)
        change(enabled, from: status)
    }

    private func change(_ enabled: Bool, from current: PetLoginStatus) {
        lastError = nil
        do {
            if enabled {
                switch current {
                case .on: return
                case .requiresApproval: openSettings()
                case .off, .unavailable: try register()
                }
            } else if current == .on || current == .requiresApproval {
                try unregister()
            }
        } catch {
            // An approval requirement may surface via register() as an error
            // as well as via status. The menu has a specific action for it.
            if !enabled || status != .requiresApproval {
                lastError = "登录项设置未完成。\(error.localizedDescription)"
            }
        }
    }

    func openSettings() {
        lastError = nil
        showSettings()
    }

    static func isDevelopmentBuild(_ bundleURL: URL) -> Bool {
        let components = bundleURL.standardizedFileURL.pathComponents
        if components.contains(".build") || components.contains("DerivedData") { return true }
        return zip(components, components.dropFirst()).contains { $0 == "Build" && $1 == "Products" }
    }
}
