import Foundation

enum PartyLocalKeys {
    static let size = "party.local.lastSize"
    static let minutes = "party.local.lastMinutes"
    static let effort = "party.local.effort"
    static let clock = "party.local.clock"
    static let quietRewards = "party.local.quietRewards"
    static let reduceMotion = "party.local.reduceMotion"
    static let reminderSound = "party.local.reminderSound"
    static let hidePoints = "party.local.hidePoints"
    static let welcomeBackShownFor = "party.local.welcomeBackShownFor"
    static let setupCardDismissed = "party.local.setupCardDismissed"
    static let setupCompleted = "party.local.setupCompleted"
    static let reminderPausedUntil = "party.local.reminderPausedUntil"
}

enum TaskScope: String, Codable, CaseIterable, Sendable { case full, bite }
enum TaskPriority: String, Codable, CaseIterable {
    case unset, low, normal, high
    var title: String { switch self { case .unset: "Not set"; case .low: "Low"; case .normal: "Medium"; case .high: "High" } }
    var order: Int { switch self { case .high: 0; case .normal: 1; case .low: 2; case .unset: 3 } }
}
enum TaskReadiness: String, CaseIterable {
    case ready, upcoming, fresh, whenever
    var title: String { switch self { case .ready: "Ready for attention"; case .upcoming: "Coming up"; case .fresh: "Done for now"; case .whenever: "Whenever useful" } }
}
struct TaskSchedule {
    var state: TaskReadiness
    var lastCompletedAt: Date?
    var nextSuggestedAt: Date?
}
enum PartySize: String, Codable, CaseIterable, Sendable {
    case small, medium, big
    var title: String { self == .big ? "Large" : rawValue.capitalized }
    var minutes: [Int] { switch self { case .small: [2, 5]; case .medium: [10, 15]; case .big: [20, 25, 30] } }
    var defaultMinutes: Int { switch self { case .small: 5; case .medium: 15; case .big: 25 } }
}

struct HouseholdTask: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String = ""
    var priority: TaskPriority = .unset
    var frequencyDays: Int? = nil
    var estimateMinutes: Int = 10
    var biteEstimateMinutes: Int = 3
    var smallTitle: String = ""
    var steps: [String] = []
    var smallSteps: [String] = []
    var editedEstimate: Bool = false
    var editedBiteEstimate: Bool = false
    var symbol: String = "sparkles"
    var updatedAt: Date = Date()
    var isDeleted: Bool = false
    var firstAction: String = ""
    var stoppingPoint: String = ""
    var biteFirstAction: String = ""
    var biteStoppingPoint: String = ""
    var effort: TaskEffort = .unknown
    var tags: [String] = []
}

struct TaskTiming: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var taskID: String
    var scope: TaskScope
    var title: String
    var completed: Bool
    var durationSeconds: TimeInterval
    var finishedAt: Date
}

struct PartySession: Codable, Identifiable, Equatable {
    let id: UUID
    let size: PartySize
    let targetSeconds: TimeInterval
    let elapsedSeconds: TimeInterval
    let work: [TaskTiming]
    let endedAt: Date
    // Append-only correction records use the existing shared session type. Old snapshots
    // decode with nil; originals remain intact for conflict-free offline household merges.
    var correctedTimingID: UUID? = nil
    // Points frozen at session close under the 1.2.0 duration-free rule. Old
    // sessions decode with nil and keep the legacy formula verbatim, so every
    // existing lifetime total is identical on upgrade day.
    var pointsAwarded: Int? = nil
    var pointsEarned: Int {
        if correctedTimingID != nil { return 0 }
        if let pointsAwarded { return pointsAwarded }
        return max(1, Int(ceil(elapsedSeconds / 60))) * 2 + work.filter(\.completed).count * 5
    }
}

enum WrapUpStyle: String, Codable, CaseIterable {
    case attributed
    case namesNoTotals
    case collectiveOnly
    var title: String {
        switch self {
        case .attributed: return "Everyone's names and tasks"
        case .namesNoTotals: return "Names only — no totals"
        case .collectiveOnly: return "Just us, together"
        }
    }
}

