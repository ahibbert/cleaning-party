import XCTest
@testable import CleaningParty

@MainActor
final class TaskGroupsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func make(_ key: String = "a") -> PartyStore {
        let date = date
        return PartyStore(fileURL: root.appending(path: key + "/home.json"), now: { date }, installationID: key)
    }
    private func send(_ source: PartyStore, to destination: PartyStore) throws {
        let groups = try JSONDecoder().decode(GroupState.self, from: JSONEncoder().encode(source.groupState))
        XCTAssertTrue(destination.mergeRemoteHousehold(tasks: source.tasks, sessions: source.sessions,
            quick: source.quickCompletions, events: source.rewardEvents, awards: [], showcases: [],
            timingExclusions: [], guestResetRoutine: nil, groups: groups))
    }
    private func start(_ store: PartyStore, ids: [String] = ["balcony", "floor-trash"]) throws -> GroupParty {
        XCTAssertTrue(store.saveGroup(id: nil, name: "Friday", taskIDs: ids))
        let template = try XCTUnwrap(store.groupState.templates.first { $0.name == "Friday" })
        return try store.performLocalGroup(.start(groupID: template.id), name: "Aydin")
    }

    func testWeeklySeedIsManualAndDoesNotAlterStandaloneChoices() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        XCTAssertEqual(store.tasks, SeedTasks.all)
        XCTAssertTrue(store.groupState.parties.isEmpty)
        let party = try store.performLocalGroup(.start(groupID: TaskGroupTemplate.weeklyID), name: "Aydin")
        XCTAssertEqual(party.items.map(\.taskID), ["balcony", "sadie-nappy-bag", "sadie-daycare-bag", "floor-trash", "floor-items", "upstairs-floor"])
        XCTAssertEqual(party.name, "Weekly Refresh")
        XCTAssertEqual(store.points, 0)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.active)
        XCTAssertEqual(store.tasks, SeedTasks.all)
    }

    func testTemplateEditingAndTaskDeletionDoNotRewriteSnapshots() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store)
        XCTAssertTrue(store.saveGroup(id: run.groupID, name: "Saturday", taskIDs: ["floor-items", "floor-items"]))
        store.delete(try XCTUnwrap(store.tasks.first { $0.id == "balcony" }))
        XCTAssertEqual(store.groupState.activeParty(for: run.groupID), run)
        let check = try store.performLocalGroup(.complete(partyID: run.id, taskID: "balcony"), name: "Aydin")
        XCTAssertEqual(check.completions["balcony"]?.member.name, "Aydin")
        let partial = try store.performLocalGroup(.end(partyID: run.id), name: "Aydin")
        XCTAssertFalse(partial.isActive)
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.completions.count, 1)
        let reopened = make()
        XCTAssertEqual(reopened.groupState.parties, [partial])
        let next = try reopened.performLocalGroup(.start(groupID: run.groupID), name: "Aydin")
        XCTAssertNotEqual(next.id, run.id)
        XCTAssertEqual(next.name, "Saturday")
        XCTAssertEqual(next.items.map(\.taskID), ["floor-items"])
        XCTAssertTrue(next.completions.isEmpty)
        XCTAssertTrue(reopened.removeGroup(id: run.groupID))
        XCTAssertTrue(reopened.visibleTasks.contains { $0.id == "floor-items" })
        XCTAssertEqual(make().groupState.parties.count, 2)
        XCTAssertFalse(make().groupState.templates.contains { $0.id == run.groupID })
    }

    func testTwoMembersCompetingForOneSlotThenJoiningAndCompleting() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = make(), b = make("b")
        XCTAssertTrue(a.saveGroup(id: nil, name: "Quick duet", taskIDs: ["floor-trash", "upstairs-floor"]))
        try send(a, to: b)
        let start = GroupAction.start(groupID: try XCTUnwrap(a.groupState.templates.first { $0.name == "Quick duet" }).id)
        let proposal = try b.groupProposal(start, name: "Bec")
        let winner = try a.performLocalGroup(start, name: "Aydin")
        XCTAssertEqual(winner.id, proposal.id)
        try send(a, to: b) // conflict refetch
        let retry = try b.groupProposal(start, name: "Bec", expectedSlot: proposal.id)
        XCTAssertEqual(retry, winner)
        XCTAssertThrowsError(try b.performLocalGroup(.complete(partyID: winner.id, taskID: "floor-trash"), name: "Bec"))
        _ = try b.performLocalGroup(.join(partyID: winner.id), name: "Bec")
        _ = try b.performLocalGroup(.join(partyID: winner.id), name: "Bec")
        try send(b, to: a)
        XCTAssertEqual(a.groupState.activeParties.first?.members.count, 2)
        let first = GroupAction.complete(partyID: winner.id, taskID: "floor-trash")
        let second = GroupAction.complete(partyID: winner.id, taskID: "upstairs-floor")
        let stale = try a.groupProposal(second, name: "Aydin")
        _ = try b.performLocalGroup(first, name: "Bec")
        try send(b, to: a)
        let duplicate = try a.performLocalGroup(first, name: "Aydin")
        XCTAssertEqual(duplicate.completions["floor-trash"]?.member.name, "Bec")
        XCTAssertEqual(a.points, 5)
        XCTAssertEqual(a.rewardEvents.count, 1)
        XCTAssertEqual(a.rewardEvents.first?.originInstallationID, "b")
        XCTAssertFalse(a.commitGroup(stale, quick: nil, reward: nil))
        let result = try a.performLocalGroup(second, name: "Aydin")
        XCTAssertTrue(result.isComplete)
        XCTAssertFalse(result.isActive)
        XCTAssertEqual(result.completions["upstairs-floor"]?.member.name, "Aydin")
        try send(a, to: b)
        try send(a, to: b)
        let repeated = try b.groupProposal(start, name: "Bec", expectedSlot: proposal.id)
        XCTAssertEqual(repeated, result)
        XCTAssertEqual(b.groupState.parties, [result])
        XCTAssertTrue(b.groupState.activeParties.isEmpty)
        XCTAssertEqual(b.points, 10)
        XCTAssertEqual(b.bankedRewards.count, 1)
        XCTAssertEqual(b.quickCompletions.count, 2)
        let task = try XCTUnwrap(b.tasks.first { $0.id == "upstairs-floor" })
        XCTAssertEqual(b.schedule(task).state, .fresh)
        XCTAssertEqual(b.statistics(task, scope: .full).count, 0)
        XCTAssertTrue(b.sessions.isEmpty)
    }

    func testEarlyEndWinsAgainstLateCheckAndStaleActivePoll() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = make(), b = make("b"), initial = try start(a)
        try send(a, to: b)
        _ = try b.performLocalGroup(.join(partyID: initial.id), name: "Bec")
        try send(b, to: a)
        let ended = try a.performLocalGroup(.end(partyID: initial.id), name: "Aydin")
        try send(b, to: a)
        XCTAssertEqual(a.groupState.parties.first, ended)
        try send(a, to: b)
        XCTAssertThrowsError(try b.performLocalGroup(.complete(partyID: initial.id, taskID: "balcony"), name: "Bec"))
        XCTAssertEqual(b.points, 0)
        XCTAssertTrue(b.rewardEvents.isEmpty)
    }

    func testHouseholdReplacementExportResetAndMigration() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = make(), run = try start(a)
        let b = make("b")
        XCTAssertTrue(b.replaceHousehold(tasks: a.tasks, sessions: [], settings: nil, householdKey: "owner/zone", groups: a.groupState))
        XCTAssertEqual(b.groupState.parties.first, run)
        XCTAssertThrowsError(try b.performLocalGroup(.join(partyID: run.id), name: "Bec"))
        let data = try b.portableExportData()
        let exported = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(exported.contains("Friday"))
        XCTAssertFalse(exported.contains("owner/zone"))
        XCTAssertTrue(b.resetForNewLocalHousehold())
        XCTAssertEqual(make("b").groupState, GroupState())
        let url = root.appending(path: "a/home.json")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: a.trialBackupData()) as? [String: Any])
        old.removeValue(forKey: "groupState")
        try JSONSerialization.data(withJSONObject: old).write(to: url, options: .atomic)
        XCTAssertEqual(make().groupState, GroupState())
        XCTAssertFalse(make().savedHouseholdUnreadable)
    }

    func testWriteFailureRollsBackLastTickAndEnvelope() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store, ids: ["balcony"])
        let folder = root.appending(path: "a")
        try FileManager.default.removeItem(at: folder)
        try Data("blocked".utf8).write(to: folder)
        XCTAssertThrowsError(try store.performLocalGroup(.complete(partyID: run.id, taskID: "balcony"), name: "Aydin"))
        XCTAssertEqual(store.groupState.activeParties, [run])
        XCTAssertEqual(store.points, 0)
        XCTAssertTrue(store.rewardEvents.isEmpty)
        XCTAssertNotNil(store.notice)
    }

    func testFencesInvalidGroupConflictsAndIndependentMembership() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        XCTAssertFalse(store.saveGroup(id: nil, name: " ", taskIDs: ["balcony"]))
        XCTAssertFalse(store.saveGroup(id: nil, name: "Bad", taskIDs: ["unknown"]))
        let run = try start(store)
        let weekly = try store.performLocalGroup(.start(groupID: TaskGroupTemplate.weeklyID), name: "Aydin")
        XCTAssertEqual(store.groupState.activeParties.count, 2)
        let duplicate = try store.performLocalGroup(.start(groupID: run.groupID), name: "Aydin")
        XCTAssertEqual(run, duplicate)
        let invalid = GroupState(records: [], parties: [run, run])
        XCTAssertFalse(store.mergeRemoteHousehold(tasks: [], sessions: [], quick: [], events: [], awards: [], showcases: [], timingExclusions: [], guestResetRoutine: nil, groups: invalid))
        store.lifecycleMutationBlocked = true
        XCTAssertThrowsError(try store.performLocalGroup(.end(partyID: run.id), name: "Aydin"))
        XCTAssertFalse(store.removeGroup(id: weekly.groupID))
        store.lifecycleMutationBlocked = false
        _ = try store.performLocalGroup(.complete(partyID: run.id, taskID: "balcony"), name: "Aydin")
        XCTAssertTrue(try XCTUnwrap(store.groupState.activeParty(for: weekly.groupID)).completions.isEmpty)
    }

    func testSingleTaskAutoArchiveRetriesAndTombstoneMerge() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), other = make("b")
        let run = try start(store, ids: ["balcony"])
        try send(store, to: other)
        let finish = GroupAction.complete(partyID: run.id, taskID: "balcony")
        let ended = try store.performLocalGroup(finish, name: "Aydin")
        XCTAssertTrue(ended.isComplete)
        XCTAssertEqual(ended.endedAt, date)
        XCTAssertEqual(try make().performLocalGroup(finish, name: "Aydin"), ended)
        XCTAssertEqual(make().points, 5)
        XCTAssertEqual(make().rewardEvents.count, 1)
        XCTAssertTrue(store.removeGroup(id: run.groupID))
        try send(other, to: store)
        XCTAssertEqual(store.groupState.parties.first, ended)
        XCTAssertTrue(store.groupState.templates.allSatisfy { $0.id != run.groupID })
        try send(store, to: other)
        XCTAssertFalse(other.groupState.templates.contains { $0.id == run.groupID })
        XCTAssertTrue(other.visibleTasks.contains { $0.id == "balcony" })
    }

    func testUnavailableItemsNeedRepairAndGroupChecksCannotBeUndoneSeparately() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        store.delete(try XCTUnwrap(store.tasks.first { $0.id == "balcony" }))
        XCTAssertEqual(store.availableGroupTasks(.weekly).count, 5)
        XCTAssertThrowsError(try store.performLocalGroup(.start(groupID: TaskGroupTemplate.weeklyID), name: "Bec"))
        XCTAssertTrue(store.saveGroup(id: TaskGroupTemplate.weeklyID, name: "Weekly Refresh", taskIDs: ["floor-trash"]))
        let run = try store.performLocalGroup(.start(groupID: TaskGroupTemplate.weeklyID), name: "Bec")
        _ = try store.performLocalGroup(.complete(partyID: run.id, taskID: "floor-trash"), name: "Bec")
        let check = try XCTUnwrap(store.quickCompletions.first)
        XCTAssertTrue(store.isGroupCompletion(check.id))
        store.undoQuickCompletion(id: check.id)
        XCTAssertEqual(store.effectiveQuickCompletions, [check])
        XCTAssertTrue(store.markQuickCompletion(taskID: "upstairs-floor"))
        let ordinary = try XCTUnwrap(store.quickCompletions.last)
        store.undoQuickCompletion(id: ordinary.id)
        XCTAssertEqual(store.effectiveQuickCompletions, [check])
    }

    func testPromotionRemapsStarterAndChecksWithoutChangingHistoryIdentity() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), initial = try start(store)
        let checked = try store.performLocalGroup(.complete(partyID: initial.id, taskID: "balcony"), name: "Aydin")
        let before = try XCTUnwrap(checked.quickCompletion(for: "balcony"))
        XCTAssertTrue(store.prepareCloudHousehold("account/owner/zone", promoteTrial: true))
        let promoted = try XCTUnwrap(make().groupState.activeParties.first)
        XCTAssertEqual(promoted.id, initial.id)
        XCTAssertEqual(promoted.starter.id, store.groupMemberID)
        XCTAssertEqual(promoted.members.map(\.id), [store.groupMemberID])
        XCTAssertEqual(promoted.completions["balcony"]?.member, promoted.starter)
        XCTAssertEqual(promoted.quickCompletion(for: "balcony"), before)
    }
}
