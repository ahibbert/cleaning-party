import CloudKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Independent records prevent one partner's session from replacing the other's.
@MainActor final class CloudSync: ObservableObject {
    static let containerID = "iCloud.com.aydinsareffhibbert.cleaningparty"
    @Published private(set) var status = "Choose a household to connect"
    @Published private(set) var busy = false
    @Published private(set) var connected = false
    @Published var pendingInvitation: CKShare.Metadata?
    @Published var shareToPresent: CKShare?
    var canInvite: Bool { context?.shared == false }
    var invitationJoinBlockReason: String? {
        if lifecycleLoadFailed { return "The saved household connection could not be read. Recover this device's connection before joining." }
        if lifecycle.operation != nil { return "A household change is still pending. Retry or finish it before joining." }
        return nil
    }
    var savedHouseholdKey: String? { context.map { householdKey($0) } }
    lazy var container = CKContainer(identifier: Self.containerID)
    private weak var store: PartyStore?
    var browsingGroups = false
    private var pendingChanges = false
    private let groupFixture: GroupTransport?
    private var accountObserver: NSObjectProtocol?
    private var debounce: Task<Void, Never>?
    private let defaults: UserDefaults
    private let storageRoot: URL
    private let testing: Bool
    private let contextKey = "cleaning-party-release-cloud-context-v3"
    private var context: Context?
    private var lifecycle = Lifecycle()
    private var connectionEpoch = UUID()
    private var accountSuspended = true
    private var preparingLifecycle = false
    var needsMutationFence: Bool { store.map { requiresMutationFence(for: $0) } ?? (lifecycle.operation != nil || lifecycleLoadFailed) }
    func requiresMutationFence(for store: PartyStore) -> Bool {
        lifecycle.operation != nil || lifecycleLoadFailed || store.collections.cloudHousehold != context.map { householdKey($0) }
    }
    private var lifecycleLoadFailed = false
    private var damagedRecoveryPrepared = false
    private var lifecycleURL: URL { storageRoot.appending(path: "release-connection-v3.json") }
    private struct Lifecycle: Codable {
        var context: Context?
        var operation: String?
        var retiredZoneNames: Set<String> = []
    }
    private struct Context: Codable, Equatable {
        var account: String
        var zoneName: String
        var owner: String
        var shared: Bool
        var zoneID: CKRecordZone.ID { .init(zoneName: zoneName, ownerName: owner) }
    }
    private enum SyncFailure: LocalizedError {
        case account, changedAccount, wrongContainer, writePermission, invalidRecord, localSave, tooLarge, atomicUnavailable, reservationConflict, fenced
        var errorDescription: String? {
            switch self {
            case .account: "Sign in to iCloud in Settings to connect your household."
            case .changedAccount: "This saved household belongs to another iCloud account. Sign back in to that account; your local data has been kept."
            case .wrongContainer: "This invitation belongs to another app."
            case .writePermission: "This household invitation needs permission to make changes. Ask the owner for a read and write invitation."
            case .invalidRecord: "A household record could not be read. Your local data has been kept."
            case .localSave: "The household could not be saved on this device. Your previous data has been kept."
            case .atomicUnavailable: "This household does not support safe collection transactions. Rewards remain banked on this device."
            case .reservationConflict: "A reserved sticker changed while this device was offline. Its revealed sticker is kept locally; reconnect to review recovery before spending that envelope."
            case .tooLarge: "This record is too large to sync. Your local data has been kept."
            case .fenced: "The household connection changed. This operation has stopped safely."
            }
        }
    }
    init(defaults: UserDefaults = .standard, storageRoot: URL = URL.applicationSupportDirectory.appending(path: "CleaningParty"), testing: Bool = false, groupFixture: GroupTransport? = nil) {
        self.groupFixture = testing ? groupFixture : nil
        self.defaults = defaults
        self.storageRoot = storageRoot; self.testing = testing
        if FileManager.default.fileExists(atPath: lifecycleURL.path) {
            do { lifecycle = try JSONDecoder().decode(Lifecycle.self, from: Data(contentsOf: lifecycleURL)); context = lifecycle.context }
            catch { lifecycleLoadFailed = true; status = "The saved connection could not be read. Sync is paused; the file has been kept." }
        }
        connected = context != nil
        if self.groupFixture != nil { accountSuspended = false }
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.connectionEpoch = UUID(); self.accountSuspended = true
                self.store?.lifecycleMutationBlocked = self.needsMutationFence || self.preparingLifecycle
                self.debounce?.cancel()
                self.status = "Checking the changed iCloud account · changes stay in the saved household"
                await self.refresh()
            }
        }
    }
    func bind(_ store: PartyStore) {
        guard self.store == nil else { return }
        self.store = store
        store.lifecycleMutationBlocked = needsMutationFence
        guard !lifecycleLoadFailed else { return }
        if lifecycle.operation == nil, let c = context, store.collections.cloudHousehold != householdKey(c) {
            do { var next = lifecycle; next.operation = "join"; try persistLifecycle(next) }
            catch { report(error); return }
        } else if context == nil, store.collections.cloudHousehold != nil {
            status = "This saved household has no connection. Export a copy, then clear the local list to start fresh. It will not be uploaded as a trial."
        }
        store.onLocalChange = { [weak self] in self?.scheduleSync() }
        if !testing, lifecycle.operation != nil { Task { await resumeLifecycle() } }
        else if !testing, context != nil { Task { await refresh() } }
        #if canImport(UIKit)
        if let invitation = PartyAppDelegate.pendingMetadata {
            pendingInvitation = invitation; PartyAppDelegate.pendingMetadata = nil
        }
        #endif
    }
    private func scheduleSync() {
        guard !testing, context != nil, lifecycle.operation == nil, !lifecycleLoadFailed else { return }
        pendingChanges = true
        guard !accountSuspended else { status = "Changes saved in this household · connect to iCloud to sync"; return }
        status = "Changes saved on this device · syncing soon"
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }
    private func accountID() async throws -> String {
        guard try await container.accountStatus() == .available else { throw SyncFailure.account }
        return try await container.userRecordID().recordName
    }
    private func database(_ c: Context) -> CKDatabase { c.shared ? container.sharedCloudDatabase : container.privateCloudDatabase }
    private func saveContext(_ value: Context) throws {
        var next = lifecycle; next.context = value; next.operation = nil
        try persistLifecycle(next)
    }
    private func persistLifecycle(_ value: Lifecycle) throws {
        try FileManager.default.createDirectory(at: lifecycleURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: lifecycleURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        lifecycle = value; context = value.context; connected = value.context != nil
        connectionEpoch = UUID()
        store?.lifecycleMutationBlocked = needsMutationFence
    }
    private func checkConnection(_ c: Context) throws {
        guard !lifecycleLoadFailed, !accountSuspended, lifecycle.operation == nil, context == c,
              store?.collections.cloudHousehold == householdKey(c) else { throw SyncFailure.fenced }
    }
    /// Explicit action: an existing owner's zone takes precedence over local trial data.
    func createOrReconnect() async {
        guard !busy, !lifecycleLoadFailed, lifecycle.operation == nil, context == nil, let store else { return }
        guard store.active == nil else { status = "Wrap up your current party before connecting a household."; return }
        guard !testing else { status = "Sharing is unavailable in the isolated UI test."; return }
        guard store.collections.cloudHousehold == nil else { status = "Export or clear the disconnected saved household before creating another."; return }
        store.lifecycleMutationBlocked = true
        defer { store.lifecycleMutationBlocked = needsMutationFence || preparingLifecycle }
        busy = true; defer { busy = false }
        let epoch = connectionEpoch
        do {
            let account = try await accountID()
            guard connectionEpoch == epoch else { throw SyncFailure.fenced }
            accountSuspended = false
            let db = container.privateCloudDatabase
            let zones = try await db.allRecordZones()
            guard connectionEpoch == epoch else { throw SyncFailure.fenced }
            let found = zones.filter { $0.zoneID.zoneName.hasPrefix("CleaningPartyRelease3-") && !lifecycle.retiredZoneNames.contains($0.zoneID.zoneName) }.sorted { $0.zoneID.zoneName < $1.zoneID.zoneName }.first
            let zone = found ?? CKRecordZone(zoneName: "CleaningPartyRelease3-" + UUID().uuidString)
            let existing = found != nil
            // Journal the exact new generation before creating it. A lost response
            // cannot lead to a second household or upload a different local list.
            let c = Context(account: account, zoneName: zone.zoneID.zoneName, owner: zone.zoneID.ownerName, shared: false)
            var transition = lifecycle; transition.context = c; transition.operation = "connect"
            try persistLifecycle(transition)
            if !existing { _ = try await db.save(zone) }
            guard lifecycle.context == c, lifecycle.operation == "connect" else { throw SyncFailure.fenced }
            var promoteTrial = !existing
            if existing {
                let remote = try await readAll(c)
                guard lifecycle.context == c, lifecycle.operation == "connect" else { throw SyncFailure.fenced }
                promoteTrial = CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: remote.map(\.recordType))
                if !promoteTrial {
                    try backupTrial(store)
                    try replace(from: remote, store: store, householdKey: householdKey(c))
                }
            }
            if store.collections.cloudHousehold != householdKey(c) {
                try backupTrial(store)
                guard store.prepareCloudHousehold(householdKey(c), promoteTrial: promoteTrial) else { throw SyncFailure.localSave }
            }
            try saveContext(c)
            status = "Household connected"
        } catch { report(error); return }
        // Run after releasing the busy flag rather than starting a second operation.
        busy = false
        await refresh()
    }
    func refresh() async {
        guard !testing else { return }
        if lifecycle.operation != nil { await resumeLifecycle(); return }
        guard !busy, let c = context, let store else { return }
        guard store.collections.cloudHousehold == householdKey(c) else { report(SyncFailure.fenced); return }
        busy = true
        let epoch = connectionEpoch
        pendingChanges = false
        defer {
            busy = false
            if lifecycle.operation != nil { Task { await resumeLifecycle() } }
            else if pendingChanges { pendingChanges = false; scheduleSync() }
        }
        do {
            guard try await accountID() == c.account else { throw SyncFailure.changedAccount }
            guard epoch == connectionEpoch else { throw SyncFailure.fenced }
            accountSuspended = false
            try checkConnection(c)
            store.lifecycleMutationBlocked = preparingLifecycle
            status = "Syncing your household…"
            let records = try await readAll(c)
            try checkConnection(c)
            try merge(from: records, store: store)
            guard try await accountID() == c.account else { throw SyncFailure.changedAccount }
            try checkConnection(c)
            var byName = Dictionary(uniqueKeysWithValues: records.map { ($0.recordID.recordName, $0) })
            // Snapshot after download merge. New local changes during await are picked up here.
            let tasks = store.tasks, sessions = store.sessions
            for task in tasks {
                try checkConnection(c)
                let name = "task-" + task.id
                if let existing = byName[name], let remote = try decodeTask(existing), !taskWins(task, over: remote) { continue }
                let record = byName[name] ?? CKRecord(recordType: "CPTask", recordID: .init(recordName: name, zoneID: c.zoneID))
                record["payload"] = try payload(task)
                record["modifiedAt"] = task.updatedAt as CKRecordValue
                let saved = try await saveResolving(record, db: database(c), store: store)
                try checkConnection(c)
                byName[name] = saved
            }
            for session in sessions where session.correctedTimingID != nil || (session.elapsedSeconds <= 0 && !session.work.contains(where: \.completed)) {
                try checkConnection(c)
                let name = "session-" + session.id.uuidString
                guard byName[name] == nil else { continue }
                let record = CKRecord(recordType: "CPSession", recordID: .init(recordName: name, zoneID: c.zoneID))
                record["payload"] = try payload(session)
                record["modifiedAt"] = session.endedAt as CKRecordValue
                byName[name] = try await saveResolving(record, db: database(c), store: store)
            }
            try await syncSupport(c, store: store, records: byName)
            try await syncCollections(c, store: store, records: byName)
            try await syncGroups(c, store: store, records: byName)
            try checkConnection(c)
            status = pendingChanges ? "More changes saved on this device · syncing soon" : "Household up to date"
        } catch { report(error) }
    }
    private func payload<T: Encodable>(_ value: T) throws -> CKRecordValue {
        let data = try JSONEncoder().encode(value)
        guard data.count < 750_000 else { throw SyncFailure.tooLarge }
        return data as CKRecordValue
    }
    /// Fetch the complete current zone, using page tokens only within this pass.
    /// This avoids persisting a token ahead of the durable local data.
    private func readAll(_ c: Context) async throws -> [CKRecord] {
        var token: CKServerChangeToken?, records: [CKRecord.ID: CKRecord] = [:]
        var more = true
        while more {
            let page = try await database(c).recordZoneChanges(inZoneWith: c.zoneID, since: token)
            for (id, result) in page.modificationResultsByID { records[id] = try result.get().record }
            for deletion in page.deletions { records.removeValue(forKey: deletion.recordID) }
            token = page.changeToken; more = page.moreComing
        }
        return Array(records.values)
    }
    private func decodeTask(_ r: CKRecord) throws -> HouseholdTask? {
        guard r.recordType == "CPTask" else { return nil }
        guard let data = r["payload"] as? Data else { throw SyncFailure.invalidRecord }
        let task = try JSONDecoder().decode(HouseholdTask.self, from: data)
        guard r.recordID.recordName == "task-" + task.id else { throw SyncFailure.invalidRecord }
        return task
    }
    private func decode(_ records: [CKRecord]) throws -> ([HouseholdTask], [PartySession]) {
        var tasks: [HouseholdTask] = [], sessions: [PartySession] = []
        for r in records {
            if let task = try decodeTask(r) { tasks.append(task) }
            if r.recordType == "CPSession" {
                guard let data = r["payload"] as? Data else { throw SyncFailure.invalidRecord }
                let value = try JSONDecoder().decode(PartySession.self, from: data)
                guard r.recordID.recordName == "session-" + value.id.uuidString else { throw SyncFailure.invalidRecord }
                sessions.append(value)
            }
        }
        return (tasks, sessions)
    }
    private func merge(from records: [CKRecord], store: PartyStore) throws {
        let (tasks, sessions) = try decode(records)
        let support = try decodeSupport(records)
        let incoming = try decodeCollectionRecords(records)
        let groups = try decodeGroups(records)
        let sharedSettings = decodeSharedSettings(records)
        let divergent = store.groupState.divergentGroups(from: groups)
        // A second client can win a slot before trial promotion. Retain the
        // divergent trial on disk, then use only the confirmed cloud lineage.
        if !divergent.isEmpty { try backupTrial(store) }
        guard store.mergeRemoteHousehold(tasks: tasks, sessions: sessions, quick: incoming.quick, events: incoming.events,
            awards: incoming.awards, showcases: incoming.showcases, timingExclusions: support.exclusions, guestResetRoutine: support.routine, sharedSettings: sharedSettings, groups: groups, replacingGroupIDs: divergent, cycleSkips: support.skips, capturedIdeas: support.ideas) else { throw SyncFailure.localSave }
    }
    private func replace(from records: [CKRecord], store: PartyStore, householdKey: String) throws {
        // Decode and validate *all* record families before changing any store field.
        let (tasks, sessions) = try decode(records)
        let incoming = try decodeCollectionRecords(records)
        let support = try decodeSupport(records)
        let sharedSettings = decodeSharedSettings(records)
        guard store.replaceHousehold(tasks: tasks, sessions: sessions, sharedSettings: sharedSettings,
            quickCompletions: incoming.quick, rewardEvents: incoming.events,
            stickerAwards: incoming.awards, showcaseUnlocks: incoming.showcases,
            ledger: incoming.ledger, householdKey: householdKey,
            timingExclusions: support.exclusions, guestResetRoutine: support.routine ?? GuestResetRoutine(), groups: try decodeGroups(records), cycleSkips: support.skips, capturedIdeas: support.ideas) else { throw SyncFailure.localSave }
    }
    private func decodeSupport(_ records: [CKRecord]) throws -> (exclusions: [TimingEstimateExclusion], routine: GuestResetRoutine?, skips: [CycleSkip], ideas: [CapturedIdea]) {
        let exclusions = try collectionValues(TimingEstimateExclusion.self, recordType: "CPTimingEstimateExclusion", prefix: "estimate-", records: records)
        let skips = try collectionValues(CycleSkip.self, recordType: "CPCycleSkip", prefix: "skip-", records: records)
        let ideas = try collectionValues(CapturedIdea.self, recordType: "CPCapturedIdea", prefix: "idea-", records: records)
        guard ideas.allSatisfy({ !$0.title.isEmpty && $0.title.count <= 120 }) else { throw SyncFailure.invalidRecord }
        let routines = try collectionValues(GuestResetRoutine.self, recordType: "CPGuestResetRoutine", prefix: "routine-", records: records)
        guard routines.count <= 1, routines.allSatisfy({ $0.id == "guest-reset" && $0.items.count <= 30 && [2,5,10,15,20,25,30].contains($0.budgetMinutes) }) else { throw SyncFailure.invalidRecord }
        return (exclusions, routines.first, skips, ideas)
    }
    /// Missing, malformed, legacy and unknown-version records are ignored so
    /// old households and clients keep their current default/local choice.
    private func decodeSharedSettings(_ records: [CKRecord]) -> HouseholdSharedSettings? {
        Self.decodeSharedSettingRecord(records.first(where: { $0.recordType == "CPHouseholdSetting" && $0.recordID.recordName == "household-setting" }))
    }
    static func decodeSharedSettingRecord(_ record: CKRecord?) -> HouseholdSharedSettings? {
        guard let record, record.recordType == "CPHouseholdSetting", record.recordID.recordName == "household-setting",
              let data = record["payload"] as? Data,
              let value = try? JSONDecoder().decode(HouseholdSharedSettings.self, from: data),
              value.version == 1, value.validWrapUpStyle != nil else { return nil }
        return value
    }
    private func syncSupport(_ c: Context, store: PartyStore, records: [String: CKRecord]) async throws {
        let db = database(c)
        let sharedName = "household-setting"
        let shared = store.sharedSettings
        if shared.updatedAt > Date(timeIntervalSince1970: 0),
           let remote = decodeSharedSettings(records.filter { $0.key == sharedName }.map(\.value)),
           remote.updatedAt >= shared.updatedAt {
            // The fetch merge already applied a strictly newer remote value.
        } else if shared.updatedAt > Date(timeIntervalSince1970: 0) {
            try checkConnection(c)
            let record = records[sharedName] ?? CKRecord(recordType: "CPHouseholdSetting", recordID: .init(recordName: sharedName, zoneID: c.zoneID))
            record["payload"] = try payload(shared); record["modifiedAt"] = shared.updatedAt as CKRecordValue
            do { _ = try await db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged {
                guard let server = error.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else { throw error }
                if let data = server["payload"] as? Data,
                   let remote = try? JSONDecoder().decode(HouseholdSharedSettings.self, from: data),
                   remote.version == 1, remote.validWrapUpStyle != nil, remote.updatedAt > shared.updatedAt {
                    store.merge(tasks: [], sessions: [], sharedSettings: remote)
                } else {
                    server["payload"] = record["payload"]; server["modifiedAt"] = record["modifiedAt"]
                    _ = try await db.save(server)
                }
            }
            try checkConnection(c)
        }
        for event in store.timingExclusions {
            try checkConnection(c)
            let name = "estimate-" + event.id.uuidString
            guard records[name] == nil else { continue }
            let record = CKRecord(recordType: "CPTimingEstimateExclusion", recordID: .init(recordName: name, zoneID: c.zoneID))
            record["payload"] = try payload(event); record["modifiedAt"] = event.createdAt as CKRecordValue
            do { _ = try await db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged { /* immutable ID already saved */ }
            try checkConnection(c)
        }
        for skip in store.cycleSkips {
            try checkConnection(c)
            let name = "skip-" + skip.id.uuidString
            guard records[name] == nil else { continue }
            let record = CKRecord(recordType: "CPCycleSkip", recordID: .init(recordName: name, zoneID: c.zoneID))
            record["payload"] = try payload(skip); record["modifiedAt"] = skip.skippedAt as CKRecordValue
            do { _ = try await db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged { /* immutable ID already saved */ }
            try checkConnection(c)
        }
        for idea in store.capturedIdeas {
            try checkConnection(c)
            let name = "idea-" + idea.id.uuidString
            if let existing = records[name], let data = existing["payload"] as? Data,
               let remote = try? JSONDecoder().decode(CapturedIdea.self, from: data) {
                // Ideas progress (open -> dismissed/converted); only upload
                // when this device's copy is further along than the server's.
                guard idea.progressed(over: remote) else { continue }
                existing["payload"] = try payload(idea); existing["modifiedAt"] = Date() as CKRecordValue
                do { _ = try await db.save(existing) }
                catch let error as CKError where error.code == .serverRecordChanged {
                    if let server = error.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord,
                       let serverData = server["payload"] as? Data,
                       let serverIdea = try? JSONDecoder().decode(CapturedIdea.self, from: serverData) {
                        store.merge(tasks: [], sessions: [], sharedSettings: nil, capturedIdeas: [serverIdea])
                    }
                }
                try checkConnection(c)
                continue
            }
            guard records[name] == nil else { continue }
            let record = CKRecord(recordType: "CPCapturedIdea", recordID: .init(recordName: name, zoneID: c.zoneID))
            record["payload"] = try payload(idea); record["modifiedAt"] = idea.createdAt as CKRecordValue
            do { _ = try await db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged { /* immutable ID already saved */ }
            try checkConnection(c)
        }
        let routine = store.guestResetRoutine, name = "routine-guest-reset"
        let record = records[name] ?? CKRecord(recordType: "CPGuestResetRoutine", recordID: .init(recordName: name, zoneID: c.zoneID))
        if let data = record["payload"] as? Data {
            let remote = try JSONDecoder().decode(GuestResetRoutine.self, from: data)
            guard routine.supersedes(remote) else { return }
        }
        try checkConnection(c)
        record["payload"] = try payload(routine); record["modifiedAt"] = routine.updatedAt as CKRecordValue
        do { _ = try await db.save(record) }
        catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord,
                  let data = server["payload"] as? Data else { throw error }
            let remote = try JSONDecoder().decode(GuestResetRoutine.self, from: data)
            try checkConnection(c)
            if remote.supersedes(routine) { store.merge(tasks: [], sessions: [], sharedSettings: nil, guestResetRoutine: remote) }
            else { server["payload"] = record["payload"]; server["modifiedAt"] = record["modifiedAt"]; _ = try await db.save(server) }
        }
        try checkConnection(c)
    }
    private func saveResolving(_ record: CKRecord, db: CKDatabase, store: PartyStore) async throws -> CKRecord {
        do { return try await db.save(record) }
        catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord else { throw error }
            if record.recordType == "CPSession" { return server } // immutable, same UUID
            guard let c = context else { throw SyncFailure.fenced }; try checkConnection(c)
            guard let localTask = try decodeTask(record), let remoteTask = try decodeTask(server) else { throw SyncFailure.invalidRecord }
            if !taskWins(localTask, over: remoteTask) {
                store.merge(tasks: [remoteTask], sessions: [], sharedSettings: nil)
                if store.notice != nil { throw SyncFailure.localSave }
                return server
            }
            server["payload"] = record["payload"]; server["modifiedAt"] = record["modifiedAt"]
            return try await db.save(server) // one bounded conflict retry
        }
    }
    private func taskWins(_ value: HouseholdTask, over other: HouseholdTask) -> Bool {
        if value.updatedAt != other.updatedAt { return value.updatedAt > other.updatedAt }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let lhs = try? encoder.encode(value), let rhs = try? encoder.encode(other) else { return false }
        return rhs.lexicographicallyPrecedes(lhs)
    }
    func prepareShare() async {
        guard !testing else { return }
        guard !busy, let c = context, !c.shared else { return }
        await refresh()
        guard status == "Household up to date" else { return }
        busy = true; defer { busy = false }
        do {
            guard try await accountID() == c.account else { throw SyncFailure.changedAccount }
            try checkConnection(c)
            let db = database(c)
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: c.zoneID)
            do { shareToPresent = try await db.record(for: id) as? CKShare }
            catch let error as CKError where error.code == .unknownItem {
                let share = CKShare(recordZoneID: c.zoneID)
                share[CKShare.SystemFieldKey.title] = "Cleaning Party household" as CKRecordValue
                share.publicPermission = .none
                shareToPresent = try await db.save(share) as? CKShare
            }
            try checkConnection(c)
        } catch { report(error) }
    }
    func acceptInvitation() async {
        if let reason = invitationJoinBlockReason { status = reason; return }
        guard !testing else { return }
        guard !busy, let metadata = pendingInvitation, let store else { return }
        guard store.active == nil else { status = "Wrap up your current party before joining another household."; return }
        store.lifecycleMutationBlocked = true
        defer { store.lifecycleMutationBlocked = needsMutationFence || preparingLifecycle }
        busy = true; defer { busy = false }
        let epoch = connectionEpoch
        do {
            guard metadata.containerIdentifier == Self.containerID else { throw SyncFailure.wrongContainer }
            guard metadata.participantPermission == .readWrite else { throw SyncFailure.writePermission }
            let account = try await accountID()
            let accepted = try await container.accept(metadata)
            guard connectionEpoch == epoch else { throw SyncFailure.fenced }
            let zone = accepted.recordID.zoneID
            let c = Context(account: account, zoneName: zone.zoneName, owner: zone.ownerName, shared: true)
            guard c.zoneName.hasPrefix("CleaningPartyRelease3-"), !lifecycle.retiredZoneNames.contains(c.zoneName) else { throw SyncFailure.invalidRecord }
            var transition = lifecycle; transition.context = c; transition.operation = "join"
            try persistLifecycle(transition)
            let records = try await readAll(c)
            guard lifecycle.context == c, lifecycle.operation == "join" else { throw SyncFailure.fenced }
            try backupTrial(store)
            try replace(from: records, store: store, householdKey: householdKey(c))
            try saveContext(c)
            pendingInvitation = nil
            status = "You joined the household"
        } catch { report(error) }
    }
    private func backupTrial(_ store: PartyStore) throws {
        let folder = backupFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.trialBackupData().write(to: folder.appending(path: UUID().uuidString + ".json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func householdKey(_ c: Context) -> String { c.account + "/" + c.owner + "/" + c.zoneName }
    private func collectionValues<T: Decodable & Identifiable>(_ type: T.Type, recordType: String, prefix: String, records: [CKRecord]) throws -> [T] {
        try records.filter { $0.recordType == recordType }.map { record in
            guard let data = record["payload"] as? Data else { throw SyncFailure.invalidRecord }
            let value = try JSONDecoder().decode(T.self, from: data)
            guard record.recordID.recordName == prefix + String(describing: value.id) else { throw SyncFailure.invalidRecord }
            return value
        }
    }
    private struct CollectionRecords {
        let quick: [QuickCompletion]
        let events: [RewardEvent]
        let awards: [StickerAward]
        let showcases: [ShowcaseUnlock]
        let ledger: CollectionLedger?
    }
    private func decodeCollectionRecords(_ records: [CKRecord]) throws -> CollectionRecords {
        let quick = try collectionValues(QuickCompletion.self, recordType: "CPQuickCompletion", prefix: "quick-", records: records)
        let events = try collectionValues(RewardEvent.self, recordType: "CPRewardEvent", prefix: "reward-", records: records)
        let awards = try collectionValues(StickerAward.self, recordType: "CPStickerAward", prefix: "award-", records: records)
        let showcases = try collectionValues(ShowcaseUnlock.self, recordType: "CPShowcaseUnlock", prefix: "showcase-", records: records)
        let ledgerRecords = records.filter { $0.recordType == "CPCollectionLedger" }
        guard ledgerRecords.count <= 1 else { throw SyncFailure.invalidRecord }
        let ledger = try ledgerRecords.first.map { record -> CollectionLedger in
            guard record.recordID.recordName == CollectionLedger.recordName,
                  let data = record["payload"] as? Data else { throw SyncFailure.invalidRecord }
            return try JSONDecoder().decode(CollectionLedger.self, from: data)
        }
        return CollectionRecords(quick: quick, events: events, awards: awards, showcases: showcases, ledger: ledger)
    }
    private func mergeCollectionRecords(_ records: [CKRecord], store: PartyStore) throws {
        let incoming = try decodeCollectionRecords(records)
        // The ledger is applied only after pending local consumes have been checked
        // against its current server generation, never over an offline reveal.
        guard store.mergeCollections(quick: incoming.quick, events: incoming.events, awards: incoming.awards, showcases: incoming.showcases) else { throw SyncFailure.localSave }
    }
    /// One CAS generation covers allocation, surrender, envelope ownership, source
    /// records and awards. A conflict gets one fresh fetch/replan; then stays pending.
    private func syncCollections(_ c: Context, store: PartyStore, records: [String: CKRecord], allowRetry: Bool = true) async throws {
        try checkConnection(c)
        let db = database(c)
        let zone = try await db.recordZone(for: c.zoneID)
        try checkConnection(c)
        guard zone.capabilities.contains(.atomic) else { throw SyncFailure.atomicUnavailable }
        let ledgerID = CKRecord.ID(recordName: CollectionLedger.recordName, zoneID: c.zoneID)
        for attempt in 0..<1 {
            guard try await accountID() == c.account else { throw SyncFailure.changedAccount }
            try checkConnection(c)
            let record: CKRecord
            do { record = try await db.record(for: ledgerID) }
            catch let error as CKError where error.code == .unknownItem { record = CKRecord(recordType: "CPCollectionLedger", recordID: ledgerID) }
            try checkConnection(c)
            guard record.recordType == "CPCollectionLedger" else { throw SyncFailure.invalidRecord }
            var ledger: CollectionLedger
            if let data = record["payload"] as? Data { ledger = try JSONDecoder().decode(CollectionLedger.self, from: data) }
            else if record.recordChangeTag == nil { ledger = CollectionLedger() }
            else { throw SyncFailure.invalidRecord }
            var state = store.collections
            if state.pendingTrialPromotion {
                if record.recordChangeTag == nil { ledger = state.ledger }
                else if ledger.bootstrapInstallationID != store.installationID { throw SyncFailure.reservationConflict }
            }
            let identity = store.installationID
            // Quarantine recovered reservations before planning, without changing
            // any already revealed local art. All other consumes stay dependency-bound.
            for award in state.stickerAwards where !award.recovered && award.installationID == identity && !state.quarantinedReservationIDs.contains(award.reservationID) {
                if ledger.reservations[award.stickerID]?.recovered == true {
                    guard store.quarantineReservations([award.reservationID]) else { throw SyncFailure.localSave }
                    state.quarantinedReservationIDs.insert(award.reservationID)
                }
            }
            for id in state.surrenderedReservationIDs {
                // A consumed reservation must never be surrendered. Its tombstone
                // remains harmless and a replacement ID cannot match it.
                _ = ledger.release(reservationID: id, origin: identity)
            }
            var recovered: [StickerAward] = []
            for lost in state.pendingRecoveryInstallationIDs where lost != identity {
                recovered += ledger.recover(installationID: lost, now: Date())
            }
            // Recovery is bounded by the catalogue slots; include every promoted
            // award in this CAS before any backlog can fill the transaction.
            state.stickerAwards += recovered
            let units = CollectionBatchPlanner.units(sessions: store.sessions, state: state, known: Set(records.keys), ledger: ledger)
            let recoveryUnits = units.filter { $0.id.hasPrefix("recovered:") }
            let batch = CollectionBatchPlanner.next(recoveryUnits + units.filter { !$0.id.hasPrefix("recovered:") })
            let selected = units.filter { batch.unitIDs.contains($0.id) }
            let selectedEvents = Set(selected.compactMap(\.eventID))
            let selectedAwards = Set(selected.compactMap(\.awardID))
            for event in state.rewardEvents where selectedEvents.contains(event.id) {
                _ = ledger.claim(eventID: event.id, origin: event.originInstallationID ?? identity)
            }
            for award in state.stickerAwards where !award.recovered && selectedAwards.contains(award.id) {
                guard ledger.consume(award, origin: identity) else { throw SyncFailure.reservationConflict }
            }
            if !state.reservationsPaused { ledger.allocate(installationID: identity, selectedSetID: state.preferences.selectedSetID) }
            var savingByName: [String: CKRecord] = [record.recordID.recordName: record]
            func append<T: Encodable>(_ value: T, type: String, name: String) throws {
                guard batch.recordNames.contains(name), savingByName[name] == nil else { return }
                if let existing = records[name] { savingByName[name] = existing; return }
                let item = CKRecord(recordType: type, recordID: .init(recordName: name, zoneID: c.zoneID))
                item["payload"] = try payload(value); savingByName[name] = item
            }
            for session in store.sessions { try append(session, type: "CPSession", name: "session-" + session.id.uuidString) }
            for quick in state.quickCompletions { try append(quick, type: "CPQuickCompletion", name: "quick-" + quick.id.uuidString) }
            for event in state.rewardEvents { try append(event, type: "CPRewardEvent", name: "reward-" + event.id) }
            for award in state.stickerAwards { try append(award, type: "CPStickerAward", name: "award-" + award.id) }
            for unlock in state.showcaseUnlocks { try append(unlock, type: "CPShowcaseUnlock", name: "showcase-" + unlock.id) }
            // A missing dependency indicates corrupt local state, never permission
            // to publish its event or award without the immutable source.
            guard batch.recordNames.isSubset(of: Set(savingByName.keys)) else { throw SyncFailure.invalidRecord }
            let saving = Array(savingByName.values)
            record["payload"] = try payload(ledger)
            guard saving.count <= 350 else { throw SyncFailure.tooLarge }
            do {
                let result = try await db.modifyRecords(saving: saving, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
                try checkConnection(c)
                let failures = result.saveResults.values.compactMap { result -> Error? in
                    if case .failure(let error) = result { return error }; return nil
                }
                if let conflict = failures.first(where: { ($0 as? CKError)?.code == .serverRecordChanged }) { throw conflict }
                if let failure = failures.first { throw failure }
                guard store.applyConfirmedLedger(ledger, recovered: recovered) else { throw SyncFailure.localSave }
                if batch.hasMore { pendingChanges = true }
                return
            } catch {
                let ck = error as? CKError
                let nested = ck?.partialErrorsByItemID?.values.compactMap { $0 as? CKError } ?? []
                let conflict = ck?.code == .serverRecordChanged || ck?.code == .batchRequestFailed || nested.contains { $0.code == .serverRecordChanged || $0.code == .batchRequestFailed }
                if attempt == 0 && allowRetry && conflict {
                    // The previous response might have been lost after a success.
                    // Read immutable IDs too, so retry never replaces their content.
                    let fresh = try await readAll(c)
                    try checkConnection(c)
                    try mergeCollectionRecords(fresh, store: store)
                    let latest = Dictionary(uniqueKeysWithValues: fresh.map { ($0.recordID.recordName, $0) })
                    return try await retryCollectionSync(c, store: store, records: latest)
                }
                throw error
            }
        }
    }
    private func retryCollectionSync(_ c: Context, store: PartyStore, records: [String: CKRecord]) async throws {
        // Explicit second attempt uses the same implementation with retry disabled.
        try await syncCollections(c, store: store, records: records, allowRetry: false)
    }
    func recoverInstallation(_ installationID: String) async {
        guard let store, connected, !busy else { return }
        store.requestRecovery(installationID: installationID)
        await refresh()
    }
    var isMember: Bool { context?.shared == true }
    var pendingLifecycleAction: String? { lifecycle.operation }
    private var backupFolder: URL { storageRoot.appending(path: "BeforeJoining") }
    var hasDamagedConnection: Bool { lifecycleLoadFailed }
    var recoveryIsPrepared: Bool { damagedRecoveryPrepared }
    func prepareDamagedConnectionRecovery() async {
        guard lifecycleLoadFailed, let store, !damagedRecoveryPrepared else { return }
        do {
            // Capture the complete local snapshot first, including any active or
            // paused party. Recovery never turns that work into a session/reward.
            try backupTrial(store)
            let damaged = try Data(contentsOf: lifecycleURL)
            try damaged.write(to: backupFolder.appending(path: "damaged-connection-" + UUID().uuidString + ".json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            damagedRecoveryPrepared = true
        } catch { report(error) }
    }
    func cancelDamagedConnectionRecovery() { damagedRecoveryPrepared = false }
    func recoverDamagedConnection() async {
        guard lifecycleLoadFailed, damagedRecoveryPrepared, let store else { return }
        do {
            var next = Lifecycle(); next.operation = "resetLocal"
            try persistLifecycle(next)
            damagedRecoveryPrepared = false
            lifecycleLoadFailed = false
            await resumeLifecycle()
        } catch { report(error) }
    }
    func retainedBackups() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func deleteRetainedBackup(_ url: URL) throws {
        guard url.deletingLastPathComponent().standardizedFileURL == backupFolder.standardizedFileURL, url.pathExtension == "json" else { throw SyncFailure.invalidRecord }
        try FileManager.default.removeItem(at: url)
    }
    func shareManagementFailed(_ error: Error) { report(error) }
    func shareManagementChanged() { shareToPresent = nil; Task { await refresh() } }
    /// The journal is durable before detachment; every sync continuation checks it.
    func beginLifecycle(_ operation: String) async {
        guard !preparingLifecycle, !lifecycleLoadFailed, lifecycle.operation == nil, let store else { return }
        guard ["disconnect", "resetLocal", "leave", "delete", "stopSharing"].contains(operation) else { return }
        guard store.active == nil else { status = "Finish or wrap up your current party before changing households."; return }
        guard operation != "leave" || isMember, operation != "delete" || canInvite,
              operation != "stopSharing" || canInvite else { return }
        preparingLifecycle = true; defer { preparingLifecycle = false }
        store.lifecycleMutationBlocked = true
        do {
            if ["disconnect", "leave", "delete"].contains(operation), connected, !busy, !accountSuspended {
                // Tombstones are durable before the bounded online CAS attempt.
                // If offline, old pools stay in the retained archive and never
                // become spendable inventory in the fresh local household.
                guard store.returnUnusedReservations() else { throw SyncFailure.localSave }
                await refresh()
                store.lifecycleMutationBlocked = true
            }
            try backupTrial(store)
            var next = lifecycle; next.operation = operation
            try persistLifecycle(next)
            debounce?.cancel(); pendingChanges = false
            await resumeLifecycle()
        } catch { store.lifecycleMutationBlocked = needsMutationFence; report(error) }
    }
    func resumeLifecycle() async {
        guard !busy, !lifecycleLoadFailed, let operation = lifecycle.operation, let store else { return }
        busy = true; defer { busy = false }
        let epoch = connectionEpoch
        func checkTransition() throws {
            guard connectionEpoch == epoch, lifecycle.operation == operation else { throw SyncFailure.fenced }
        }
        do {
            if operation == "disconnect" || operation == "resetLocal" {
                guard store.resetForNewLocalHousehold() else { throw SyncFailure.localSave }
                var next = lifecycle; next.context = nil; next.operation = nil
                try persistLifecycle(next)
                status = operation == "disconnect" ? "Disconnected on this device. Cloud membership is unchanged; a local backup is kept." : "A fresh local list is ready. A backup of your previous list is kept."
                return
            }
            guard !testing else { throw SyncFailure.fenced }
            guard let c = context, try await accountID() == c.account else { throw SyncFailure.changedAccount }
            try checkTransition(); accountSuspended = false
            let db = database(c)
            if operation == "connect" || operation == "join" {
                if operation == "connect" {
                    do { _ = try await db.recordZone(for: c.zoneID) }
                    catch let error as CKError where [.zoneNotFound, .unknownItem].contains(error.code) { _ = try await db.save(CKRecordZone(zoneID: c.zoneID)) }
                    try checkTransition()
                }
                let records = try await readAll(c)
                try checkTransition()
                if operation == "connect" && CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: records.map(\.recordType)) {
                    guard store.prepareCloudHousehold(householdKey(c), promoteTrial: true) else { throw SyncFailure.localSave }
                } else if store.collections.cloudHousehold != householdKey(c) || operation == "join" {
                    try backupTrial(store)
                    try replace(from: records, store: store, householdKey: householdKey(c))
                }
                try saveContext(c)
                status = "Household connected · tap Sync now"
                return
            }
            guard ["leave", "delete", "stopSharing"].contains(operation) else { throw SyncFailure.invalidRecord }
            if operation == "delete" {
                do { _ = try await db.deleteRecordZone(withID: c.zoneID) }
                catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) { /* reconciled lost response */ }
                try checkTransition()
                do { _ = try await db.recordZone(for: c.zoneID); throw SyncFailure.invalidRecord }
                catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) { }
                try checkTransition()
            } else {
                let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: c.zoneID)
                do { _ = try await db.deleteRecord(withID: shareID) }
                catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code) { }
                try checkTransition()
                do { _ = try await db.record(for: shareID); throw SyncFailure.invalidRecord }
                catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone, .permissionFailure].contains(error.code) { }
                try checkTransition()
            }
            if operation == "stopSharing" {
                var next = lifecycle; next.operation = nil; try persistLifecycle(next)
                status = "Sharing stopped. Your private household is kept. Downloaded copies on other devices may remain."
            } else {
                guard store.resetForNewLocalHousehold() else { throw SyncFailure.localSave }
                var next = lifecycle; next.retiredZoneNames.insert(c.zoneName); next.context = nil; next.operation = nil
                try persistLifecycle(next)
                status = operation == "leave" ? "You left the shared household. Its owner's data is unchanged." : "The owned cloud household was deleted. A local backup is kept; other devices may retain downloaded copies."
            }
        } catch {
            status = "This change is pending. Sync is paused safely. Reconnect and tap Retry household change. " + error.localizedDescription
        }
    }
    private func report(_ error: Error) {
        if let failure = error as? SyncFailure, case .changedAccount = failure { accountSuspended = true; store?.lifecycleMutationBlocked = needsMutationFence }
        if let ck = error as? CKError, [.zoneNotFound, .userDeletedZone, .permissionFailure].contains(ck.code) {
            status = "Household access is unavailable. Your local data is kept; ask the owner for a new invitation."
        } else { status = error.localizedDescription + " Changes remain on this device." }
    }
}

