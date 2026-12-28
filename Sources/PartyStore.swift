import Foundation
import Combine
import CryptoKit

enum PartyStoreExportError: LocalizedError, Equatable {
    case savedHouseholdUnreadable
    case noUnreadableSnapshot

    var errorDescription: String? {
        switch self {
        case .savedHouseholdUnreadable: "The saved household cannot be read, so a normal household export is unavailable."
        case .noUnreadableSnapshot: "There is no unreadable household snapshot to recover."
        }
    }
}

@MainActor
final class PartyStore: ObservableObject {
    @Published private(set) var tasks: [HouseholdTask]
    @Published private(set) var sessions: [PartySession] = []
    @Published private(set) var settings = PartySettings()
    private(set) var sharedSettings = HouseholdSharedSettings()
    @Published private(set) var active: ActiveParty?
    @Published private(set) var notice: String?
    @Published private(set) var savedHouseholdUnreadable = false
    var unreadableSnapshotRecoveryAvailable: Bool { unreadableSnapshotBytes != nil }
    @Published var lastSummary: PartySession?
    var onLocalChange: (() -> Void)?
    /// Connection journal/account fence: user edits stop while lifecycle recovery runs.
    @Published var lifecycleMutationBlocked = false {
        didSet {
            if oldValue != lifecycleMutationBlocked {
                widgetActionEpoch = UUID()
                watchGeneration = UUID().uuidString
                watchCommandReceipts.removeAll()
                // Persist the revocation across relaunch, including fence-only transitions.
                save(local: false, invalidateWidgetActions: false)
                refreshWidgetSnapshot()
            }
        }
    }
    private(set) var widgetActionEpoch = UUID()
    var widgetPublishingEnabled = false
    var widgetMutationsBlocked: Bool { lifecycleMutationBlocked || persistenceBlocked }
    var canStartParty: Bool { !lifecycleMutationBlocked && !persistenceBlocked && active == nil }
    @Published private(set) var collections = CollectionState()
    @Published private(set) var lastStickerAward: StickerAward?
    @Published private(set) var timingExclusions: [TimingEstimateExclusion] = []
    @Published private(set) var cycleSkips: [CycleSkip] = []
    @Published private(set) var capturedIdeas: [CapturedIdea] = []
    @Published private(set) var groupState = GroupState()
    @Published private(set) var guestResetRoutine = GuestResetRoutine()
    @Published private(set) var localPlanningOverrides: [String: Int] = [:]
    @Published private(set) var planning = PartyPlanningState()
    private let fileURL: URL
    private var unreadableSnapshotBytes: Data?
    private let now: () -> Date
    private var lastSaved: Snapshot?
    private var lastSavedSummary: PartySession?
    private var lastSavedAward: StickerAward?
    private(set) var watchGeneration = UUID().uuidString
    private(set) var watchRevision: UInt64 = 0
    private var watchCommandReceipts: [WatchCommandReceipt] = []
    private var pendingWatchReceipt: WatchCommandReceipt?
    private var currentWatchActionLeaseToken: String?
    private var currentWatchActionLeaseExpiresAt: Date?
    var onWatchStateChange: (() -> Void)?
    private struct Snapshot: Codable {
        var version: Int
        var widgetActionEpoch: UUID?
        var tasks: [HouseholdTask]
        var sessions: [PartySession]
        var settings: PartySettings
        var sharedSettings: HouseholdSharedSettings
        var active: ActiveParty?
        var collections: CollectionState
        var timingExclusions: [TimingEstimateExclusion]
        var cycleSkips: [CycleSkip]
        var capturedIdeas: [CapturedIdea]
        var guestResetRoutine: GuestResetRoutine
        var groupState: GroupState
        var localPlanningOverrides: [String: Int]
        var planning: PartyPlanningState
        var watchGeneration: String
        var watchRevision: UInt64
        var watchCommandReceipts: [WatchCommandReceipt]

        private enum CodingKeys: String, CodingKey {
            case version, widgetActionEpoch, tasks, sessions, settings, sharedSettings, active, collections
            case timingExclusions, cycleSkips, capturedIdeas, guestResetRoutine, groupState, localPlanningOverrides
            case planning, watchGeneration, watchRevision, watchCommandReceipts
        }