/// The only preference shared by a household. Keep device-local audio and
/// reminder choices out of this payload by construction.
struct HouseholdSharedSettings: Codable, Equatable, Sendable {
    var version: Int = 1
    var updatedAt: Date = Date(timeIntervalSince1970: 0)
    var wrapUpStyle: String? = WrapUpStyle.attributed.rawValue

    var validWrapUpStyle: WrapUpStyle? {
        guard let wrapUpStyle, !wrapUpStyle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return WrapUpStyle(rawValue: wrapUpStyle)
    }

    init(version: Int = 1, updatedAt: Date = Date(timeIntervalSince1970: 0), wrapUpStyle: String? = WrapUpStyle.attributed.rawValue) {
        self.version = version
        self.updatedAt = updatedAt
        self.wrapUpStyle = wrapUpStyle
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 0
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        wrapUpStyle = try values.decodeIfPresent(String.self, forKey: .wrapUpStyle)
    }
}

struct PartySettings: Codable, Equatable, Sendable {
    var id: String = "household-settings"
    var updatedAt: Date = Date(timeIntervalSince1970: 0)
    var audio: String = "Music"
    var audioURL: String = ""
    var remindersEnabled: Bool = false
    var reminderDays: Int = 2
    var reminderHour: Int = 19
    var reminderMinute: Int = 0
    // Household wrap-up presentation for the Done together card. Optional so
    // every pre-1.2.0 settings payload decodes unchanged; nil = attributed.
    var wrapUpStyle: String? = nil
    var wrapUpStyleMode: WrapUpStyle { wrapUpStyle.flatMap(WrapUpStyle.init(rawValue:)) ?? .attributed }

    var validatedAudioURL: URL? {
        guard !audioURL.isEmpty,
              let components = URLComponents(string: audioURL),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty else { return nil }
        return components.url
    }

    var hasValidAudioURL: Bool { audio == "Quiet" || audioURL.isEmpty || validatedAudioURL != nil }
}

struct PartyItem: Codable, Identifiable, Equatable {
    var id: String { taskID }
    var taskID: String
    var scope: TaskScope
    var title: String
    var estimateMinutes: Int
    var steps: [String]
    var symbol: String
    var firstAction: String = ""
    var stoppingPoint: String = ""
}

struct PartyPlan: Codable, Equatable {
    var size: PartySize
    var minutes: Int
    var items: [PartyItem]
}

struct ActiveParty: Codable, Equatable {
    var id: UUID = UUID()
    var plan: PartyPlan
    var startedAt: Date
    var resumedAt: Date
    var accumulatedSeconds: TimeInterval = 0
    var paused: Bool = false
    var currentIndex: Int = 0
    var segmentStartSeconds: TimeInterval = 0
    var work: [TaskTiming] = []
    var collectionSetID: String? = nil
    var budgetPromptAcknowledged: Bool = false
    var skippedTaskIDs: [String] = []
    var currentItem: PartyItem? { plan.items.indices.contains(currentIndex) ? plan.items[currentIndex] : nil }
    func elapsed(at now: Date) -> TimeInterval { max(0, accumulatedSeconds + (paused ? 0 : max(0, now.timeIntervalSince(resumedAt)))) }
}

struct TimingStatistics {
    var count: Int
    var averageSeconds: TimeInterval?
    var contributionSeconds: TimeInterval
}