#if canImport(UIKit)
struct HouseholdSharingView: View {
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var store: PartyStore
    @State private var confirmJoin = false
    @State private var showShare = false
    @State private var confirmDamagedRecovery = false
    var body: some View {
        Section("Your shared household") {
            Label(cloud.status, systemImage: cloud.connected ? "person.2.fill" : "icloud")
                .font(.subheadline).accessibilityIdentifier("household-status")
            if cloud.busy { ProgressView("Connecting…") }
            if cloud.hasDamagedConnection {
                Button("Recover this device's connection") {
                    Task {
                        await cloud.prepareDamagedConnectionRecovery()
                        confirmDamagedRecovery = cloud.hasDamagedConnection && cloud.recoveryIsPrepared
                    }
                }
                Text("Makes a local backup of your household and damaged connection before offering a local reset. Cloud membership is unchanged.").font(.caption)
            } else if cloud.pendingLifecycleAction != nil {
                Button("Retry household change") { Task { await cloud.resumeLifecycle() } }
            } else if !cloud.connected {
                Button("Connect or create my household") { Task { await cloud.createOrReconnect() } }
                Text("Uses your iCloud account. If this account already has a household, it will replace this device's trial list. A local copy is kept.").font(.caption)
            } else {
                Button("Sync now") { Task { await cloud.refresh() } }
                if cloud.canInvite {
                    Button("Invite or manage household") { Task { await cloud.prepareShare(); showShare = cloud.shareToPresent != nil } }
                }
            }
            if cloud.pendingInvitation != nil {
                Button("Join invited household") { confirmJoin = true }
                    .disabled(store.active != nil || cloud.invitationJoinBlockReason != nil)
                if let reason = cloud.invitationJoinBlockReason {
                    Text(reason).font(.caption)
                } else if store.active != nil {
                    Text("Wrap up your active party before joining. Your current timer stays here until then.").font(.caption)
                }
            }
            Text("Tasks, groups, party names, timings and history are shared. Your timer, reminders and audio choices stay on this device. Refreshes on opening and every 30 seconds, with faster checks during a group party. Use Sync now for a fresh update.").font(.caption)
        }
        .disabled(cloud.busy)
        .confirmationDialog("Join this household?", isPresented: $confirmJoin, titleVisibility: .visible) {
            Button("Join household") { Task { await cloud.acceptInvitation() } }
        } message: { Text(store.active == nil ? "This replaces this device's task list and history with the invited household. A local copy of the previous list is kept." : "Wrap up your active party before joining. Joining is unavailable while a party is in progress. When you join, this device's list and history are replaced; a local copy is kept.") }
        .confirmationDialog("Reset this device's household?", isPresented: $confirmDamagedRecovery, titleVisibility: .visible) {
            Button("Back up and reset this device", role: .destructive) { Task { await cloud.recoverDamagedConnection() } }
            Button("Cancel", role: .cancel) { cloud.cancelDamagedConnectionRecovery() }
        } message: {
            Text("A complete local copy, including your current party, and a copy of the damaged connection have been saved. This resets this device to a fresh local list. Any active or paused party will end without being added to history or earning time or rewards. Cloud membership is unchanged.")
        }
        .sheet(isPresented: $showShare) {
            if let share = cloud.shareToPresent { CloudShareSheet(share: share, container: cloud.container, onError: cloud.shareManagementFailed, onChange: cloud.shareManagementChanged) }
        }
    }
}