        init(widgetActionEpoch: UUID?, tasks: [HouseholdTask], sessions: [PartySession], settings: PartySettings, sharedSettings: HouseholdSharedSettings,
             active: ActiveParty?, collections: CollectionState, timingExclusions: [TimingEstimateExclusion],
             cycleSkips: [CycleSkip] = [], capturedIdeas: [CapturedIdea] = [],
             guestResetRoutine: GuestResetRoutine, groupState: GroupState, localPlanningOverrides: [String: Int], planning: PartyPlanningState,
             watchGeneration: String, watchRevision: UInt64, watchCommandReceipts: [WatchCommandReceipt]) {
            self.version = 4
            self.widgetActionEpoch = widgetActionEpoch
            self.tasks = tasks
            self.sessions = sessions
            self.settings = settings
            self.sharedSettings = sharedSettings
            self.active = active
            self.collections = collections
            self.timingExclusions = timingExclusions
            self.cycleSkips = cycleSkips
            self.capturedIdeas = capturedIdeas
            self.guestResetRoutine = guestResetRoutine
            self.groupState = groupState
            self.localPlanningOverrides = localPlanningOverrides
            self.planning = planning
            self.watchGeneration = watchGeneration
            self.watchRevision = watchRevision
            self.watchCommandReceipts = watchCommandReceipts
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 3
            widgetActionEpoch = try values.decodeIfPresent(UUID.self, forKey: .widgetActionEpoch)
            tasks = try values.decode([HouseholdTask].self, forKey: .tasks)
            sessions = try values.decode([PartySession].self, forKey: .sessions)
            settings = try values.decode(PartySettings.self, forKey: .settings)
            sharedSettings = try values.decodeIfPresent(HouseholdSharedSettings.self, forKey: .sharedSettings)
                ?? HouseholdSharedSettings(updatedAt: settings.updatedAt, wrapUpStyle: settings.wrapUpStyle ?? WrapUpStyle.attributed.rawValue)
            active = try values.decodeIfPresent(ActiveParty.self, forKey: .active)
            collections = try values.decode(CollectionState.self, forKey: .collections)
            timingExclusions = try values.decodeIfPresent([TimingEstimateExclusion].self, forKey: .timingExclusions) ?? []
            cycleSkips = try values.decodeIfPresent([CycleSkip].self, forKey: .cycleSkips) ?? []
            capturedIdeas = try values.decodeIfPresent([CapturedIdea].self, forKey: .capturedIdeas) ?? []
            guestResetRoutine = try values.decodeIfPresent(GuestResetRoutine.self, forKey: .guestResetRoutine) ?? GuestResetRoutine()
            groupState = try values.decodeIfPresent(GroupState.self, forKey: .groupState) ?? GroupState()
            guard groupState.valid else { throw CocoaError(.coderReadCorrupt) }
            localPlanningOverrides = try values.decodeIfPresent([String: Int].self, forKey: .localPlanningOverrides) ?? [:]
            planning = try values.decodeIfPresent(PartyPlanningState.self, forKey: .planning) ?? PartyPlanningState()
            watchGeneration = try values.decodeIfPresent(String.self, forKey: .watchGeneration) ?? UUID().uuidString
            watchRevision = try values.decodeIfPresent(UInt64.self, forKey: .watchRevision) ?? 0
            watchCommandReceipts = try values.decodeIfPresent([WatchCommandReceipt].self, forKey: .watchCommandReceipts) ?? []
        }
    }
    init(fileURL: URL? = nil, now: @escaping () -> Date = Date.init, installationID: String? = nil, cloudHouseholdKey: String? = nil) {
        self.now = now
        self.fileURL = fileURL ?? URL.applicationSupportDirectory.appending(path: "CleaningParty/release-household-v3.json")
        planning = PartyPlanningState.loadDefaults()
        tasks = SeedTasks.all
        if FileManager.default.fileExists(atPath: self.fileURL.path) {
            var originalBytes: Data?
            do {
                let bytes = try Data(contentsOf: self.fileURL)
                originalBytes = bytes
                let saved = try JSONDecoder().decode(Snapshot.self, from: bytes)
                guard saved.version == 3 || saved.version == 4 else { throw CocoaError(.coderReadCorrupt) }
                tasks = saved.tasks; sessions = saved.sessions; settings = saved.settings; sharedSettings = saved.sharedSettings; active = saved.active; collections = saved.collections; timingExclusions = saved.timingExclusions; cycleSkips = saved.cycleSkips; capturedIdeas = saved.capturedIdeas; guestResetRoutine = saved.guestResetRoutine; localPlanningOverrides = saved.localPlanningOverrides
                groupState = saved.groupState
                planning = saved.version == 3 ? PartyPlanningState.loadDefaults() : saved.planning
                watchGeneration = saved.watchGeneration; watchRevision = saved.watchRevision; watchCommandReceipts = saved.watchCommandReceipts
                widgetActionEpoch = saved.widgetActionEpoch ?? UUID()
            } catch {
                unreadableSnapshotBytes = originalBytes
                savedHouseholdUnreadable = true
                notice = "Your saved party could not be read. Your file has been kept. Changes are paused until it is recovered."; persistenceBlocked = true
            }
        }
        do {
            let identity = try installationID ?? Self.loadInstallationIdentity(beside: self.fileURL)
            if collections.installationID != identity {
                collections.quarantinePools()
                collections.installationID = identity
                widgetActionEpoch = UUID()
            }
            // Trial reservations are never carried into a connected household.
            if let cloudHouseholdKey, collections.cloudHousehold == nil {
                collections.quarantinePools()
                collections.cloudHousehold = cloudHouseholdKey
                widgetActionEpoch = UUID()
            }
            if collections.cloudHousehold == nil && !collections.reservationsPaused { collections.ledger.allocate(installationID: identity, selectedSetID: collections.preferences.selectedSetID) }
            collections.reconcileSources(sessions: sessions, now: now())
        } catch { persistenceBlocked = true; notice = "This device's collection identity could not be saved. Changes are paused; your household file has been kept." }
        lastSaved = snapshot()
        // Identity quarantine must be durable before any reward can be shown.
        if !persistenceBlocked { save(local: false, invalidateWidgetActions: false) }
    }
    private static func loadInstallationIdentity(beside file: URL) throws -> String {
        var identityURL = file.deletingLastPathComponent().appending(path: "release-installation-incarnation-v3.json")
        if let data = try? Data(contentsOf: identityURL), let id = try? JSONDecoder().decode(String.self, from: data), !id.isEmpty { return id }
        let id = UUID().uuidString
        try FileManager.default.createDirectory(at: identityURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(id).write(to: identityURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resource = URLResourceValues(); resource.isExcludedFromBackup = true
        try identityURL.setResourceValues(resource)
        return id
    }
    private func snapshot() -> Snapshot {
        Snapshot(widgetActionEpoch: widgetActionEpoch, tasks: tasks, sessions: sessions, settings: settings, sharedSettings: sharedSettings,
                 active: active, collections: collections, timingExclusions: timingExclusions,
                 cycleSkips: cycleSkips, capturedIdeas: capturedIdeas,
                 guestResetRoutine: guestResetRoutine, groupState: groupState, localPlanningOverrides: localPlanningOverrides,
                 planning: planning, watchGeneration: watchGeneration, watchRevision: watchRevision,
                 watchCommandReceipts: watchCommandReceipts)
    }
    private var persistenceBlocked = false
    private var stagingRemoteMerge = false
    var visibleTasks: [HouseholdTask] { PartyLogic.ranked(tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now()) }
    var historySessions: [PartySession] { PartyLogic.effectiveSessions(sessions) }
    var points: Int { sessions.reduce(0) { $0 + $1.pointsEarned } + quickCompletions.reduce(0) { $0 + $1.pointsEarned } }
    func schedule(_ task: HouseholdTask) -> TaskSchedule { PartyLogic.schedule(task, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now(), skips: cycleSkips) }
    func suggestionReason(_ task: HouseholdTask) -> String { PartyLogic.suggestionReason(task, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now(), skips: cycleSkips) }
    func candidates(size: PartySize, minutes: Int, effort: TaskEffort? = nil) -> [PartyItem] { PartyLogic.candidates(tasks: tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, size: size, minutes: minutes, now: now(), exclusions: timingExclusions, overrides: localPlanningOverrides, effort: effort) }
    func continuation(size: PartySize, minutes: Int) -> PartyItem? { PartyLogic.continuation(tasks: tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, size: size, minutes: minutes, exclusions: timingExclusions, overrides: localPlanningOverrides) }
    func undoCompletion(timingID: UUID) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, !sessions.contains(where: { $0.correctedTimingID == timingID }),
              let original = sessions.first(where: { $0.correctedTimingID == nil && $0.work.contains(where: { $0.id == timingID && $0.completed }) }) else { return }
        sessions.append(PartySession(id: UUID(), size: original.size, targetSeconds: 0, elapsedSeconds: 0, work: [], endedAt: now(), correctedTimingID: timingID))
        // Keep earned rewards while correcting statistics and the recurrence date.
        if lastSummary?.id == original.id { lastSummary = historySessions.first { $0.id == original.id } }
        save()
    }
    func statistics(_ task: HouseholdTask, scope: TaskScope) -> TimingStatistics { PartyLogic.statistics(taskID: task.id, scope: scope, sessions: sessions, exclusions: timingExclusions) }
    func plan(size: PartySize, minutes: Int, mix: Bool, preferredID: String? = nil) -> PartyPlan { PartyLogic.plan(tasks: tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, size: size, minutes: minutes, mix: mix, preferredID: preferredID, now: now(), exclusions: timingExclusions, overrides: localPlanningOverrides) }
    private func planningCandidates(at date: Date) -> [PartyItem] {
        PartyLogic.candidates(tasks: tasks.filter { PartyLogic.capacityAllows($0, mode: planning.capacityMode) }, sessions: sessions, quickCompletions: effectiveQuickCompletions,
                              size: planning.size, minutes: planning.minutes, now: date,
                              exclusions: timingExclusions, overrides: localPlanningOverrides)
    }
    var planningCandidates: [PartyItem] { planningCandidates(at: now()) }
    private func selectedSuggestion(at date: Date) -> PartyItem? {
        if let taskID = planning.selectedTaskID, let scope = planning.selectedScope,
           let item = resolvedPlanningItem(taskID: taskID, scope: scope) { return item }
        return planningCandidates(at: date).first
    }
    var selectedSuggestion: PartyItem? { selectedSuggestion(at: now()) }
    private func currentPartyPlan(at date: Date) -> PartyPlan {
        let suggestion = selectedSuggestion(at: date)
        if planning.mix && planning.size == .big && planning.capacityMode == .any {
            let rankedMix = PartyLogic.plan(tasks: tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions,
                                            size: planning.size, minutes: planning.minutes, mix: true,
                                            preferredID: suggestion?.taskID, now: date,
                                            exclusions: timingExclusions, overrides: localPlanningOverrides)
            guard let suggestion else { return rankedMix }
            var items = [suggestion]
            var remaining = planning.minutes - suggestion.estimateMinutes
            for item in rankedMix.items where item.taskID != suggestion.taskID {
                guard item.estimateMinutes <= remaining else { continue }
                items.append(item)
                remaining -= item.estimateMinutes
            }
            return PartyPlan(size: planning.size, minutes: planning.minutes, items: items)
        }
        return PartyPlan(size: planning.size, minutes: planning.minutes, items: suggestion.map { [$0] } ?? [])
    }
    var currentPartyPlan: PartyPlan { currentPartyPlan(at: now()) }
    var canStartPlanningParty: Bool {
        guard canStartParty else { return false }
        let value = currentPartyPlan
        return !value.items.isEmpty && value.size.minutes.contains(value.minutes) &&
            Set(value.items.map(\.taskID)).count == value.items.count &&
            value.items.allSatisfy { item in
                item.estimateMinutes > 0 && tasks.contains(where: { $0.id == item.taskID && !$0.isDeleted })
            } && value.items.reduce(0, { $0 + $1.estimateMinutes }) <= value.minutes
    }
    func setPartySize(_ size: PartySize) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked, planning.size != size else { return }
        planning.size = size; planning.minutes = size.defaultMinutes; planning.mix = false
        planning.selectedTaskID = nil; planning.selectedScope = nil
        commitPlanningChange()
    }
    func setPartyMinutes(_ minutes: Int) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked else { return }
        let valid = planning.size.minutes.contains(minutes) ? minutes : planning.size.defaultMinutes
        guard planning.minutes != valid else { return }
        planning.minutes = valid
        clearPlanningSelectionIfInvalid()
        commitPlanningChange()
    }
    func setLightEffortOnly(_ enabled: Bool) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked, planning.lightEffortOnly != enabled else { return }
        planning.lightEffortOnly = enabled
        planning.capacityRaw = (enabled ? CapacityMode.light : CapacityMode.any).rawValue
        if enabled { planning.mix = false }
        clearPlanningSelectionIfInvalid()
        commitPlanningChange()
    }
    func setCapacityMode(_ mode: CapacityMode) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked, planning.capacityMode != mode else { return }
        planning.capacityMode = mode
        if mode != .any { planning.mix = false }
        clearPlanningSelectionIfInvalid()
        commitPlanningChange()
    }
    func setPlanningMix(_ enabled: Bool) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked else { return }
        let valid = enabled && planning.size == .big && planning.capacityMode == .any
        guard planning.mix != valid else { return }
        planning.mix = valid
        commitPlanningChange()
    }
    func selectPlanningSuggestion(_ item: PartyItem?) {
        guard active == nil, !persistenceBlocked, !lifecycleMutationBlocked else { return }
        if let item, resolvedPlanningItem(taskID: item.taskID, scope: item.scope) == nil { return }
        guard planning.selectedTaskID != item?.taskID || planning.selectedScope != item?.scope || planning.mix else { return }
        planning.selectedTaskID = item?.taskID; planning.selectedScope = item?.scope; planning.mix = false
        commitPlanningChange()
    }
    func selectPlanningSuggestion(taskID: String, scope: TaskScope) {
        guard let item = resolvedPlanningItem(taskID: taskID, scope: scope) else { return }
        selectPlanningSuggestion(item)
    }
    func chooseNextPlanningSuggestion() {
        let date = now()
        chooseNextPlanningSuggestion(from: planningCandidates(at: date), at: date)
    }
    private func chooseNextPlanningSuggestion(from available: [PartyItem], at date: Date) {
        guard !available.isEmpty else { return }
        let current = selectedSuggestion(at: date)
        let index = current.flatMap { selected in available.firstIndex { $0.taskID == selected.taskID && $0.scope == selected.scope } } ?? -1
        let next = available[(index + 1) % available.count]
        guard next.taskID != current?.taskID || next.scope != current?.scope else { return }
        planning.selectedTaskID = next.taskID; planning.selectedScope = next.scope
        commitPlanningChange()
    }
    private func clearPlanningSelectionIfInvalid() {
        guard let taskID = planning.selectedTaskID, let scope = planning.selectedScope else { return }
        if resolvedPlanningItem(taskID: taskID, scope: scope) == nil {
            planning.selectedTaskID = nil; planning.selectedScope = nil
        }
    }
    private func resolvedPlanningItem(taskID: String, scope: TaskScope) -> PartyItem? {
        guard let task = tasks.first(where: { $0.id == taskID && !$0.isDeleted }),
              PartyLogic.capacityAllows(task, mode: planning.capacityMode) else { return nil }
        let item = PartyLogic.item(task, scope: scope, sessions: sessions, exclusions: timingExclusions, overrides: localPlanningOverrides)
        return item.estimateMinutes > 0 && item.estimateMinutes <= planning.minutes ? item : nil
    }
    private func commitPlanningChange() {
        planning.invalidatePlan()
        _ = save(local: false)
    }
    private func widgetActionInputsChanged() -> Bool {
        guard let previous = lastSaved else { return true }
        // Reward presentation, reminders, audio and collection preferences do not
        // affect a suggested task. An unchanged cloud poll must keep its action usable.
        if tasks != previous.tasks || active != previous.active || timingExclusions != previous.timingExclusions ||
            localPlanningOverrides != previous.localPlanningOverrides ||
            collections.quickCompletions != previous.collections.quickCompletions ||
            collections.installationID != previous.collections.installationID ||
            collections.cloudHousehold != previous.collections.cloudHousehold { return true }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let current = try? encoder.encode(sessions), let saved = try? encoder.encode(previous.sessions) else { return true }
        return current != saved
    }
    @discardableResult private func save(local: Bool = true, invalidateWidgetActions: Bool = true, forceWidgetActionInvalidation: Bool = false) -> Bool {
        guard !persistenceBlocked else { return false }
        if stagingRemoteMerge { return true }
        let previousWidgetEpoch = widgetActionEpoch
        let previousWatchRevision = watchRevision
        let planningInputsChanged = invalidateWidgetActions && widgetActionInputsChanged()
        if forceWidgetActionInvalidation || planningInputsChanged { widgetActionEpoch = UUID() }
        if planningInputsChanged {
            planning.invalidatePlan()
            clearPlanningSelectionIfInvalid()
        }
        watchRevision &+= 1
        if let pendingWatchReceipt {
            watchCommandReceipts.removeAll { $0.commandID == pendingWatchReceipt.commandID }
            watchCommandReceipts.append(WatchCommandReceipt(
                commandID: pendingWatchReceipt.commandID,
                status: pendingWatchReceipt.status,
                recordedAt: now(),
                revision: watchRevision,
                partyID: pendingWatchReceipt.partyID.map { String($0.prefix(128)) } ?? active.map { $0.id.uuidString },
                taskID: pendingWatchReceipt.taskID.map { String($0.prefix(200)) } ?? active?.currentItem?.taskID,
                message: pendingWatchReceipt.message
            ))
            if watchCommandReceipts.count > 128 { watchCommandReceipts.removeFirst(watchCommandReceipts.count - 128) }
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot())
            _ = try JSONDecoder().decode(Snapshot.self, from: data)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            lastSaved = snapshot()
            lastSavedSummary = lastSummary; lastSavedAward = lastStickerAward
            notice = nil
            planning.persistDeviceDefaults()
            if local { onLocalChange?() }
            refreshWidgetSnapshot()
            onWatchStateChange?()
            return true
        } catch {
            widgetActionEpoch = previousWidgetEpoch
            watchRevision = previousWatchRevision
            if let previous = lastSaved {
                tasks = previous.tasks; sessions = previous.sessions; settings = previous.settings; sharedSettings = previous.sharedSettings; active = previous.active
                collections = previous.collections; timingExclusions = previous.timingExclusions
                cycleSkips = previous.cycleSkips; capturedIdeas = previous.capturedIdeas
                groupState = previous.groupState
                guestResetRoutine = previous.guestResetRoutine; localPlanningOverrides = previous.localPlanningOverrides
                planning = previous.planning; watchGeneration = previous.watchGeneration
                watchCommandReceipts = previous.watchCommandReceipts
                lastSummary = lastSavedSummary; lastStickerAward = lastSavedAward
                planning.persistDeviceDefaults()
            }
            notice = "The change was not saved. Please try again after checking device storage. \(error.localizedDescription)"
            return false
        }
    }
    func upsert(_ value: HouseholdTask) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked else { return }
        var task = value
        task.name = String(task.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !task.name.isEmpty else { notice = "Give this task a name."; return }
        task.smallTitle = task.smallTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if task.smallTitle.isEmpty { task.smallTitle = "Do one small part of \(task.name.lowercased())" }
        task.estimateMinutes = min(240, max(1, task.estimateMinutes)); task.biteEstimateMinutes = min(5, max(1, task.biteEstimateMinutes))
        if let frequency = task.frequencyDays { task.frequencyDays = min(365, max(1, frequency)) }
        task.firstAction = String(task.firstAction.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        task.stoppingPoint = String(task.stoppingPoint.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        task.biteFirstAction = String(task.biteFirstAction.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        task.biteStoppingPoint = String(task.biteStoppingPoint.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        var seenTags = Set<String>()
        task.tags = task.tags.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }.filter { !$0.isEmpty && seenTags.insert($0.lowercased()).inserted }.prefix(8).map { $0 }
        task.updatedAt = now()
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        save()
    }
    func delete(_ task: HouseholdTask) { guard !lifecycleMutationBlocked else { return }; var deleted = task; deleted.isDeleted = true; upsert(deleted) }
    func updateSettings(_ value: PartySettings) {
        guard !lifecycleMutationBlocked, !persistenceBlocked else { return }
        let styleChanged = value.wrapUpStyle != settings.wrapUpStyle
        settings = value
        settings.updatedAt = now()
        if styleChanged {
            sharedSettings = HouseholdSharedSettings(updatedAt: settings.updatedAt,
                wrapUpStyle: value.wrapUpStyle ?? WrapUpStyle.attributed.rawValue)
        }
        save()
    }
    var canCustomizeStarterTasks: Bool {
        !lifecycleMutationBlocked && !persistenceBlocked && active == nil && collections.cloudHousehold == nil &&
            sessions.isEmpty && quickCompletions.isEmpty && tasks == SeedTasks.all
    }

    @discardableResult
    func applyWelcomeSetup(starterIntervals: [String: Int]?, preferences: PartySettings) -> Bool {
        guard !lifecycleMutationBlocked, !persistenceBlocked else { return false }
        let originalTasks = tasks
        let originalSettings = settings
        if let starterIntervals, !starterIntervals.isEmpty, canCustomizeStarterTasks {
            let editedAt = now()
            for index in tasks.indices {
                let interval = starterIntervals[tasks[index].id]
                let frequency = interval.flatMap { $0 == 0 ? nil : min(365, max(1, $0)) }
                guard interval == nil || frequency != tasks[index].frequencyDays else { continue }
                tasks[index].isDeleted = interval == nil
                tasks[index].frequencyDays = frequency
                tasks[index].updatedAt = editedAt
            }
        }
        if preferences != settings {
            settings = preferences
            settings.updatedAt = now()
        }
        let tasksChanged = tasks != originalTasks
        guard tasksChanged || settings != originalSettings else { return true }
        return save(local: tasksChanged)
    }
    func start(_ plan: PartyPlan) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, active == nil, !plan.items.isEmpty, plan.size.minutes.contains(plan.minutes), Set(plan.items.map(\.taskID)).count == plan.items.count, plan.items.allSatisfy({ item in item.estimateMinutes > 0 && tasks.contains(where: { $0.id == item.taskID && !$0.isDeleted }) }), plan.items.reduce(0, { $0 + $1.estimateMinutes }) <= plan.minutes else { return }
        let date = now(); active = ActiveParty(plan: plan, startedAt: date, resumedAt: date, collectionSetID: collections.preferences.selectedSetID); lastSummary = nil; lastStickerAward = nil; save(local: false)
    }
    /// Quick start from the welcome screen: begin a real small party with the
    /// top suggestion right away. Returns false when nothing fits, so the
    /// caller can fall back to simply landing on Home — never a dead end.
    @discardableResult
    func quickStartFirstParty() -> Bool {
        guard active == nil, !lifecycleMutationBlocked, !persistenceBlocked else { return false }
        if let item = candidates(size: .small, minutes: 5).first {
            start(PartyPlan(size: .small, minutes: 5, items: [item]))
        } else if let item = candidates(size: .small, minutes: 2).first {
            start(PartyPlan(size: .small, minutes: 2, items: [item]))
        }
        return active != nil
    }
    /// The lowest-threshold start in the app: the top-ranked task's bite,
    /// scoped to 2 minutes, started immediately — no editor, ever.
    @discardableResult
    func startSmallestThing() -> Bool {
        guard active == nil, !lifecycleMutationBlocked, !persistenceBlocked else { return false }
        guard let task = PartyLogic.ranked(tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now()).first else { return false }
        var bite = PartyLogic.defaultBiteItem(for: task, sessions: sessions, exclusions: timingExclusions, overrides: localPlanningOverrides)
        if bite.estimateMinutes > 2 { bite.estimateMinutes = 2 }
        start(PartyPlan(size: .small, minutes: 2, items: [bite]))
        return active != nil
    }
    var isWelcomeBack: Bool { PartyLogic.returnState(sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now()) == .welcomeBack }
    var welcomeBackBite: PartyItem? {
        PartyLogic.ranked(tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now()).first
            .map { PartyLogic.defaultBiteItem(for: $0, sessions: sessions, exclusions: timingExclusions, overrides: localPlanningOverrides) }
    }
    func togglePause() { guard let party = active else { return }; setPaused(!party.paused) }
    func setPaused(_ paused: Bool) {
        guard !lifecycleMutationBlocked, !persistenceBlocked, var party = active, party.paused != paused else { return }
        if paused { party.accumulatedSeconds = party.elapsed(at: now()); party.paused = true }
        else { party.resumedAt = now(); party.paused = false }
        active = party; save(local: false)
    }
    private func recordCurrent(completed: Bool) {
        guard var party = active, let item = party.currentItem else { return }
        let elapsed = party.elapsed(at: now()), duration = max(0, elapsed - party.segmentStartSeconds)
        if completed || duration > 0 { party.work.append(TaskTiming(taskID: item.taskID, scope: item.scope, title: item.title, completed: completed, durationSeconds: duration, finishedAt: now())) }
        party.currentIndex += 1; party.segmentStartSeconds = elapsed; active = party
    }
    func completeCurrent() { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, active != nil else { return }
        recordCurrent(completed: true)
        if active?.currentItem == nil { finish() } else { save(local: false) }
    }
    func finish() { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, active != nil else { return }
        recordCurrent(completed: false)
        guard let party = active else { return }
        guard !party.work.isEmpty else { active = nil; lastSummary = nil; lastStickerAward = nil; save(local: false); return }
        let session = PartySession(id: party.id, size: party.plan.size, targetSeconds: Double(party.plan.minutes * 60), elapsedSeconds: party.elapsed(at: now()), work: party.work, endedAt: now(), pointsAwarded: PartyLogic.sessionPoints(work: party.work))
        if !sessions.contains(where: { $0.id == session.id }) { sessions.append(session) }
        active = nil; lastSummary = session
        collections.reconcileSources(sessions: sessions, now: now())
        let eventID = "party-" + session.id.uuidString
        if let index = collections.rewardEvents.firstIndex(where: { $0.id == eventID }) {
            collections.rewardEvents[index] = RewardEvent(id: eventID, earnedAt: session.endedAt, preferredSetID: party.collectionSetID ?? collections.preferences.selectedSetID, originInstallationID: installationID)
        }
        _ = collections.ledger.claim(eventID: eventID, origin: installationID)
        lastStickerAward = collections.redeem(eventID: eventID, setID: party.collectionSetID ?? collections.preferences.selectedSetID, now: now())
        if collections.cloudHousehold == nil && !collections.reservationsPaused { collections.ledger.allocate(installationID: installationID, selectedSetID: collectionPreferences.selectedSetID) }
        save()
    }
    func merge(tasks incomingTasks: [HouseholdTask], sessions incomingSessions: [PartySession], sharedSettings incomingSharedSettings: HouseholdSharedSettings?, timingExclusions incomingExclusions: [TimingEstimateExclusion] = [], guestResetRoutine incomingRoutine: GuestResetRoutine? = nil, cycleSkips incomingSkips: [CycleSkip] = [], capturedIdeas incomingIdeas: [CapturedIdea] = []) {
        guard !persistenceBlocked else { return }
        for task in incomingTasks {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) { if task.updatedAt > tasks[index].updatedAt || (task.updatedAt == tasks[index].updatedAt && Self.stableOrder(task, after: tasks[index])) { tasks[index] = task } } else { tasks.append(task) }
        }
        let known = Set(sessions.map(\.id)); sessions.append(contentsOf: incomingSessions.filter { !known.contains($0.id) }.reduce(into: [PartySession]()) { result, session in if !result.contains(where: { $0.id == session.id }) { result.append(session) } })
        applySharedSettings(incomingSharedSettings)
        var exclusionIDs = Set(timingExclusions.map(\.id))
        timingExclusions += incomingExclusions.filter { exclusionIDs.insert($0.id).inserted }
        var skipIDs = Set(cycleSkips.map(\.id))
        cycleSkips += incomingSkips.filter { skipIDs.insert($0.id).inserted }
        for idea in incomingIdeas {
            if let index = capturedIdeas.firstIndex(where: { $0.id == idea.id }) {
                if idea.progressed(over: capturedIdeas[index]) { capturedIdeas[index] = idea }
            } else { capturedIdeas.append(idea) }
        }
        if let incomingRoutine, incomingRoutine.supersedes(guestResetRoutine) { guestResetRoutine = incomingRoutine }
        collections.reconcileSources(sessions: sessions, now: now())
        save(local: false)
    }
    /// Caller decodes every incoming record and retains a backup before invoking
    /// this replacement. All shared state and the new connection key commit once.
    @discardableResult func replaceHousehold(tasks: [HouseholdTask], sessions: [PartySession], sharedSettings incomingSharedSettings: HouseholdSharedSettings? = nil, quickCompletions: [QuickCompletion] = [], rewardEvents: [RewardEvent] = [], stickerAwards: [StickerAward] = [], showcaseUnlocks: [ShowcaseUnlock] = [], ledger: CollectionLedger? = nil, householdKey: String? = nil, timingExclusions: [TimingEstimateExclusion] = [], guestResetRoutine: GuestResetRoutine = GuestResetRoutine(), groups: GroupState = GroupState(), cycleSkips: [CycleSkip] = [], capturedIdeas: [CapturedIdea] = []) -> Bool {
        guard groups.valid, !persistenceBlocked else { return false }
        func unique<T: Identifiable>(_ values: [T]) -> [T] where T.ID: Hashable {
            var known: Set<T.ID> = []; return values.filter { known.insert($0.id).inserted }
        }
        let replacementSessions = unique(sessions)
        var replacement = CollectionState()
        replacement.installationID = installationID
        replacement.cloudHousehold = householdKey ?? collections.cloudHousehold
        replacement.preferences = collections.preferences
        replacement.quickCompletions = unique(quickCompletions)
        replacement.rewardEvents = unique(rewardEvents)
        replacement.stickerAwards = unique(stickerAwards)
        replacement.showcaseUnlocks = unique(showcaseUnlocks)
        replacement.ledger = ledger ?? CollectionLedger()
        replacement.reconcileSources(sessions: replacementSessions, now: now())
        // Favourites remain personal, but an old household cannot leave unearned
        // pictures occupying the new household's six display slots.
        let earned = Set(replacement.stickerAwards.map(\.stickerID) + replacement.showcaseUnlocks.map(\.id))
        replacement.preferences.favouriteStickerIDs = replacement.preferences.favouriteStickerIDs.filter { earned.contains($0) }
        groupState = groups
        self.tasks = unique(tasks); self.sessions = replacementSessions; collections = replacement
        self.timingExclusions = unique(timingExclusions); self.cycleSkips = unique(cycleSkips); self.capturedIdeas = unique(capturedIdeas); self.guestResetRoutine = guestResetRoutine; localPlanningOverrides = [:]
        active = nil; lastSummary = nil; lastStickerAward = nil
        applySharedSettings(incomingSharedSettings)
        return save(local: false, forceWidgetActionInvalidation: true)
    }

    var quickCompletions: [QuickCompletion] { collections.quickCompletions }
    var effectiveQuickCompletions: [QuickCompletion] { collections.effectiveQuickCompletions }
    var rewardEvents: [RewardEvent] { collections.rewardEvents }
    var stickerAwards: [StickerAward] { collections.stickerAwards }
    var showcaseUnlocks: [ShowcaseUnlock] { collections.showcaseUnlocks }
    var collectionPreferences: CollectionPreferences { collections.preferences }
    var installationID: String { collections.installationID }
    var bankedRewards: [RewardEvent] { collections.bankedRewards.filter { $0.originInstallationID == installationID || collections.ledger.eventOwners[$0.id] == installationID } }
    var availableCollectionSetIDs: [String] { CollectionCatalog.sets.filter { set in collections.spendable.contains { CollectionCatalog.sticker($0.stickerID)?.setID == set.id } }.map(\.id) }
    var otherReservedInstallationIDs: [String] { Set(collections.ledger.reservations.values.filter { $0.installationID != installationID && $0.consumedBy == nil && !$0.recovered }.map(\.installationID)).sorted() }
    @discardableResult func restoreCloudConnection(_ household: String) -> Bool {
        guard !persistenceBlocked else { return false }
        guard collections.cloudHousehold != household else { return true }
        guard collections.cloudHousehold == nil else { return false }
        collections.quarantinePools(); collections.cloudHousehold = household
        return save(local: false)
    }
    func canQuickComplete(taskID: String) -> Bool { guard !lifecycleMutationBlocked else { return false };
        guard !persistenceBlocked, tasks.contains(where: { $0.id == taskID && !$0.isDeleted }) else { return false }
        if let party = active, party.plan.items.contains(where: { $0.taskID == taskID }) { return false }
        return true
    }
    func isTaskDoneForNow(_ task: HouseholdTask) -> Bool {
        schedule(task).state == .fresh
    }
    @discardableResult func markQuickCompletion(taskID: String, allowRepeat: Bool = false) -> Bool { guard !lifecycleMutationBlocked else { return false };
        guard canQuickComplete(taskID: taskID), let task = tasks.first(where: { $0.id == taskID }) else { return false }
        // Whole-job Done for now is an intentional repeat, never a second tap.
        guard allowRepeat || !isTaskDoneForNow(task) else { return false }
        let completion = QuickCompletion(id: UUID(), taskID: taskID, title: task.name, completedAt: now(), undoneCompletionID: nil)
        collections.quickCompletions.append(completion)
        collections.rewardEvents.append(RewardEvent(id: "quick-" + completion.id.uuidString, earnedAt: completion.completedAt, preferredSetID: collections.preferences.selectedSetID, originInstallationID: installationID))
        _ = collections.ledger.claim(eventID: "quick-" + completion.id.uuidString, origin: installationID)
        collections.unlock(points: points, now: now())
        return save()
    }
    func isGroupCompletion(_ id: UUID) -> Bool {
        groupState.parties.contains { $0.completions.values.contains { $0.completionID == id } }
    }
    func undoQuickCompletion(id: UUID) { guard !lifecycleMutationBlocked, !isGroupCompletion(id) else { return };
        guard !persistenceBlocked, let original = quickCompletions.first(where: { $0.id == id && $0.undoneCompletionID == nil }), !quickCompletions.contains(where: { $0.undoneCompletionID == id }) else { return }
        collections.quickCompletions.append(QuickCompletion(id: UUID(), taskID: original.taskID, title: original.title, completedAt: now(), undoneCompletionID: id)); save()
    }
    func selectCollection(_ setID: String) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, CollectionCatalog.sets.contains(where: { $0.id == setID }) else { return }
        collections.preferences.selectedSetID = setID; collections.reservationsPaused = false
        if collections.cloudHousehold == nil { collections.ledger.allocate(installationID: installationID, selectedSetID: setID) }
        save()
    }
    func updateCollectionPreferences(_ preferences: CollectionPreferences) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, CollectionCatalog.sets.contains(where: { $0.id == preferences.selectedSetID }) else { return }
        var value = preferences
        let earned = Set(stickerAwards.map(\.stickerID) + showcaseUnlocks.map(\.id))
        value.favouriteStickerIDs = preferences.favouriteStickerIDs.reduce(into: []) { if $0.count < 6 && earned.contains($1) && !$0.contains($1) { $0.append($1) } }
        collections.preferences = value; save()
    }
    func toggleFavourite(stickerID: String) { guard !lifecycleMutationBlocked else { return };
        var prefs = collectionPreferences
        if prefs.favouriteStickerIDs.contains(stickerID) { prefs.favouriteStickerIDs.removeAll { $0 == stickerID } }
        else if stickerAwards.contains(where: { $0.stickerID == stickerID }) || showcaseUnlocks.contains(where: { $0.id == stickerID }) { prefs.favouriteStickerIDs.append(stickerID) }
        updateCollectionPreferences(prefs)
    }
    func setFavouriteOrder(_ stickerIDs: [String]) { guard !lifecycleMutationBlocked else { return }; setFavourites(stickerIDs) }
    func setFavourites(_ stickerIDs: [String]) { guard !lifecycleMutationBlocked else { return };
        var prefs = collectionPreferences
        let earned = Set(stickerAwards.map(\.stickerID) + showcaseUnlocks.map(\.id))
        prefs.favouriteStickerIDs = stickerIDs.reduce(into: []) { if earned.contains($1) && !$0.contains($1) { $0.append($1) } }
        updateCollectionPreferences(prefs)
    }
    @discardableResult func redeemReward(eventID: String, setID: String? = nil) -> Bool { guard !lifecycleMutationBlocked else { return false };
        guard !persistenceBlocked else { return false }
        guard let award = collections.redeem(eventID: eventID, setID: setID ?? collectionPreferences.selectedSetID, now: now()) else { return false }
        lastStickerAward = award
        if collections.cloudHousehold == nil && !collections.reservationsPaused { collections.ledger.allocate(installationID: installationID, selectedSetID: collectionPreferences.selectedSetID) }
        return save()
    }
    @discardableResult func returnUnusedReservations() -> Bool {
        guard !persistenceBlocked else { return false }
        collections.reservationsPaused = true
        collections.surrenderedReservationIDs.formUnion(collections.spendable.map(\.id))
        // Durable tombstone precedes any release. Spend and surrender share this actor.
        guard save() else { return false }
        if collections.cloudHousehold == nil {
            for id in collections.surrenderedReservationIDs { _ = collections.ledger.release(reservationID: id, origin: installationID) }
            return save()
        }
        return true
    }
    func requestRecovery(installationID: String) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, installationID != self.installationID else { return }
        collections.pendingRecoveryInstallationIDs.insert(installationID); save()
    }
    /// Before entering any cloud household, retain the full trial snapshot and make
    /// trial reservations unspendable. The caller backs this up before replacement.
    @discardableResult func prepareCloudHousehold(_ household: String, promoteTrial: Bool = false) -> Bool {
        guard !persistenceBlocked else { return false }
        if collections.cloudHousehold != household {
            if promoteTrial && collections.cloudHousehold == nil {
                let previousMember = groupMemberID
                collections.cloudHousehold = household
                groupState.promote(from: previousMember, to: groupMemberID)
                collections.pendingTrialPromotion = true
                collections.ledger.bootstrapInstallationID = installationID
                return save(local: false)
            }
            collections.quarantinePools()
            // Trial awards stay in the backed-up snapshot. Source work/points are
            // retained for a newly created household; cloud reservations start fresh.
            collections.ledger = CollectionLedger(); collections.stickerAwards = []
            collections.surrenderedReservationIDs = []; collections.reservationsPaused = false; collections.cloudHousehold = household
            collections.rewardEvents = collections.rewardEvents.map { RewardEvent(id: $0.id, earnedAt: $0.earnedAt, preferredSetID: $0.preferredSetID, originInstallationID: $0.originInstallationID) }
        }
        return save(local: false)
    }
    func trialBackupData() throws -> Data { try JSONEncoder().encode(snapshot()) }
    @discardableResult func mergeCollections(quick: [QuickCompletion], events: [RewardEvent], awards: [StickerAward], showcases: [ShowcaseUnlock], ledger: CollectionLedger? = nil) -> Bool {
        guard !persistenceBlocked else { return false }
        func union<T: Identifiable>(_ old: [T], _ incoming: [T]) -> [T] where T.ID: Hashable {
            var known = Set(old.map(\.id)); return old + incoming.filter { known.insert($0.id).inserted }
        }
        collections.quickCompletions = union(quickCompletions, quick)
        for event in events {
            if let index = collections.rewardEvents.firstIndex(where: { $0.id == event.id }) {
                if collections.rewardEvents[index].originInstallationID == nil { collections.rewardEvents[index] = event }
            } else { collections.rewardEvents.append(event) }
        }
        collections.stickerAwards = union(stickerAwards, awards)
        collections.showcaseUnlocks = union(showcaseUnlocks, showcases)
        if var ledger {
            // A recovered envelope on a rejoining old device is quarantined; its
            // already revealed local award is retained, never silently substituted.
            for award in stickerAwards where !award.recovered {
                if ledger.reservations[award.stickerID]?.recovered == true { collections.quarantinedReservationIDs.insert(award.reservationID) }
            }
            // Local work may have arrived while a CloudKit await was in flight.
            // Replay its immutable consumes over confirmed server allocation before
            // publishing the cache, so those slots never become spendable twice.
            for event in collections.rewardEvents where event.originInstallationID == installationID {
                _ = ledger.claim(eventID: event.id, origin: installationID)
            }
            for award in collections.stickerAwards where award.installationID == installationID && !award.recovered && !collections.quarantinedReservationIDs.contains(award.reservationID) {
                _ = ledger.consume(award, origin: installationID)
            }
            collections.ledger = ledger
        }
        collections.reconcileSources(sessions: sessions, now: now())
        return save(local: false)
    }
    @discardableResult func quarantineReservations(_ ids: Set<String>) -> Bool {
        collections.quarantinedReservationIDs.formUnion(ids); return save(local: false)
    }
    @discardableResult func applyConfirmedLedger(_ ledger: CollectionLedger, recovered: [StickerAward]) -> Bool {
        guard mergeCollections(quick: [], events: [], awards: recovered, showcases: [], ledger: ledger) else { return false }
        collections.pendingRecoveryInstallationIDs.removeAll(); collections.pendingTrialPromotion = false; return save(local: false)
    }
    var meaningfulActivityAt: Date? { PartyLogic.meaningfulActivity(sessions: sessions, quickCompletions: quickCompletions) }
    func estimate(_ task: HouseholdTask, scope: TaskScope = .full) -> Int { PartyLogic.estimate(task, scope: scope, sessions: sessions, exclusions: timingExclusions, overrides: localPlanningOverrides) }
    func setPlanningOverride(taskID: String, scope: TaskScope, minutes: Int?) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked else { return }
        let key = PartyLogic.planningKey(taskID, scope)
        if let minutes { localPlanningOverrides[key] = min(scope == .bite ? 5 : 240, max(1, minutes)) } else { localPlanningOverrides.removeValue(forKey: key) }
        save(local: false)
    }
    func isTimingExcluded(timingID: UUID) -> Bool { TimingEstimateExclusion.excludedTimingIDs(timingExclusions).contains(timingID) }
    func excludeTimingFromEstimates(timingID: UUID) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, !isTimingExcluded(timingID: timingID), sessions.flatMap(\.work).contains(where: { $0.id == timingID && $0.completed }) else { return }
        timingExclusions.append(TimingEstimateExclusion(timingID: timingID, createdAt: now())); save()
    }
    func undoTimingExclusion(id: UUID) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, let event = timingExclusions.first(where: { $0.id == id && $0.undoneExclusionID == nil }), !timingExclusions.contains(where: { $0.undoneExclusionID == id }) else { return }
        timingExclusions.append(TimingEstimateExclusion(timingID: event.timingID, createdAt: now(), undoneExclusionID: id)); save()
    }
    func activeCycleSkip(for taskID: String) -> CycleSkip? { CycleSkip.activeSkip(in: cycleSkips, for: taskID, at: now()) }
    /// "Not this cycle": the task rests until one full rhythm interval after
    /// it would next have been suggested. A chosen pause, never a penalty.
    func skipCycle(taskID: String) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, let task = tasks.first(where: { $0.id == taskID && !$0.isDeleted }),
              let days = task.frequencyDays, activeCycleSkip(for: taskID) == nil else { return }
        let due = schedule(task).nextSuggestedAt ?? now()
        let resume = max(due, now()).addingTimeInterval(Double(max(1, days)) * 86400)
        cycleSkips.append(CycleSkip(taskID: taskID, skippedAt: now(), resumeAfter: resume)); save()
    }
    func pauseTask(taskID: String, until resumeAfter: Date) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, tasks.contains(where: { $0.id == taskID && !$0.isDeleted }), resumeAfter > now() else { return }
        cycleSkips.append(CycleSkip(taskID: taskID, skippedAt: now(), resumeAfter: resumeAfter)); save()
    }
    func undoCycleSkip(id: UUID) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, let event = cycleSkips.first(where: { $0.id == id && $0.undoneSkipID == nil }), !cycleSkips.contains(where: { $0.undoneSkipID == id }) else { return }
        cycleSkips.append(CycleSkip(taskID: event.taskID, skippedAt: now(), resumeAfter: event.resumeAfter, undoneSkipID: id)); save()
    }
    var openIdeas: [CapturedIdea] { capturedIdeas.filter { !$0.isDismissed && $0.convertedTaskID == nil }.sorted { $0.createdAt < $1.createdAt } }
    /// Capture now, shape later: a title and nothing else. No counts, no
    /// badges — the inbox is a kindness, not another queue to feel behind on.
    func captureIdea(title: String) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked else { return }
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !trimmed.isEmpty else { return }
        capturedIdeas.append(CapturedIdea(title: trimmed, createdAt: now())); save()
    }
    /// One tap from note to normal task, with the gentle default bite filled
    /// in. First conversion wins across the household; a second device sees
    /// convertedTaskID set and does nothing.
    @discardableResult func convertIdea(id: UUID) -> String? { guard !lifecycleMutationBlocked else { return nil };
        guard !persistenceBlocked, let index = capturedIdeas.firstIndex(where: { $0.id == id }),
              capturedIdeas[index].convertedTaskID == nil, !capturedIdeas[index].isDismissed else { return nil }
        let idea = capturedIdeas[index]
        var probe = HouseholdTask(name: idea.title)
        probe.smallTitle = ""
        let bite = PartyLogic.defaultBiteItem(for: probe, sessions: [])
        var task = HouseholdTask(name: idea.title)
        task.smallTitle = idea.title
        task.smallSteps = bite.steps
        task.biteFirstAction = bite.firstAction
        task.biteStoppingPoint = bite.stoppingPoint
        task.biteEstimateMinutes = bite.estimateMinutes
        upsert(task)
        guard tasks.contains(where: { $0.id == task.id }) else { return nil }
        capturedIdeas[index].convertedTaskID = task.id
        save()
        return task.id
    }
    func dismissIdea(id: UUID) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, let index = capturedIdeas.firstIndex(where: { $0.id == id }), !capturedIdeas[index].isDismissed else { return }
        capturedIdeas[index].isDismissed = true; save()
    }
    func updateGuestResetRoutine(_ value: GuestResetRoutine) { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked else { return }
        var routine = value; routine.id = "guest-reset"; routine.title = String(value.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if routine.title.isEmpty { routine.title = "Guest reset" }
        routine.budgetMinutes = [2, 5, 10, 15, 20, 25, 30].contains(value.budgetMinutes) ? value.budgetMinutes : 10
        var seen = Set<String>(); routine.items = value.items.filter { seen.insert($0.taskID).inserted }.prefix(30).map { $0 }
        routine.updatedAt = now(); guestResetRoutine = routine; save()
    }
    func guestResetPlan(tiny: Bool = false) -> PartyPlan { PartyLogic.guestResetPlan(guestResetRoutine, tasks: tasks, sessions: sessions, quickCompletions: effectiveQuickCompletions, now: now(), tiny: tiny, exclusions: timingExclusions, overrides: localPlanningOverrides) }
    func skipCurrent() { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, var party = active, let item = party.currentItem else { return }
        // Skip preserves any time contributed but never creates a completion.
        party.skippedTaskIDs.append(item.taskID); active = party; recordCurrent(completed: false)
        if active?.currentItem == nil { finish() } else { save(local: false) }
    }
    func acknowledgeBudgetPrompt() { guard !lifecycleMutationBlocked else { return };
        guard !persistenceBlocked, var party = active, !party.budgetPromptAcknowledged, party.elapsed(at: now()) >= Double(party.plan.minutes * 60) else { return }
        party.budgetPromptAcknowledged = true; active = party; save(local: false)
    }
    /// Caller retains trialBackupData first and owns the connection fence/journal.
    @discardableResult func resetForNewLocalHousehold() -> Bool {
        guard !persistenceBlocked else { return false }
        let identity = installationID
        var preferences = collections.preferences; preferences.favouriteStickerIDs = []
        groupState = GroupState()
        tasks = SeedTasks.all; sessions = []; active = nil; timingExclusions = []; guestResetRoutine = GuestResetRoutine(); localPlanningOverrides = [:]
        collections.quarantinePools(); collections = CollectionState(); collections.installationID = identity; collections.preferences = preferences
        collections.ledger.allocate(installationID: identity, selectedSetID: collections.preferences.selectedSetID)
        lastSummary = nil; lastStickerAward = nil
        return save(local: false, forceWidgetActionInvalidation: true)
    }
    func portableExportData() throws -> Data {
        guard !savedHouseholdUnreadable else { throw PartyStoreExportError.savedHouseholdUnreadable }
        struct Export: Encodable {
            var version = 1; var exportedAt: Date; var tasks: [HouseholdTask]; var sessions: [PartySession]; var quickCompletions: [QuickCompletion]; var timingExclusions: [TimingEstimateExclusion]; var guestResetRoutine: GuestResetRoutine
            var groups: GroupState
            struct Award: Encodable { var stickerID: String; var awardedAt: Date; var recovered: Bool }
            struct Event: Encodable { var id: String; var earnedAt: Date; var preferredSetID: String }
            var awards: [Award]; var rewardEvents: [Event]; var showcaseUnlocks: [ShowcaseUnlock]; var favouriteStickerIDs: [String]; var points: Int
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Export(exportedAt: now(), tasks: tasks, sessions: sessions, quickCompletions: quickCompletions, timingExclusions: timingExclusions, guestResetRoutine: guestResetRoutine, groups: groupState, awards: stickerAwards.map { Export.Award(stickerID: $0.stickerID, awardedAt: $0.awardedAt, recovered: $0.recovered) }, rewardEvents: rewardEvents.map { Export.Event(id: $0.id, earnedAt: $0.earnedAt, preferredSetID: $0.preferredSetID) }, showcaseUnlocks: showcaseUnlocks, favouriteStickerIDs: collectionPreferences.favouriteStickerIDs, points: points))
    }

    /// Returns the exact bytes read from an unreadable saved household for recovery.
    /// This never rewrites or removes the source snapshot.
    func unreadableSnapshotRecoveryData() throws -> Data {
        guard let unreadableSnapshotBytes else { throw PartyStoreExportError.noUnreadableSnapshot }
        return unreadableSnapshotBytes
    }

    private static func stableOrder<T: Encodable>(_ value: T, after other: T) -> Bool {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let left = try? encoder.encode(value), let right = try? encoder.encode(other) else { return false }
        return right.lexicographicallyPrecedes(left)
    }
    /// All decoded remote families commit through one atomic snapshot write.
    @discardableResult func mergeRemoteHousehold(tasks: [HouseholdTask], sessions: [PartySession], quick: [QuickCompletion], events: [RewardEvent], awards: [StickerAward], showcases: [ShowcaseUnlock], timingExclusions: [TimingEstimateExclusion], guestResetRoutine: GuestResetRoutine?, sharedSettings: HouseholdSharedSettings? = nil, ledger: CollectionLedger? = nil, groups: GroupState? = nil, replacingGroupIDs: Set<UUID> = [], cycleSkips: [CycleSkip] = [], capturedIdeas: [CapturedIdea] = []) -> Bool {
        guard groups?.valid != false, !persistenceBlocked else { return false }
        guard tasks.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty && (1...240).contains($0.estimateMinutes) && (1...5).contains($0.biteEstimateMinutes) }),
              sessions.allSatisfy({ $0.elapsedSeconds.isFinite && $0.elapsedSeconds >= 0 && $0.work.allSatisfy { $0.durationSeconds.isFinite && $0.durationSeconds >= 0 } }),
              guestResetRoutine.map({ $0.id == "guest-reset" && $0.items.count <= 30 && [2,5,10,15,20,25,30].contains($0.budgetMinutes) }) ?? true else {
            notice = "The household update could not be read safely. Your saved household has been kept."; return false
        }
        if let groups {
            var combined = groupState
            combined.parties.removeAll { replacingGroupIDs.contains($0.groupID) }
            combined.merge(groups)
            guard combined.valid else { return false }
            if groupState != combined { groupState = combined }
        }
        stagingRemoteMerge = true
        merge(tasks: tasks, sessions: sessions, sharedSettings: sharedSettings, timingExclusions: timingExclusions, guestResetRoutine: guestResetRoutine, cycleSkips: cycleSkips, capturedIdeas: capturedIdeas)
        _ = mergeCollections(quick: quick, events: events, awards: awards, showcases: showcases, ledger: ledger)
        stagingRemoteMerge = false
        return save(local: false)
    }

    private func applySharedSettings(_ incoming: HouseholdSharedSettings?) {
        guard let incoming, incoming.version == 1,
              let style = incoming.validWrapUpStyle,
              incoming.updatedAt > sharedSettings.updatedAt else { return }
        sharedSettings = incoming
        settings.wrapUpStyle = style.rawValue
    }

}

