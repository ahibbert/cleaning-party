import Foundation

/// In-the-moment capacity, chosen on Home and remembered like the other
/// planning controls. Not a profile or an assessment.
enum CapacityMode: String, Codable, CaseIterable, Sendable {
    case any, light, seated, lowDecisions
    var title: String {
        switch self {
        case .any: return "Any"
        case .light: return "Light"
        case .seated: return "Seated"
        case .lowDecisions: return "Low decisions"
        }
    }
}

enum PartyReturnState: Equatable, Sendable {
    case normal
    case welcomeBack
}

/// Device-local selection shared by the iPhone Home screen and its paired Watch.
/// It is stored in the phone's existing atomic household snapshot, but CloudSync
/// deliberately does not publish it as household data.
struct PartyPlanningState: Codable, Equatable, Sendable {
    var size: PartySize = .small
    var minutes = 5
    var lightEffortOnly = false
    // The capacity choice. Optional so every pre-1.2.0 snapshot decodes;
    // when absent it is derived from the legacy lightEffortOnly flag.
    var capacityRaw: String? = nil
    var mix = false
    var selectedTaskID: String?
    var selectedScope: TaskScope?
    var planToken = UUID().uuidString

    var capacityMode: CapacityMode {
        get { capacityRaw.flatMap(CapacityMode.init(rawValue:)) ?? (lightEffortOnly ? .light : .any) }
        set { capacityRaw = newValue.rawValue; lightEffortOnly = newValue == .light }
    }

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