enum PartyLogic {
    static let resumeDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
    static func effectiveSessions(_ sessions: [PartySession]) -> [PartySession] {
        let corrected = Set(sessions.compactMap(\.correctedTimingID))
        return sessions.filter { $0.correctedTimingID == nil }.map { session in
            let work = session.work.map { timing -> TaskTiming in
                var value = timing
                if corrected.contains(value.id) { value.completed = false }
                return value
            }
            return PartySession(id: session.id, size: session.size, targetSeconds: session.targetSeconds, elapsedSeconds: session.elapsedSeconds, work: work, endedAt: session.endedAt, pointsAwarded: session.pointsAwarded)
        }
    }
    /// Household words for an elapsed-days rhythm. The model underneath is
    /// days since the last full completion — nothing here promises weekdays
    /// or seasons, because the engine cannot keep that promise.
    static func rhythmTitle(_ days: Int) -> String {
        switch days {
        case ..<1: return "Whenever useful"
        case 1: return "Every day"
        case 2: return "Every couple of days"
        case 3: return "Every few days"
        case 7: return "About weekly"
        case 14: return "About fortnightly"
        case 30: return "About monthly"
        case 90: return "Every few months"
        default: return "Every \(days) days"
        }
    }
    /// The 1.2.0 points rule: points thank the work, never the duration.
    /// 3 for giving any time, +5 per completed item, +2 per item given time
    /// without completion ("time given" counts, as everywhere else here).
    static func sessionPoints(work: [TaskTiming]) -> Int {
        guard work.contains(where: { $0.completed || $0.durationSeconds > 0 }) else { return 0 }
        return 3 + work.filter(\.completed).count * 5 + work.filter { !$0.completed && $0.durationSeconds > 0 }.count * 2
    }
    static func schedule(_ task: HouseholdTask, sessions: [PartySession], quickCompletions: [QuickCompletion] = [], now: Date, skips: [CycleSkip] = []) -> TaskSchedule {
        let latest = (effectiveSessions(sessions).flatMap(\.work).filter { $0.taskID == task.id && $0.scope == .full && $0.completed }.map(\.finishedAt) + quickCompletions.filter { $0.taskID == task.id }.map(\.completedAt)).max()
        // A skip the user chose outranks the rhythm: done-for-now until it lapses.
        if let skip = CycleSkip.activeSkip(in: skips, for: task.id, at: now) {
            return TaskSchedule(state: .fresh, lastCompletedAt: latest, nextSuggestedAt: skip.resumeAfter)
        }
        guard let days = task.frequencyDays else {
            return TaskSchedule(state: latest == nil ? .whenever : .fresh, lastCompletedAt: latest, nextSuggestedAt: nil)
        }
        guard let latest else { return TaskSchedule(state: .ready, lastCompletedAt: nil, nextSuggestedAt: nil) }
        // An interval is N elapsed days on every device; display dates use the local locale.
        let interval = Double(max(1, days)) * 86400
        let next = latest.addingTimeInterval(interval)
        let warning = min(86400, interval * 0.2)
        let state: TaskReadiness = now >= next ? .ready : now >= next.addingTimeInterval(-warning) ? .upcoming : .fresh
        return TaskSchedule(state: state, lastCompletedAt: latest, nextSuggestedAt: next)
    }
    static func suggestionReason(_ task: HouseholdTask, sessions: [PartySession], quickCompletions: [QuickCompletion] = [], now: Date, skips: [CycleSkip] = []) -> String {
        if let skip = CycleSkip.activeSkip(in: skips, for: task.id, at: now) {
            return "Paused by you · back \(resumeDateFormatter.string(from: skip.resumeAfter))"
        }
        let state = schedule(task, sessions: sessions, quickCompletions: quickCompletions, now: now, skips: skips)
        let priority = task.priority == .unset ? "" : "\(task.priority.title) priority · "
        switch state.state {
        case .ready: return priority + (state.lastCompletedAt == nil ? "A fresh place to start" : "Ready for another reset")
        case .upcoming: return priority + "Coming up in your household rhythm"
        case .fresh: return "Done for now · thank you for that reset"
        case .whenever: return priority + "Whenever it works for you"
        }
    }
    static func statistics(taskID: String, scope: TaskScope, sessions: [PartySession], exclusions: [TimingEstimateExclusion] = []) -> TimingStatistics {
        let matching = effectiveSessions(sessions).flatMap(\.work).filter { $0.taskID == taskID && $0.scope == scope }
        let excluded = TimingEstimateExclusion.excludedTimingIDs(exclusions)
        let completed = matching.filter { $0.completed && $0.durationSeconds.isFinite && $0.durationSeconds > 0 && !excluded.contains($0.id) }
        return TimingStatistics(count: completed.count, averageSeconds: completed.isEmpty ? nil : completed.reduce(0) { $0 + $1.durationSeconds } / Double(completed.count), contributionSeconds: matching.filter { !$0.completed }.reduce(0) { $0 + $1.durationSeconds })
    }
    static func estimate(_ task: HouseholdTask, scope: TaskScope = .full, sessions: [PartySession], exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> Int {
        if let value = overrides[planningKey(task.id, scope)] { return max(1, min(240, value)) }
        let stats = statistics(taskID: task.id, scope: scope, sessions: sessions, exclusions: exclusions)
        let edited = scope == .full ? task.editedEstimate : task.editedBiteEstimate
        if !edited, stats.count >= 3, let average = stats.averageSeconds { return max(1, Int((average / 60).rounded())) }
        return scope == .full ? task.estimateMinutes : task.biteEstimateMinutes
    }
    static func ranked(_ tasks: [HouseholdTask], sessions: [PartySession], quickCompletions: [QuickCompletion] = [], now: Date) -> [HouseholdTask] {
        func score(_ task: HouseholdTask) -> Double {
            let schedule = schedule(task, sessions: sessions, quickCompletions: quickCompletions, now: now)
            let tier: Double = switch schedule.state { case .ready: 300; case .upcoming: 200; case .whenever: 100; case .fresh: 0 }
            let age = schedule.lastCompletedAt.map { min(9, max(0, now.timeIntervalSince($0) / 86400)) } ?? 9
            return tier + Double(3 - task.priority.order) * 10 + age
        }
        return tasks.filter { !$0.isDeleted }.sorted { score($0) == score($1) ? ($0.name == $1.name ? $0.id < $1.id : $0.name < $1.name) : score($0) > score($1) }
    }
    static func candidates(tasks: [HouseholdTask], sessions: [PartySession], quickCompletions: [QuickCompletion] = [], size: PartySize, minutes: Int, now: Date, exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:], effort: TaskEffort? = nil) -> [PartyItem] {
        let budget = size.minutes.contains(minutes) ? minutes : size.defaultMinutes
        return ranked(tasks, sessions: sessions, quickCompletions: quickCompletions, now: now).filter { effort == nil || $0.effort == effort || $0.effort == .unknown }.compactMap { task in
            let scope: TaskScope = estimate(task, sessions: sessions, exclusions: exclusions, overrides: overrides) <= budget ? .full : .bite
            let candidate = item(task, scope: scope, sessions: sessions, exclusions: exclusions, overrides: overrides)
            return candidate.estimateMinutes > 0 && candidate.estimateMinutes <= budget ? candidate : nil
        }
    }
    static func continuation(tasks: [HouseholdTask], sessions: [PartySession], quickCompletions: [QuickCompletion] = [], size: PartySize, minutes: Int, exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> PartyItem? {
        let work = effectiveSessions(sessions).flatMap(\.work)
        let budget = size.minutes.contains(minutes) ? minutes : size.defaultMinutes
        for unfinished in work.filter({ !$0.completed && $0.durationSeconds > 0 }).sorted(by: { $0.finishedAt > $1.finishedAt }) {
            guard let task = tasks.first(where: { $0.id == unfinished.taskID && !$0.isDeleted }),
                  !quickCompletions.contains(where: { $0.taskID == task.id && $0.completedAt >= unfinished.finishedAt }),
                  !work.contains(where: { $0.taskID == task.id && $0.completed && ($0.scope == .full || $0.scope == unfinished.scope) && $0.finishedAt >= unfinished.finishedAt }) else { continue }
            let scope: TaskScope = unfinished.scope == .full && estimate(task, sessions: sessions, exclusions: exclusions, overrides: overrides) <= budget ? .full : .bite
            let candidate = item(task, scope: scope, sessions: sessions, exclusions: exclusions, overrides: overrides)
            if candidate.estimateMinutes > 0 && candidate.estimateMinutes <= budget { return candidate }
        }
        return nil
    }
    static func item(_ task: HouseholdTask, scope: TaskScope, sessions: [PartySession], exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> PartyItem {
        PartyItem(taskID: task.id, scope: scope, title: scope == .full ? task.name : task.smallTitle, estimateMinutes: estimate(task, scope: scope, sessions: sessions, exclusions: exclusions, overrides: overrides), steps: scope == .full ? task.steps : task.smallSteps, symbol: task.symbol, firstAction: scope == .full ? (task.firstAction.isEmpty ? task.steps.first ?? task.name : task.firstAction) : (task.biteFirstAction.isEmpty ? task.smallSteps.first ?? task.smallTitle : task.biteFirstAction), stoppingPoint: scope == .full ? (task.stoppingPoint.isEmpty ? task.steps.last ?? task.name : task.stoppingPoint) : (task.biteStoppingPoint.isEmpty ? task.smallTitle : task.biteStoppingPoint))
    }
    static func plan(tasks: [HouseholdTask], sessions: [PartySession], quickCompletions: [QuickCompletion] = [], size: PartySize, minutes: Int, mix: Bool, preferredID: String? = nil, now: Date = Date(), exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> PartyPlan {
        let budget = size.minutes.contains(minutes) ? minutes : size.defaultMinutes
        var ranked = ranked(tasks, sessions: sessions, quickCompletions: quickCompletions, now: now)
        if let id = preferredID, let index = ranked.firstIndex(where: { $0.id == id }) { ranked.insert(ranked.remove(at: index), at: 0) }
        var items: [PartyItem] = []
        if mix {
            var remaining = budget
            for task in ranked {
                let candidate = item(task, scope: estimate(task, sessions: sessions, exclusions: exclusions, overrides: overrides) <= 5 ? .full : .bite, sessions: sessions, exclusions: exclusions, overrides: overrides)
                if candidate.estimateMinutes <= remaining { items.append(candidate); remaining -= candidate.estimateMinutes }
            }
        } else {
            let fitting = candidates(tasks: ranked, sessions: sessions, quickCompletions: quickCompletions, size: size, minutes: budget, now: now, exclusions: exclusions, overrides: overrides)
            if let candidate = preferredID.flatMap({ id in fitting.first { $0.taskID == id } }) ?? fitting.first { items = [candidate] }
        }
        return PartyPlan(size: size, minutes: budget, items: items)
    }
    /// Whether a task fits the capacity the person has right now. An
    /// `.unknown` effort means "not known to be demanding", so it stays
    /// eligible under every mode — an untagged task must never vanish.
    static func capacityAllows(_ task: HouseholdTask, mode: CapacityMode) -> Bool {
        switch mode {
        case .any: return true
        case .light: return task.effort == .lightPhysical || task.effort == .unknown
        case .seated: return task.effort == .worksSeated || task.effort == .unknown
        case .lowDecisions: return task.effort != .decisionMaking
        }
    }
    /// The bite used whenever the app needs one *now* without an editor:
    /// the task's own bite fields when it has them, otherwise the gentle
    /// default the planning flow has always drafted.
    static func defaultBiteItem(for task: HouseholdTask, sessions: [PartySession], exclusions: [TimingEstimateExclusion] = [], overrides: [String: Int] = [:]) -> PartyItem {
        if !task.smallTitle.isEmpty && (!task.smallSteps.isEmpty || !task.biteFirstAction.isEmpty) {
            return item(task, scope: .bite, sessions: sessions, exclusions: exclusions, overrides: overrides)
        }
        return PartyItem(taskID: task.id, scope: .bite, title: "Put one reachable item away", estimateMinutes: 2,
                         steps: ["Choose one reachable item with a home.", "Put it in that home."], symbol: task.symbol,
                         firstAction: "Choose one reachable item with a home.", stoppingPoint: "That one item is put away.")
    }
    /// How Home should greet this open: normally, or with the welcome-back
    /// reset after a lapse of 7+ days since the last meaningful activity.
    /// No history at all is never a lapse — first run stays first run.
    static func returnState(sessions: [PartySession], quickCompletions: [QuickCompletion] = [], now: Date) -> PartyReturnState {
        guard let last = meaningfulActivity(sessions: sessions, quickCompletions: quickCompletions) else { return .normal }
        return now.timeIntervalSince(last) >= 7 * 86400 ? .welcomeBack : .normal
    }
    static func clock(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