extension PartyStore {
    func makeWatchSnapshot() -> WatchPartySnapshot {
        let publishedAt = now()
        let leaseToken = UUID().uuidString
        let leaseExpiry = publishedAt.addingTimeInterval(60)
        currentWatchActionLeaseToken = leaseToken
        currentWatchActionLeaseExpiresAt = leaseExpiry

        let blocked = lifecycleMutationBlocked || persistenceBlocked
        let currentPlan = currentPartyPlan(at: publishedAt)
        let selectedCard = selectedSuggestion(at: publishedAt).map(Self.watchCard)
        let planCards = currentPlan.items.map(Self.watchCard)
        let suggestion = planCards.first ?? selectedCard
        let activeParty = active
        let state: WatchPartyState
        let actions: [WatchPartyAction]
        if blocked {
            state = .blocked
            actions = [.refresh]
        } else if let activeParty {
            state = activeParty.paused ? .paused : .active
            var available: [WatchPartyAction] = [.refresh, .completeCurrent, .finishHere]
            if !activeParty.budgetPromptAcknowledged { available.append(.keepGoing) }
            available.append(activeParty.paused ? .resume : .pause)
            actions = activeParty.currentItem == nil ? [.refresh] : available
        } else if suggestion == nil {
            state = .empty
            actions = [.refresh]
        } else {
            state = .ready
            var available: [WatchPartyAction] = [.refresh, .start]
            if planningCandidates.count > 1 { available.append(.chooseNext) }
            actions = canStartPlanningParty ? available : available.filter { $0 != .start }
        }

        return WatchPartySnapshot(
            generation: watchGeneration,
            revision: watchRevision,
            publishedAt: publishedAt,
            expiresAt: publishedAt.addingTimeInterval(10 * 60),
            actionLeaseExpiresAt: blocked ? nil : leaseExpiry,
            state: state,
            partySize: (activeParty?.plan.size ?? planning.size).rawValue,
            partyMinutes: activeParty?.plan.minutes ?? planning.minutes,
            isMix: (activeParty?.plan.items.count ?? currentPlan.items.count) > 1,
            planSignature: activeParty == nil ? watchPlanSignature(currentPlan) : nil,
            planToken: activeParty == nil ? planning.planToken : nil,
            actionLeaseToken: blocked ? nil : leaseToken,
            suggestion: suggestion,
            lineup: activeParty?.plan.items.map(Self.watchCard) ?? planCards,
            activePartyID: activeParty?.id.uuidString,
            activeItem: activeParty?.currentItem.map(Self.watchCard),
            activeItemIndex: activeParty.map { $0.currentIndex + 1 },
            activeItemCount: activeParty?.plan.items.count,
            elapsedSeconds: activeParty.map { $0.elapsed(at: publishedAt) },
            timerUpdatedAt: activeParty.map { _ in publishedAt },
            timerPaused: activeParty?.paused,
            targetSeconds: activeParty.map { TimeInterval($0.plan.minutes * 60) },
            budgetAcknowledged: activeParty?.budgetPromptAcknowledged,
            allowedActions: actions,
            statusMessage: blocked ? (notice ?? "Changes are paused safely on the iPhone.") : nil
        )
    }

