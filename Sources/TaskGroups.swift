import Foundation
import CryptoKit

/// The same slot on two phones has the same record name, even before either
/// has seen the other's start. A new slot is possible only after the last ends.
enum GroupIdentity {
    static func id(_ components: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(components.utf8)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

struct TaskGroupTemplate: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let taskIDs: [String]
    let updatedAt: Date
    var deleted = false
    static let weeklyID = UUID(uuidString: "A1759284-E23D-452D-AB4F-738A735FF215")!
    static let weekly = TaskGroupTemplate(id: weeklyID, name: "Weekly Refresh",
        taskIDs: ["balcony", "sadie-nappy-bag", "sadie-daycare-bag", "floor-trash", "floor-items", "upstairs-floor"],
        updatedAt: Date(timeIntervalSince1970: 0))

    // Keep the example bags out of everyone's standalone list and onboarding.
    static let examples = [
        HouseholdTask(id: "sadie-nappy-bag", name: "Reset Sadie’s nappy bag", estimateMinutes: 3,
                      steps: ["Take out used items.", "Top up nappies, wipes and a spare outfit."],
                      symbol: "bag.fill", updatedAt: Date(timeIntervalSince1970: 0)),
        HouseholdTask(id: "sadie-daycare-bag", name: "Reset Sadie’s daycare bag", estimateMinutes: 5,
                      steps: ["Empty the bag.", "Pack fresh clothes and the next daycare essentials."],
                      symbol: "backpack.fill", updatedAt: Date(timeIntervalSince1970: 0))
    ]
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 120 &&
        (1...30).contains(taskIDs.count) && Set(taskIDs).count == taskIDs.count && taskIDs.allSatisfy { !$0.isEmpty }
    }
    func supersedes(_ other: Self) -> Bool {
        if updatedAt != other.updatedAt { return updatedAt > other.updatedAt }
        if deleted != other.deleted { return deleted }
        if name != other.name { return name > other.name }
        return other.taskIDs.lexicographicallyPrecedes(taskIDs)
    }
}

struct GroupMember: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    var valid: Bool { !id.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 50 }
}

struct GroupCheck: Codable, Equatable {
    let completionID: UUID
    var member: GroupMember
    let completedAt: Date
}

/// An undo of one check, recorded — never a deletion. Sync can only ever
/// add retractions, so a late read can never resurrect a retracted check,
/// and a retraction itself can never be silently undone by sync.
struct GroupRetraction: Codable, Equatable {
    let completionID: UUID
    let taskID: String
    let retractedBy: String
    let retractedAt: Date
}

/// A "pause here" marker at a step, or its resume (a later record with
/// resumed = true). Append-only; the latest record per task wins.
struct GroupItemPause: Codable, Equatable {
    let taskID: String
    let memberID: String
    let stepIndex: Int
    let at: Date
    var resumed: Bool = false
}

enum GroupAction {
    case start(groupID: UUID)
    case rerun(sourcePartyID: UUID)
    case join(partyID: UUID)
    case complete(partyID: UUID, taskID: String)
    case uncomplete(partyID: UUID, taskID: String)
    case pauseHere(partyID: UUID, taskID: String, stepIndex: Int)
    case resumeItem(partyID: UUID, taskID: String)
    case end(partyID: UUID)
}

enum GroupFailure: LocalizedError {
    case missing, empty, closed, joinFirst, unavailable, invalid, unsaved, timed, busy, notYours
    var errorDescription: String? {
        switch self {
        case .missing: "This group has changed. Open Groups again to see what’s available."
        case .empty: "Choose at least one available task for this group."
        case .closed: "This party has wrapped up. Your progress is in history."
        case .joinFirst: "Join the party to tick off a task."
        case .unavailable: "Connect to your shared household to make this change. Try again when you’re back online."
        case .invalid: "This party couldn’t be read safely. Your saved work is still here."
        case .unsaved: "We couldn’t save this change. Check your storage and refresh the party."
        case .timed: "This task is in your timed party. Wrap up the timer first."
        case .busy: "Your household is syncing. Try again in a moment."
        case .notYours: "Only the person who ticked this task can untick it."
        }
    }
}

