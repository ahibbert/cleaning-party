import Foundation

enum TaskEffort: String, Codable, CaseIterable {
    case unknown, lightPhysical, worksSeated, decisionMaking
    var title: String { switch self { case .unknown: "Not set"; case .lightPhysical: "Light physical"; case .worksSeated: "Works seated"; case .decisionMaking: "Decision making" } }
}

/// Immutable policy events: Undo names one exact exclusion, and never changes a timing.
struct TimingEstimateExclusion: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var timingID: UUID
    var createdAt: Date
    var undoneExclusionID: UUID? = nil
    static func excludedTimingIDs(_ events: [Self]) -> Set<UUID> {
        let undone = Set(events.compactMap(\.undoneExclusionID))
        return Set(events.filter { $0.undoneExclusionID == nil && !undone.contains($0.id) }.map(\.timingID))
    }
}
/// Append-only per-task cadence events: "Not this cycle" and "Pause this
/// one" are recorded, never edited; undo is another record naming the first,
/// exactly like TimingEstimateExclusion. A pause is autonomy, not debt: while
/// one is active the task simply reads as done-for-now until it lapses.
struct CycleSkip: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var taskID: String
    var skippedAt: Date
    var resumeAfter: Date
    var undoneSkipID: UUID? = nil
    static func activeSkip(in events: [CycleSkip], for taskID: String, at now: Date) -> CycleSkip? {
        let undone = Set(events.compactMap(\.undoneSkipID))
        return events.filter { $0.taskID == taskID && $0.undoneSkipID == nil && !undone.contains($0.id) && $0.resumeAfter > now }
            .max { $0.skippedAt < $1.skippedAt }
    }
}

/// A chore noticed in passing, captured with zero shaping. Household-synced
/// so the note lands in the same inbox on every device; conversion is
/// first-come-wins via convertedTaskID, dismissal is a flag (never a delete)
/// so it survives the same merge path as everything else here.
struct CapturedIdea: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date
    var convertedTaskID: String? = nil
    var isDismissed: Bool = false
    /// Whether this copy is further along (converted > dismissed > open)
    /// than another copy of the same idea from another device.
    func progressed(over other: CapturedIdea) -> Bool {
        if convertedTaskID != nil { return other.convertedTaskID == nil }
        if isDismissed { return !other.isDismissed && other.convertedTaskID == nil }
        return false
    }
}

struct GuestResetItem: Codable, Equatable, Identifiable {
    var taskID: String
    var scope: TaskScope = .bite
    var id: String { taskID }
}
struct GuestResetRoutine: Codable, Equatable, Identifiable {
    var id: String = "guest-reset"
    var title: String = "Guests in ten minutes"
    var items: [GuestResetItem] = [GuestResetItem(taskID: "dining-table"), GuestResetItem(taskID: "couch-tables"), GuestResetItem(taskID: "floor-trash"), GuestResetItem(taskID: "kitchen", scope: .bite)]
    var budgetMinutes: Int = 10
    var updatedAt: Date = Date(timeIntervalSince1970: 0)
    var isDeleted: Bool = false
    /// Deterministic whole-routine LWW, including concurrent equal timestamps.
    func supersedes(_ other: Self) -> Bool {
        if updatedAt != other.updatedAt { return updatedAt > other.updatedAt }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let value = try? encoder.encode(self), let prior = try? encoder.encode(other) else { return false }
        return prior.lexicographicallyPrecedes(value)
    }
}
extension PartyLogic {
    static func planningKey(_ taskID: String, _ scope: TaskScope) -> String { taskID + "|" + scope.rawValue }
    static func guestResetPlan(_ routine: GuestResetRoutine, tasks: [HouseholdTask], sessions: [PartySession], quickCompletions: [QuickCompletion] = [], now: Date, tiny: Bool = false, exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> PartyPlan {
        let budget = tiny ? 2 : ([2, 5, 10, 15, 20, 25, 30].contains(routine.budgetMinutes) ? routine.budgetMinutes : 10)
        var remaining = budget, items: [PartyItem] = [], seen = Set<String>()
        if !routine.isDeleted {
            for entry in routine.items {
                guard seen.insert(entry.taskID).inserted, let task = tasks.first(where: { $0.id == entry.taskID && !$0.isDeleted }), schedule(task, sessions: sessions, quickCompletions: quickCompletions, now: now).state != .fresh else { continue }
                var candidate = item(task, scope: tiny ? .bite : entry.scope, sessions: sessions, exclusions: exclusions, overrides: overrides)
                if candidate.estimateMinutes > remaining && candidate.scope == .full { candidate = item(task, scope: .bite, sessions: sessions, exclusions: exclusions, overrides: overrides) }
                guard candidate.estimateMinutes > 0, candidate.estimateMinutes <= remaining else { continue }
                items.append(candidate); remaining -= candidate.estimateMinutes
            }
        }
        return PartyPlan(size: budget <= 5 ? .small : budget <= 15 ? .medium : .big, minutes: budget, items: items)
    }
    static func meaningfulActivity(sessions: [PartySession], quickCompletions: [QuickCompletion]) -> Date? {
        let undone = Set(quickCompletions.compactMap(\.undoneCompletionID))
        let quick = quickCompletions.filter { $0.undoneCompletionID == nil && !undone.contains($0.id) }.map(\.completedAt)
        let timed = effectiveSessions(sessions).filter { $0.correctedTimingID == nil && $0.work.contains { $0.durationSeconds > 0 || $0.completed } }.map(\.endedAt)
        return (quick + timed).max()
    }
}