    func handleWatchCommand(_ command: WatchPartyCommand) -> WatchPartyCommandResult {
        guard command.schemaVersion == WatchPartyCommand.currentSchemaVersion,
              command.hasBoundedFields else {
            return persistWatchCommandRejection(command, status: .rejected,
                                                message: "Update Cleaning Party on both devices before using Watch controls.")
        }
        if command.action == .refresh {
            return WatchPartyCommandResult(commandID: command.id, status: .accepted,
                                           snapshot: makeWatchSnapshot(), message: nil)
        }
        guard command.generation == watchGeneration else {
            return WatchPartyCommandResult(commandID: command.id, status: .stale,
                                           snapshot: makeWatchSnapshot(), message: "Household state changed. Refresh the Watch.")
        }
        if let receipt = watchCommandReceipts.first(where: { $0.commandID == command.id }) {
            return watchResult(for: receipt, action: command.action)
        }
        guard !lifecycleMutationBlocked, !persistenceBlocked else {
            return WatchPartyCommandResult(commandID: command.id, status: .unavailable,
                                           snapshot: makeWatchSnapshot(), message: notice ?? "Changes are paused on the iPhone.")
        }
        let actionDate = now()
        guard command.expectedRevision == watchRevision,
              let expectedLease = command.actionLeaseToken,
              expectedLease == currentWatchActionLeaseToken,
              let leaseExpiry = currentWatchActionLeaseExpiresAt, leaseExpiry > actionDate,
              command.issuedAt <= actionDate.addingTimeInterval(15),
              command.issuedAt >= leaseExpiry.addingTimeInterval(-90) else {
            return persistWatchCommandRejection(command, status: .stale,
                                                message: "That view is out of date. Refresh it before trying again.")
        }

        switch command.action {
        case .refresh:
            return WatchPartyCommandResult(commandID: command.id, status: .accepted,
                                           snapshot: makeWatchSnapshot(), message: nil)
        case .chooseNext:
            let available = planningCandidates(at: actionDate)
            let currentPlan = currentPartyPlan(at: actionDate)
            guard active == nil, command.planToken == planning.planToken,
                  command.planSignature == watchPlanSignature(currentPlan) else {
                return persistWatchCommandRejection(command, status: .stale, message: "The suggested task changed. Refresh to see the latest one.")
            }
            guard available.count > 1 else {
                return persistWatchCommandRejection(command, status: .rejected, message: "There isn’t another task that fits this party size right now.")
            }
            return commitWatchCommand(command) { chooseNextPlanningSuggestion(from: available, at: actionDate) }
        case .start:
            let selectedPlan = currentPartyPlan(at: actionDate)
            guard active == nil, command.planToken == planning.planToken,
                  command.planSignature == watchPlanSignature(selectedPlan) else {
                return persistWatchCommandRejection(command, status: .stale, message: "The party plan changed. Refresh and check the task before starting.")
            }
            guard canStartPlanningParty else {
                return persistWatchCommandRejection(command, status: .rejected, message: "This plan can’t start on the iPhone right now.")
            }
            return commitWatchCommand(command) { start(selectedPlan) }
        case .pause, .resume, .completeCurrent, .finishHere, .keepGoing:
            guard let party = active, command.partyID == party.id.uuidString else {
                return persistWatchCommandRejection(command, status: .stale, message: "That party is no longer active. Refresh the Watch.")
            }
            guard command.taskID == nil || command.taskID == party.currentItem?.taskID else {
                return persistWatchCommandRejection(command, status: .stale, message: "The current task changed. Refresh before choosing an action.")
            }
            switch command.action {
            case .pause:
                guard !party.paused else { return persistWatchCommandRejection(command, status: .rejected, message: "This party is already paused.") }
                return commitWatchCommand(command) { setPaused(true) }
            case .resume:
                guard party.paused else { return persistWatchCommandRejection(command, status: .rejected, message: "This party is already running.") }
                return commitWatchCommand(command) { setPaused(false) }
            case .completeCurrent:
                guard party.currentItem != nil else { return persistWatchCommandRejection(command, status: .rejected, message: "There isn’t a current task to complete.") }
                return commitWatchCommand(command) { completeCurrent() }
            case .finishHere:
                return commitWatchCommand(command) { finish() }
            case .keepGoing:
                guard !party.budgetPromptAcknowledged,
                      party.elapsed(at: actionDate) >= Double(party.plan.minutes * 60) else {
                    return persistWatchCommandRejection(command, status: .stale, message: "The timer has changed.")
                }
                return commitWatchCommand(command) { acknowledgeBudgetPrompt() }
            default:
                return persistWatchCommandRejection(command, status: .rejected, message: "That action isn’t available during this party.")
            }
        }
    }