struct GroupParty: Codable, Identifiable, Equatable {
    let groupID: UUID
    let generation: Int
    let name: String
    let items: [PartyItem]
    let startedAt: Date
    var starter: GroupMember
    var members: [GroupMember]
    var completions: [String: GroupCheck] = [:]
    var endedAt: Date?
    // Optional so every 1.1.0 CPGroupParty payload decodes unchanged.
    var retractions: [GroupRetraction]? = nil
    var pauses: [GroupItemPause]? = nil
    static func slot(_ group: UUID, _ generation: Int) -> UUID {
        GroupIdentity.id("group-party/\(group.uuidString)/\(generation)")
    }
    var id: UUID { Self.slot(groupID, generation) }
    /// Checks that still count: the raw map minus retracted completion IDs.
    var effectiveCompletions: [String: GroupCheck] {
        let retracted = Set((retractions ?? []).map(\.completionID))
        return completions.filter { !retracted.contains($0.value.completionID) }
    }
    var isComplete: Bool { !items.isEmpty && effectiveCompletions.count == items.count }
    var isActive: Bool { endedAt == nil }
    /// The current pause for an item, if any: latest record wins, and a
    /// resume record clears it. Pure derivation, shared by view and tests.
    func currentPause(for taskID: String) -> GroupItemPause? {
        (pauses ?? []).filter { $0.taskID == taskID }
            .max { ($0.at, $0.memberID) < ($1.at, $1.memberID) }
            .flatMap { $0.resumed ? nil : $0 }
    }
    var valid: Bool {
        let ids = Set(items.map(\.taskID))
        return generation > 0 && generation < Int.max && !name.isEmpty && name.count <= 120 &&
            (1...30).contains(items.count) && ids.count == items.count &&
            items.allSatisfy { !$0.taskID.isEmpty && !$0.title.isEmpty } &&
            members.first == starter && members.allSatisfy(\.valid) && Set(members.map(\.id)).count == members.count &&
            completions.allSatisfy { ids.contains($0.key) && members.contains($0.value.member) } &&
            (retractions ?? []).allSatisfy { r in completions.values.contains { $0.completionID == r.completionID } && members.contains { $0.id == r.retractedBy } } &&
            (pauses ?? []).allSatisfy { pause in ids.contains(pause.taskID) && members.contains { $0.id == pause.memberID } && pause.stepIndex >= 0 } &&
            !(isComplete && isActive)
    }

    /// Only run this reducer against the latest accepted revision. If a save
    /// conflicts, replay the intent against the winner, never replace its map.
    mutating func apply(_ action: GroupAction, by actor: GroupMember, at now: Date) throws {
        guard actor.valid else { throw GroupFailure.invalid }
        switch action {
        case .start(let group):
            guard group == groupID else { throw GroupFailure.missing }
        case .rerun(let source):
            // A re-run is constructed by the store proposal from the finished
            // run's frozen snapshot; the reducer itself never mutates for it.
            guard source == id else { throw GroupFailure.missing }
        case .join(let party):
            guard party == id else { throw GroupFailure.missing }
            guard isActive else { throw GroupFailure.closed }
            if !members.contains(where: { $0.id == actor.id }) { members.append(actor) }
        case let .complete(party, taskID):
            guard party == id, items.contains(where: { $0.taskID == taskID }) else { throw GroupFailure.missing }
            guard completions[taskID] == nil else { return } // Lost reply or another member got there first.
            guard isActive else { throw GroupFailure.closed }
            guard let member = members.first(where: { $0.id == actor.id }) else { throw GroupFailure.joinFirst }
            completions[taskID] = GroupCheck(completionID: UUID(), member: member, completedAt: now)
            if isComplete { endedAt = now }
        case let .uncomplete(party, taskID):
            guard party == id, items.contains(where: { $0.taskID == taskID }) else { throw GroupFailure.missing }
            guard let check = effectiveCompletions[taskID] else { return } // Not ticked, or already unticked.
            guard check.member.id == actor.id else { throw GroupFailure.notYours }
            // Live parties can always untick. A party that ended *by
            // completing* reopens when its completing check is retracted;
            // a party ended early stays closed.
            guard isActive || isComplete else { throw GroupFailure.closed }
            let reopens = isComplete
            retractions = (retractions ?? []) + [GroupRetraction(completionID: check.completionID, taskID: taskID, retractedBy: actor.id, retractedAt: now)]
            if reopens { endedAt = nil }
        case let .pauseHere(party, taskID, stepIndex):
            guard party == id, let item = items.first(where: { $0.taskID == taskID }) else { throw GroupFailure.missing }
            guard isActive else { throw GroupFailure.closed }
            guard members.contains(where: { $0.id == actor.id }) else { throw GroupFailure.joinFirst }
            guard stepIndex >= 0 && stepIndex < max(1, item.steps.count) else { throw GroupFailure.invalid }
            pauses = (pauses ?? []) + [GroupItemPause(taskID: taskID, memberID: actor.id, stepIndex: stepIndex, at: now)]
        case let .resumeItem(party, taskID):
            guard party == id, items.contains(where: { $0.taskID == taskID }) else { throw GroupFailure.missing }
            guard isActive else { throw GroupFailure.closed }
            guard members.contains(where: { $0.id == actor.id }) else { throw GroupFailure.joinFirst }
            guard let current = currentPause(for: taskID) else { return }
            pauses = (pauses ?? []) + [GroupItemPause(taskID: taskID, memberID: current.memberID, stepIndex: current.stepIndex, at: now, resumed: true)]
        case .end(let party):
            guard party == id else { throw GroupFailure.missing }
            guard isActive else { return }
            guard members.contains(where: { $0.id == actor.id }) else { throw GroupFailure.joinFirst }
            endedAt = now
        }
    }