private struct CloudShareSheet: UIViewControllerRepresentable {
    let share: CKShare
    let container: CKContainer
    let onError: (Error) -> Void
    let onChange: () -> Void
    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: container)
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: UICloudSharingController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onError: onError, onChange: onChange) }
    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let onError: (Error) -> Void
        let onChange: () -> Void
        init(onError: @escaping (Error) -> Void, onChange: @escaping () -> Void) { self.onError = onError; self.onChange = onChange }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) { onError(error) }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { onChange() }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { onChange() }
        func itemTitle(for csc: UICloudSharingController) -> String? { "Cleaning Party household" }
    }
}

#endif

// MARK: - Shared task groups in the existing household zone
extension CloudSync {
    /// Only the CloudKit I/O boundary is substituted in deterministic tests.
    /// They use the production reducer, decoding, retry policy and local writes.
    struct GroupTransport {
        var authorize: () async throws -> Void
        var read: () async throws -> [CKRecord]
        var save: ([CKRecord]) async throws -> Void
        var poll: ([CKRecord.ID]) async throws -> [CKRecord]
    }

    private func groupTransport(_ c: Context) -> GroupTransport {
        if let groupFixture { return groupFixture }
        let db = database(c)
        return GroupTransport(authorize: {
            guard try await self.accountID() == c.account else { throw SyncFailure.changedAccount }
            let zone = try await db.recordZone(for: c.zoneID)
            guard zone.capabilities.contains(.atomic) else { throw SyncFailure.atomicUnavailable }
        }, read: { try await self.readAll(c) }, save: { records in
            let result = try await db.modifyRecords(saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
            for item in records {
                guard let saved = result.saveResults[item.recordID] else { throw SyncFailure.invalidRecord }
                _ = try saved.get()
            }
        }, poll: { keys in
            let result = try await db.records(for: keys, desiredKeys: ["payload"])
            return result.values.compactMap { try? $0.get() }
        })
    }
    private func isGroupConflict(_ error: Error) -> Bool {
        let ck = error as? CKError
        let codes = [ck?.code] + (ck?.partialErrorsByItemID?.values.map { ($0 as? CKError)?.code } ?? [])
        return codes.contains(.serverRecordChanged) || codes.contains(.batchRequestFailed)
    }

    func decodeGroups(_ records: [CKRecord]) throws -> GroupState {
        let templates = try collectionValues(TaskGroupTemplate.self, recordType: "CPTaskGroup", prefix: "group-", records: records)
        let parties = try collectionValues(GroupParty.self, recordType: "CPGroupParty", prefix: "group-party-", records: records)
        var state = GroupState(records: templates, parties: parties)
        if !templates.contains(where: { $0.id == TaskGroupTemplate.weeklyID }) { state.records.append(.weekly) }
        guard state.valid else { throw SyncFailure.invalidRecord }
        return state
    }

    /// Ordinary template edits can be made offline. Active parties are only
    /// mutated by performGroup. Missing party records here are local trials
    /// promoted with their household, never wholesale uploads of stale runs.
    private func syncGroups(_ c: Context, store: PartyStore, records: [String: CKRecord]) async throws {
        let db = database(c)
        for template in store.groupState.records {
            try checkConnection(c)
            let key = "group-" + template.id.uuidString
            if template == .weekly && records[key] == nil { continue }
            let record = records[key] ?? CKRecord(recordType: "CPTaskGroup", recordID: .init(recordName: key, zoneID: c.zoneID))
            if let data = record["payload"] as? Data {
                let server = try JSONDecoder().decode(TaskGroupTemplate.self, from: data)
                guard template.supersedes(server) else { continue }
            }
            record["payload"] = try payload(template)
            do { _ = try await db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged {
                // Next normal refresh refetches the competing edit before replanning.
                pendingChanges = true
            }
        }
        try await promoteLocalParties(records: Array(records.values), store: store)
        try checkConnection(c)
    }

    func promoteLocalParties(records: [CKRecord], store: PartyStore) async throws {
        guard let c = context, self.store === store else { throw SyncFailure.fenced }
        try checkConnection(c)
        let transport = groupTransport(c)
        var confirmed = try decodeGroups(records).parties
        for party in store.groupState.parties.sorted(by: { $0.generation < $1.generation }) {
            try checkConnection(c)
            if let existing = confirmed.first(where: { $0.id == party.id }) {
                guard existing.sameSnapshot(as: party) else { throw GroupFailure.invalid }
                continue
            }
            if party.generation > 1 {
                let parent = GroupParty.slot(party.groupID, party.generation - 1)
                guard confirmed.contains(where: { $0.id == parent && !$0.isActive }) else { throw GroupFailure.closed }
            }
            let id = CKRecord.ID(recordName: "group-party-" + party.id.uuidString, zoneID: c.zoneID)
            let record = CKRecord(recordType: "CPGroupParty", recordID: id)
            record["payload"] = try payload(party)
            do {
                try await transport.save([record])
                try checkConnection(c)
                confirmed.append(party)
            } catch {
                guard isGroupConflict(error) else { throw error }
                let fresh = try await transport.read()
                try checkConnection(c)
                try merge(from: fresh, store: store)
                pendingChanges = true
                return // Do not publish descendants of a losing proposal.
            }
        }
    }

    /// User actions only. The first create wins the generation's record ID.
    /// A check, its untimed history and its envelope commit together. A stale
    /// client must replay the action against fresh state, not replace the run.
    func performGroup(_ action: GroupAction, name: String, store: PartyStore) async throws -> GroupParty {
        try await performGroup(action, name: name, store: store, scope: .full)
    }

    func performGroup(_ action: GroupAction, name: String, store: PartyStore, scope: TaskScope) async throws -> GroupParty {
        guard !needsMutationFence, !preparingLifecycle, !store.widgetMutationsBlocked else { throw GroupFailure.unavailable }
        guard let c = context else { return try store.performLocalGroup(action, name: name) }
        guard self.store === store else { throw GroupFailure.unavailable }
        let epoch = connectionEpoch
        let intended = try store.groupProposal(action, name: name, scope: scope)
        let isNewRun: Bool = { switch action { case .start, .rerun: return true; case .join, .complete, .uncomplete, .pauseHere, .resumeItem, .end: return false } }()
        // Don't queue a second command behind a changing identity or a reset.
        for _ in 0..<50 where busy { try await Task.sleep(for: .milliseconds(100)) }
        guard !busy else { throw GroupFailure.busy }
        guard epoch == connectionEpoch, !store.widgetMutationsBlocked else { throw GroupFailure.unavailable }
        busy = true
        defer {
            busy = false
            if pendingChanges { scheduleSync() }
        }
        do {
            let transport = groupTransport(c)
            try await transport.authorize()
            guard epoch == connectionEpoch else { throw SyncFailure.fenced }
            accountSuspended = false
            try checkConnection(c)
            for attempt in 0...1 {
                let latest = try await transport.read()
                try checkConnection(c)
                guard epoch == connectionEpoch, !store.widgetMutationsBlocked else { throw SyncFailure.fenced }
                try merge(from: latest, store: store)
                let run = try store.groupProposal(action, name: name, expectedSlot: intended.id, scope: scope)
                guard run.id == intended.id else { throw GroupFailure.closed }
                let key = "group-party-" + run.id.uuidString
                let existing = latest.first { $0.recordID.recordName == key }
                if let existing, let data = existing["payload"] as? Data,
                   try JSONDecoder().decode(GroupParty.self, from: data) == run { return run }
                if let existing, let data = existing["payload"] as? Data {
                    // Never write a locally divergent snapshot over an established
                    // server slot. Only the reducer applied to this exact parent
                    // is allowed to replace a tagged record.
                    let base = try JSONDecoder().decode(GroupParty.self, from: data)
                    guard store.groupState.parties.contains(base) else { throw GroupFailure.invalid }
                }
                if existing == nil {
                    guard isNewRun else { pendingChanges = true; throw GroupFailure.busy }
                    if run.generation > 1 {
                        let previous = GroupParty.slot(run.groupID, run.generation - 1)
                        guard try decodeGroups(latest).parties.contains(where: { $0.id == previous && !$0.isActive })
                        else { pendingChanges = true; throw GroupFailure.busy }
                    }
                }
                if isNewRun, !run.isActive { throw GroupFailure.closed }
                let record = existing ?? CKRecord(recordType: "CPGroupParty", recordID: .init(recordName: key, zoneID: c.zoneID))
                record["payload"] = try payload(run)
                var saving = [record]
                if isNewRun, existing == nil {
                    // Claim the template revision too. A racing edit/deletion
                    // must be observed before we choose the frozen task list.
                    // A re-run of a since-removed group has no template left
                    // to claim; its snapshot items are the whole definition.
                    let groupKey = "group-" + run.groupID.uuidString
                    if let template = store.groupState.templates.first(where: { $0.id == run.groupID }) {
                        let source = latest.first { $0.recordID.recordName == groupKey } ??
                            CKRecord(recordType: "CPTaskGroup", recordID: .init(recordName: groupKey, zoneID: c.zoneID))
                        source["payload"] = try payload(template)
                        saving.append(source)
                    } else if case .start = action {
                        throw GroupFailure.missing
                    }
                }
                var quick: QuickCompletion?
                var reward: RewardEvent?
                var retractionUndo: QuickCompletion?
                if case let .complete(_, taskID) = action, let completion = run.quickCompletion(for: taskID) {
                    let event = store.groupReward(for: completion)
                    let source = CKRecord(recordType: "CPQuickCompletion", recordID: .init(recordName: event.id, zoneID: c.zoneID))
                    source["payload"] = try payload(completion)
                    let envelope = CKRecord(recordType: "CPRewardEvent", recordID: .init(recordName: "reward-" + event.id, zoneID: c.zoneID))
                    envelope["payload"] = try payload(event)
                    saving += [source, envelope]
                    quick = completion; reward = event
                }
                if case let .uncomplete(partyID, taskID) = action,
                   let original = store.groupState.parties.first(where: { $0.id == partyID })?.quickCompletion(for: taskID),
                   store.quickCompletions.contains(where: { $0.id == original.id }),
                   !store.quickCompletions.contains(where: { $0.undoneCompletionID == original.id }) {
                    // The undo of the derived quick completion rides in the
                    // same atomic save as the retraction itself.
                    let undo = QuickCompletion(id: UUID(), taskID: original.taskID, title: original.title, completedAt: Date(), undoneCompletionID: original.id)
                    let source = CKRecord(recordType: "CPQuickCompletion", recordID: .init(recordName: "quick-" + undo.id.uuidString, zoneID: c.zoneID))
                    source["payload"] = try payload(undo)
                    saving.append(source)
                    retractionUndo = undo
                }
                do {
                    try Task.checkCancellation()
                    try checkConnection(c)
                    try await transport.save(saving)
                    try checkConnection(c)
                    guard epoch == connectionEpoch, !store.widgetMutationsBlocked else { throw SyncFailure.fenced }
                    guard store.commitGroup(run, quick: quick, reward: reward) else { throw SyncFailure.localSave }
                    if let retractionUndo { store.appendGroupRetractionUndo(retractionUndo) }
                    return run
                } catch {
                    if attempt == 0 && isGroupConflict(error) { continue }
                    throw error
                }
            }
            throw GroupFailure.busy
        } catch {
            if error is GroupFailure || error is CancellationError { throw error }
            report(error)
            pendingChanges = true // Reconcile a lost response, never replay Start on a later generation.
            if let failure = error as? SyncFailure { throw failure }
            throw GroupFailure.unavailable
        }
    }

    /// A cheap, read-only poll while looking for a party or working together.
    /// No repeated full-zone write/ledger churn. A change triggers the normal
    /// household download so that checkmarks and quick history arrive together.
    func refreshGroupParties() async {
        guard (!testing || groupFixture != nil), !busy, let c = context, let store, !accountSuspended,
              !needsMutationFence, !preparingLifecycle, browsingGroups || !store.groupState.activeParties.isEmpty else { return }
        let state = store.groupState
        var ids = Set(state.activeParties.map(\.id))
        if browsingGroups {
            for group in state.templates where state.activeParty(for: group.id) == nil {
                ids.insert(GroupParty.slot(group.id, state.nextGeneration(for: group.id)))
            }
        }
        guard !ids.isEmpty else { return }
        let epoch = connectionEpoch
        do {
            try checkConnection(c)
            let keys = ids.map { CKRecord.ID(recordName: "group-party-" + $0.uuidString, zoneID: c.zoneID) }
            for offset in stride(from: 0, to: keys.count, by: 100) {
                let batch = Array(keys.dropFirst(offset).prefix(100))
                let results = try await groupTransport(c).poll(batch)
                guard epoch == connectionEpoch, !busy else { return }
                try checkConnection(c)
                for record in results {
                    guard let data = record["payload"] as? Data else { continue }
                    let run = try JSONDecoder().decode(GroupParty.self, from: data)
                    if !state.parties.contains(run) {
                        if let groupFixture {
                            let records = try await groupFixture.read()
                            try checkConnection(c)
                            try merge(from: records, store: store)
                        } else { await refresh() }
                        return
                    }
                }
            }
        } catch {
            // Foreground/full refresh owns connection status and normal retries.
            if let retry = (error as? CKError)?.retryAfterSeconds {
                try? await Task.sleep(for: .seconds(min(300, max(0, retry))))
            }
        }
    }
}