    private static func watchCard(_ item: PartyItem) -> WatchTaskCard {
        WatchTaskCard(taskID: String(item.taskID.prefix(200)), scope: item.scope.rawValue,
                      title: String(item.title.prefix(160)), estimateMinutes: item.estimateMinutes,
                      symbol: String(item.symbol.prefix(128)), firstAction: String(item.firstAction.prefix(280)),
                      stoppingPoint: String(item.stoppingPoint.prefix(280)),
                      steps: item.steps.prefix(6).map { String($0.prefix(140)) })
    }

    private func watchPlanSignature(_ plan: PartyPlan) -> String {
        let items = plan.items.map { item in
            "\(item.taskID.utf8.count):\(item.taskID):\(item.scope.rawValue):\(item.estimateMinutes)"
        }.joined(separator: "|")
        let source = "\(plan.size.rawValue):\(plan.minutes):\(items)"
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func commitWatchCommand(_ command: WatchPartyCommand, mutation: () -> Void) -> WatchPartyCommandResult {
        let initialRevision = watchRevision
        pendingWatchReceipt = WatchCommandReceipt(commandID: command.id, status: .accepted, recordedAt: now(),
                                                  revision: initialRevision + 1,
                                                  partyID: command.partyID.map { String($0.prefix(128)) },
                                                  taskID: command.taskID.map { String($0.prefix(200)) }, message: nil)
        defer { pendingWatchReceipt = nil }
        mutation()
        guard watchRevision > initialRevision,
              let receipt = watchCommandReceipts.first(where: { $0.commandID == command.id }) else {
            return WatchPartyCommandResult(commandID: command.id, status: .unavailable,
                                           snapshot: makeWatchSnapshot(), message: notice ?? "The iPhone couldn’t save that action.")
        }
        // Party actions use the phone's established local-only save path. Queue a
        // household sync after an accepted Watch action so completed history is
        // shared with the paired household member as it is from the iPhone UI.
        onLocalChange?()
        return watchResult(for: receipt, action: command.action)
    }

    private func watchResult(for receipt: WatchCommandReceipt, action: WatchPartyAction) -> WatchPartyCommandResult {
        var summary: WatchPartySummary?
        if receipt.status == .accepted, action == .finishHere || action == .completeCurrent,
           let partyID = receipt.partyID, let id = UUID(uuidString: partyID),
           let session = sessions.first(where: { $0.id == id && $0.endedAt <= receipt.recordedAt }),
           active?.id != id {
            let quietRewards = UserDefaults.standard.bool(forKey: PartyLocalKeys.quietRewards)
            summary = WatchPartySummary(elapsedSeconds: session.elapsedSeconds,
                                        completedTasks: session.work.filter(\.completed).count,
                                        hapticsEnabled: collectionPreferences.hapticsEnabled && !quietRewards)
            let eventID = "party-" + session.id.uuidString
            if collections.rewardEvents.contains(where: { $0.id == eventID }) {
                if let award = collections.stickerAwards.first(where: { $0.id == eventID }),
                   let sticker = CollectionCatalog.sticker(award.stickerID) {
                    summary?.sticker = WatchStickerReward(
                        imageName: sticker.imageName,
                        title: sticker.title,
                        showsArtwork: !quietRewards
                    )
                    summary?.savedRewardEnvelope = false
                } else {
                    summary?.savedRewardEnvelope = true
                }
            }
        }
        return WatchPartyCommandResult(commandID: receipt.commandID, status: receipt.status,
                                       snapshot: makeWatchSnapshot(), message: receipt.message, summary: summary)
    }

    private func persistWatchCommandRejection(_ command: WatchPartyCommand, status: WatchPartyCommandResult.Status,
                                              message: String) -> WatchPartyCommandResult {
        let initialRevision = watchRevision
        pendingWatchReceipt = WatchCommandReceipt(commandID: command.id, status: status, recordedAt: now(),
                                                  revision: initialRevision + 1,
                                                  partyID: command.partyID.map { String($0.prefix(128)) },
                                                  taskID: command.taskID.map { String($0.prefix(200)) }, message: message)
        defer { pendingWatchReceipt = nil }
        guard save(local: false),
              let receipt = watchCommandReceipts.first(where: { $0.commandID == command.id }) else {
            return WatchPartyCommandResult(commandID: command.id, status: .unavailable,
                                           snapshot: makeWatchSnapshot(), message: notice ?? "The iPhone couldn’t save that response.")
        }
        return WatchPartyCommandResult(commandID: command.id, status: receipt.status,
                                       snapshot: makeWatchSnapshot(), message: receipt.message)
    }
}

// MARK: - Task groups
extension PartyStore {
    // The existing CloudKit context includes the account, owner and zone. Keep
    // those raw identifiers out of party records, invitations and exports.
    var groupMemberID: String {
        GroupIdentity.id("member/" + (collections.cloudHousehold ?? installationID)).uuidString
    }
    var groupChoices: [HouseholdTask] {
        let existing = Set(tasks.map(\.id))
        return visibleTasks + TaskGroupTemplate.examples.filter { !existing.contains($0.id) }
    }