    func sameSnapshot(as other: Self) -> Bool {
        id == other.id && name == other.name && items == other.items && starter == other.starter && startedAt == other.startedAt
    }

    func quickCompletion(for taskID: String) -> QuickCompletion? {
        guard let check = effectiveCompletions[taskID], let item = items.first(where: { $0.taskID == taskID }) else { return nil }
        return QuickCompletion(id: check.completionID,
                               taskID: taskID, title: item.title, completedAt: check.completedAt, undoneCompletionID: nil)
    }
}

struct GroupState: Codable, Equatable {
    static let pollInterval: Duration = .seconds(5)
    var records: [TaskGroupTemplate] = [.weekly]
    var parties: [GroupParty] = []
    var templates: [TaskGroupTemplate] { records.filter { !$0.deleted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    var activeParties: [GroupParty] { parties.filter(\.isActive).sorted { $0.startedAt > $1.startedAt } }
    func activeParty(for id: UUID) -> GroupParty? { parties.first { $0.groupID == id && $0.isActive } }
    func nextGeneration(for id: UUID) -> Int { (parties.filter { $0.groupID == id }.map(\.generation).max() ?? 0) + 1 }

    var valid: Bool {
        records.allSatisfy(\.valid) && Set(records.map(\.id)).count == records.count &&
        parties.allSatisfy(\.valid) && Set(parties.map(\.id)).count == parties.count &&
        Set(activeParties.map(\.groupID)).count == activeParties.count &&
        activeParties.allSatisfy { nextGeneration(for: $0.groupID) - 1 == $0.generation }
    }

    // A trial has no iCloud account yet. Keep the starter, membership and all
    // previous checkmarks attached to the same person on first connection.
    mutating func promote(from old: String, to new: String) {
        func remap(_ member: GroupMember) -> GroupMember {
            member.id == old ? GroupMember(id: new, name: member.name) : member
        }
        for index in parties.indices {
            parties[index].starter = remap(parties[index].starter)
            parties[index].members = parties[index].members.map(remap)
            parties[index].completions = parties[index].completions.mapValues { check in
                var updated = check
                updated.member = remap(check.member)
                return updated
            }
        }
    }

    func divergentGroups(from server: Self) -> Set<UUID> {
        Set(server.parties.compactMap { run in
            guard let local = parties.first(where: { $0.id == run.id }) else { return nil }
            return local.sameSnapshot(as: run) ? nil : run.groupID
        })
    }

    mutating func merge(_ incoming: Self) {
        for group in incoming.records {
            if let i = records.firstIndex(where: { $0.id == group.id }) {
                if group.supersedes(records[i]) { records[i] = group }
            } else { records.append(group) }
        }
        for run in incoming.parties {
            if let i = parties.firstIndex(where: { $0.id == run.id }) {
                // Successive confirmed CloudKit revisions can only add members,
                // mark tasks, close, retract marks and record pauses. Late
                // reads must not undo any of those. A retraction of the
                // completing check may also reopen a completed party.
                let old = parties[i]
                let oldRetractions = Set((old.retractions ?? []).map(\.completionID))
                let newRetractions = Set((run.retractions ?? []).map(\.completionID))
                let reopens = !old.isActive && old.isComplete && run.isActive && newRetractions.count > oldRetractions.count
                if old.sameSnapshot(as: run) &&
                    run.members.starts(with: old.members) &&
                    old.completions.allSatisfy({ run.completions[$0.key] == $0.value }) &&
                    oldRetractions.isSubset(of: newRetractions) &&
                    (old.pauses ?? []).allSatisfy({ pause in (run.pauses ?? []).contains(pause) }) &&
                    (old.isActive || reopens) {
                    parties[i] = run
                }
            } else { parties.append(run) }
        }
    }
}

/// The "done together" wrap-up for a finished run: who did what, how much
/// got done, and how long it took. Pure value type so the card and the share
/// text can never disagree.
struct GroupPartySummary: Equatable {
    struct Entry: Equatable {
        let taskID: String
        let title: String
        let completedAt: Date
    }
    struct MemberTally: Equatable, Identifiable {
        let member: GroupMember
        let entries: [Entry]
        var id: String { member.id }
        var count: Int { entries.count }
    }
    let name: String
    let totalTasks: Int
    let completedTasks: Int
    let isComplete: Bool
    let elapsed: TimeInterval?
    let tallies: [MemberTally]
    var style: WrapUpStyle = .attributed
    /// Task titles in the order they were first checked off — the shared
    /// "what we did" line for the name-only and collective wrap-ups.
    var orderedTaskTitles: [String] = []

    var elapsedText: String? {
        guard let elapsed else { return nil }
        let minutes = Int(elapsed / 60)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    var memberNamesSentence: String {
        let names = tallies.map(\.member.name)
        switch names.count {
        case 0: return "We cleaned together."
        case 1: return "\(names[0]) cleaned with the household."
        case 2: return "\(names[0]) and \(names[1]) cleaned together."
        default: return "\(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1]) cleaned together."
        }
    }

    var shareText: String {
        switch style {
        case .attributed:
            var lines = ["Cleaning Party \u{2014} \(name)"]
            var headline = "\(completedTasks) of \(totalTasks) tasks done together"
            if let elapsedText { headline += " in \(elapsedText)" }
            lines.append(headline + ".")
            for tally in tallies {
                lines.append("\(tally.member.name) \u{2014} \(tally.count): \(tally.entries.map(\.title).joined(separator: ", "))")
            }
            return lines.joined(separator: "\n")
        case .namesNoTotals:
            var lines = ["Done together ✦", memberNamesSentence]
            if !orderedTaskTitles.isEmpty { lines.append(orderedTaskTitles.joined(separator: " · ")) }
            return lines.joined(separator: "\n")
        case .collectiveOnly:
            var lines = ["Done together ✦", "We cleaned together."]
            if !orderedTaskTitles.isEmpty { lines.append(orderedTaskTitles.joined(separator: " · ")) }
            return lines.joined(separator: "\n")
        }
    }
}

extension GroupParty {
    var summary: GroupPartySummary { summary(style: .attributed) }
    func summary(style: WrapUpStyle) -> GroupPartySummary {
        let effective = effectiveCompletions
        var buckets: [String: (member: GroupMember, entries: [GroupPartySummary.Entry])] = [:]
        for item in items {
            guard let check = effective[item.taskID] else { continue }
            var bucket = buckets[check.member.id] ?? (member: check.member, entries: [])
            bucket.entries.append(GroupPartySummary.Entry(taskID: item.taskID, title: item.title, completedAt: check.completedAt))
            buckets[check.member.id] = bucket
        }
        // Chronological, never ranked: whoever's first check came first leads,
        // so the wrap-up reads as the story of the party, not a league table.
        let tallies = buckets.values
            .map { GroupPartySummary.MemberTally(member: $0.member, entries: $0.entries.sorted { $0.completedAt < $1.completedAt }) }
            .sorted {
                let first = $0.entries.first?.completedAt ?? .distantFuture
                let second = $1.entries.first?.completedAt ?? .distantFuture
                return first != second ? first < second : $0.member.name.localizedStandardCompare($1.member.name) == .orderedAscending
            }
        let orderedTitles = items.compactMap { item in effective[item.taskID].map { (title: item.title, at: $0.completedAt) } }
            .sorted { $0.at < $1.at }.map(\.title)
        var result = GroupPartySummary(name: name, totalTasks: items.count, completedTasks: effective.count,
                                 isComplete: isComplete,
                                 elapsed: endedAt.map { $0.timeIntervalSince(startedAt) },
                                 tallies: tallies)
        result.style = style
        result.orderedTaskTitles = orderedTitles
        return result
    }
}
