import Foundation

/// Device-local selection shared by the iPhone Home screen and its paired Watch.
/// It is stored in the phone's existing atomic household snapshot, but CloudSync
/// deliberately does not publish it as household data.
struct PartyPlanningState: Codable, Equatable, Sendable {
    var size: PartySize = .small
    var minutes = 5
    var lightEffortOnly = false
    var mix = false
    var selectedTaskID: String?
    var selectedScope: TaskScope?
    var planToken = UUID().uuidString

    static func loadDefaults(_ defaults: UserDefaults = .standard) -> PartyPlanningState {
        let size = PartySize(rawValue: defaults.string(forKey: PartyLocalKeys.size) ?? "") ?? .small
        let storedMinutes = defaults.object(forKey: PartyLocalKeys.minutes) as? Int ?? size.defaultMinutes
        return PartyPlanningState(
            size: size,
            minutes: size.minutes.contains(storedMinutes) ? storedMinutes : size.defaultMinutes,
            lightEffortOnly: defaults.object(forKey: PartyLocalKeys.effort) as? Bool ?? false
        )
    }

    mutating func invalidatePlan() {
        planToken = UUID().uuidString
    }

    func persistDeviceDefaults(_ defaults: UserDefaults = .standard) {
        defaults.set(size.rawValue, forKey: PartyLocalKeys.size)
        defaults.set(minutes, forKey: PartyLocalKeys.minutes)
        defaults.set(lightEffortOnly, forKey: PartyLocalKeys.effort)
    }
}