    func availableGroupTasks(_ template: TaskGroupTemplate) -> [HouseholdTask] {
        let choices = groupChoices
        return template.taskIDs.compactMap { id in choices.first { $0.id == id } }
    }

    @discardableResult
    func saveGroup(id: UUID?, name: String, taskIDs: [String]) -> Bool {
        guard !widgetMutationsBlocked else { return false }
        if let id, !groupState.templates.contains(where: { $0.id == id }) { return false }
        let available = Set(groupChoices.map(\.id))
        guard taskIDs.allSatisfy(available.contains) else { notice = "Remove unavailable tasks before saving."; return false }
        var seen = Set<String>()
        let ids = taskIDs.filter { seen.insert($0).inserted }
        let template = TaskGroupTemplate(id: id ?? UUID(), name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
                                         taskIDs: ids, updatedAt: nextGroupEdit(id))
        guard template.valid else { notice = "Give your group a name and choose 1 to 30 tasks."; return false }
        groupState.merge(GroupState(records: [template]))
        return save()
    }
    private func nextGroupEdit(_ id: UUID?) -> Date {
        let date = now()
        guard let previous = groupState.records.first(where: { $0.id == id }) else { return date }
        return max(date, previous.updatedAt.addingTimeInterval(0.001))
    }
    @discardableResult
    func removeGroup(id: UUID) -> Bool {
        guard !widgetMutationsBlocked, let existing = groupState.templates.first(where: { $0.id == id }) else { return false }
        let tombstone = TaskGroupTemplate(id: id, name: existing.name, taskIDs: existing.taskIDs, updatedAt: nextGroupEdit(id), deleted: true)
        groupState.merge(GroupState(records: [tombstone]))
        return save()
    }

    /// Construct a proposal, without publishing a celebration, check or reward.
    /// The caller supplies the original slot on retry, even after a lost response.
    func groupProposal(_ action: GroupAction, name: String, expectedSlot: UUID? = nil, scope: TaskScope = .full) throws -> GroupParty {
        guard !widgetMutationsBlocked else { throw GroupFailure.unavailable }
        let member = GroupMember(id: groupMemberID, name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50)))
        guard member.valid else { throw GroupFailure.invalid }
        let date = now()
        switch action {
        case .start(let groupID):
            if let expectedSlot, let winner = groupState.parties.first(where: { $0.id == expectedSlot }) { return winner }
            if let current = groupState.activeParty(for: groupID) { return current }
            guard let template = groupState.templates.first(where: { $0.id == groupID }) else { throw GroupFailure.missing }
            let choices = availableGroupTasks(template)
            guard choices.count == template.taskIDs.count else { throw GroupFailure.missing }
            let items = choices.map { task in
                return PartyLogic.item(task, scope: scope, sessions: sessions, exclusions: timingExclusions, overrides: localPlanningOverrides)
            }
            guard !items.isEmpty else { throw GroupFailure.empty }
            let party = GroupParty(groupID: groupID, generation: groupState.nextGeneration(for: groupID),
                                   name: template.name, items: items, startedAt: date, starter: member, members: [member])
            guard expectedSlot == nil || expectedSlot == party.id else { throw GroupFailure.closed }
            return party
        case .rerun(let sourceID):
            if let expectedSlot, let winner = groupState.parties.first(where: { $0.id == expectedSlot }) { return winner }
            guard let source = groupState.parties.first(where: { $0.id == sourceID }) else { throw GroupFailure.missing }
            if source.isActive { return source }
            if let current = groupState.activeParty(for: source.groupID) { return current }
            // Exactly that run again: its frozen task snapshot, not the
            // group's current template, so an edited or removed group can
            // still be repeated the way it actually happened.
            let party = GroupParty(groupID: source.groupID, generation: groupState.nextGeneration(for: source.groupID),
                                   name: source.name, items: source.items, startedAt: date, starter: member, members: [member])
            guard party.valid else { throw GroupFailure.invalid }
            guard expectedSlot == nil || expectedSlot == party.id else { throw GroupFailure.closed }
            return party
        case .join(let id), .complete(let id, _), .end(let id), .uncomplete(let id, _), .pauseHere(let id, _, _), .resumeItem(let id, _):
            guard var run = groupState.parties.first(where: { $0.id == id }) else { throw GroupFailure.missing }
            if case let .complete(_, taskID) = action, active?.plan.items.contains(where: { $0.taskID == taskID }) == true {
                throw GroupFailure.timed
            }
            try run.apply(action, by: member, at: date)
            return run
        }
    }

    // A tick in a group is a real untimed completion, using the same envelope
    // and points as the Tasks tick. No invented duration or extra end bonus.
    func groupReward(for completion: QuickCompletion) -> RewardEvent {
        RewardEvent(id: "quick-" + completion.id.uuidString, earnedAt: completion.completedAt,
                    preferredSetID: collectionPreferences.selectedSetID, originInstallationID: installationID)
    }

    @discardableResult
    func commitGroup(_ run: GroupParty, quick: QuickCompletion?, reward: RewardEvent?) -> Bool {
        guard !widgetMutationsBlocked, run.valid else { return false }
        var next = groupState
        next.merge(GroupState(records: [], parties: [run]))
        guard next.valid, next.parties.contains(run) else { return false }
        guard next != groupState else { return true }
        groupState = next
        if let quick, let reward, !quickCompletions.contains(where: { $0.id == quick.id }) {
            collections.quickCompletions.append(quick)
            collections.rewardEvents.append(reward)
            _ = collections.ledger.claim(eventID: reward.id, origin: installationID)
            collections.unlock(points: points, now: now())
        }
        return save()
    }

    /// Appends the undo of a group check's derived quick completion. The
    /// check itself is retracted in the party record; this unwinds the
    /// recurrence/points effect. Earned stickers are never clawed back.
    func appendGroupRetractionUndo(_ undo: QuickCompletion) {
        guard !persistenceBlocked,
              quickCompletions.contains(where: { $0.id == undo.undoneCompletionID }),
              !quickCompletions.contains(where: { $0.id == undo.id }),
              !quickCompletions.contains(where: { $0.undoneCompletionID == undo.undoneCompletionID }) else { return }
        collections.quickCompletions.append(undo)
        save()
    }

    func performLocalGroup(_ action: GroupAction, name: String) throws -> GroupParty {
        guard collections.cloudHousehold == nil else { throw GroupFailure.unavailable }
        var undoTarget: QuickCompletion?
        if case let .uncomplete(partyID, taskID) = action {
            undoTarget = groupState.parties.first(where: { $0.id == partyID })?.quickCompletion(for: taskID)
        }
        let result = try groupProposal(action, name: name)
        let quick: QuickCompletion?
        if case let .complete(_, taskID) = action { quick = result.quickCompletion(for: taskID) } else { quick = nil }
        guard commitGroup(result, quick: quick, reward: quick.map(groupReward)) else { throw GroupFailure.unsaved }
        if let undoTarget {
            appendGroupRetractionUndo(QuickCompletion(id: UUID(), taskID: undoTarget.taskID, title: undoTarget.title, completedAt: now(), undoneCompletionID: undoTarget.id))
        }
        return result
    }
}
