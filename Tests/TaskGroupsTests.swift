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
        XCTAssertTrue(b.replaceHousehold(tasks: a.tasks, sessions: [], sharedSettings: nil, householdKey: "owner/zone", groups: a.groupState))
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

    func testRerunRepeatsTheFinishedRunExactlyAsItWas() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store)
        _ = try store.performLocalGroup(.complete(partyID: run.id, taskID: "balcony"), name: "Aydin")
        let ended = try store.performLocalGroup(.end(partyID: run.id), name: "Aydin")
        XCTAssertFalse(ended.isComplete)
        let fresh = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(fresh.generation, run.generation + 1)
        XCTAssertEqual(fresh.id, GroupParty.slot(run.groupID, run.generation + 1))
        XCTAssertEqual(fresh.name, run.name)
        XCTAssertEqual(fresh.items, run.items)
        XCTAssertTrue(fresh.completions.isEmpty)
        XCTAssertEqual(fresh.starter.name, "Aydin")
        XCTAssertEqual(fresh.members, [fresh.starter])
        XCTAssertTrue(fresh.isActive)
        XCTAssertEqual(store.groupState.activeParty(for: run.groupID), fresh)
        XCTAssertTrue(store.groupState.valid)
    }

    func testRerunStillWorksAfterTheGroupIsEditedOrRemoved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store)
        _ = try store.performLocalGroup(.end(partyID: run.id), name: "Aydin")
        XCTAssertTrue(store.saveGroup(id: run.groupID, name: "Saturday", taskIDs: ["floor-items"]))
        let fromEdited = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(fromEdited.name, "Friday")
        XCTAssertEqual(fromEdited.items, run.items)
        _ = try store.performLocalGroup(.end(partyID: fromEdited.id), name: "Aydin")
        XCTAssertTrue(store.removeGroup(id: run.groupID))
        let fromRemoved = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(fromRemoved.items, run.items)
        XCTAssertEqual(fromRemoved.generation, fromEdited.generation + 1)
        XCTAssertTrue(store.groupState.valid)
    }

    func testRerunReturnsTheActiveRunInsteadOfStartingAnother() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store)
        let again = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(again, run)
        _ = try store.performLocalGroup(.end(partyID: run.id), name: "Aydin")
        let second = try store.performLocalGroup(.start(groupID: run.groupID), name: "Aydin")
        let rerunOfOld = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(rerunOfOld, second)
        XCTAssertEqual(store.groupState.parties.count, 2)
    }

    func testRerunUnknownPartyThrows() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        XCTAssertThrowsError(try store.performLocalGroup(.rerun(sourcePartyID: UUID()), name: "Aydin"))
    }

    func testRerunChainIncrementsGenerations() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make(), run = try start(store)
        for item in run.items {
            _ = try store.performLocalGroup(.complete(partyID: run.id, taskID: item.taskID), name: "Aydin")
        }
        let finished = try XCTUnwrap(store.groupState.parties.first { $0.id == run.id })
        XCTAssertTrue(finished.isComplete)
        let second = try store.performLocalGroup(.rerun(sourcePartyID: run.id), name: "Aydin")
        XCTAssertEqual(second.generation, 2)
        _ = try store.performLocalGroup(.end(partyID: second.id), name: "Aydin")
        let third = try store.performLocalGroup(.rerun(sourcePartyID: second.id), name: "Aydin")
        XCTAssertEqual(third.generation, 3)
        XCTAssertEqual(store.groupState.parties.count, 3)
        XCTAssertTrue(store.groupState.valid)
    }

    func testSummaryTalliesWhoDidWhatWithDuration() throws {
        let aydin = GroupMember(id: "a", name: "Aydin")
        let bec = GroupMember(id: "b", name: "Bec")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .full, title: title, estimateMinutes: 5, steps: [], symbol: "sparkles")
        }
        var party = GroupParty(groupID: UUID(), generation: 1, name: "Weekly Refresh",
                               items: [item("one", "Balcony"), item("two", "Bins"), item("three", "Floors")],
                               startedAt: t0, starter: aydin, members: [aydin, bec])
        party.completions = [
            "one": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(600)),
            "two": GroupCheck(completionID: UUID(), member: bec, completedAt: t0.addingTimeInterval(900)),
            "three": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(2_880)),
        ]
        party.endedAt = t0.addingTimeInterval(2_880)
        let summary = party.summary
        XCTAssertTrue(summary.isComplete)
        XCTAssertEqual(summary.completedTasks, 3)
        XCTAssertEqual(summary.totalTasks, 3)
        XCTAssertEqual(summary.elapsedText, "48 min")
        XCTAssertEqual(summary.tallies.map(\.member.name), ["Aydin", "Bec"])
        XCTAssertEqual(summary.tallies.first?.entries.map(\.title), ["Balcony", "Floors"])
        XCTAssertTrue(summary.shareText.contains("3 of 3 tasks done together in 48 min."))
        XCTAssertTrue(summary.shareText.contains("Aydin"))
        XCTAssertTrue(summary.shareText.contains("Bec"))
    }

    func testSummaryTalliesAreChronologicalNotRanked() throws {
        let aydin = GroupMember(id: "a", name: "Aydin")
        let bec = GroupMember(id: "b", name: "Bec")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .full, title: title, estimateMinutes: 5, steps: [], symbol: "sparkles")
        }
        var party = GroupParty(groupID: UUID(), generation: 1, name: "Weekly Refresh",
                               items: [item("one", "Balcony"), item("two", "Bins"), item("three", "Floors")],
                               startedAt: t0, starter: aydin, members: [aydin, bec])
        // Bec checks one task first; Aydin checks two later. The old ranking
        // put Aydin first on count; the wrap-up now tells the story in order.
        party.completions = [
            "one": GroupCheck(completionID: UUID(), member: bec, completedAt: t0.addingTimeInterval(300)),
            "two": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(600)),
            "three": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(900)),
        ]
        party.endedAt = t0.addingTimeInterval(900)
        let summary = party.summary
        XCTAssertEqual(summary.tallies.map(\.member.name), ["Bec", "Aydin"])
        XCTAssertEqual(summary.orderedTaskTitles, ["Balcony", "Bins", "Floors"])
    }

    func testWrapUpStylesShapeTheShareText() throws {
        let aydin = GroupMember(id: "a", name: "Aydin")
        let bec = GroupMember(id: "b", name: "Bec")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .full, title: title, estimateMinutes: 5, steps: [], symbol: "sparkles")
        }
        var party = GroupParty(groupID: UUID(), generation: 1, name: "Weekly Refresh",
                               items: [item("one", "Balcony"), item("two", "Bins")],
                               startedAt: t0, starter: aydin, members: [aydin, bec])
        party.completions = [
            "one": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(300)),
            "two": GroupCheck(completionID: UUID(), member: bec, completedAt: t0.addingTimeInterval(600)),
        ]
        party.endedAt = t0.addingTimeInterval(600)
        let names = party.summary(style: .namesNoTotals)
        XCTAssertTrue(names.shareText.contains("Aydin and Bec cleaned together."))
        XCTAssertTrue(names.shareText.contains("Balcony · Bins"))
        XCTAssertFalse(names.shareText.contains("of 2 tasks"))
        XCTAssertFalse(names.shareText.contains("— 1:"))
        let collective = party.summary(style: .collectiveOnly)
        XCTAssertTrue(collective.shareText.contains("We cleaned together."))
        XCTAssertFalse(collective.shareText.contains("Aydin"))
        XCTAssertFalse(collective.shareText.contains("Bec"))
        // The default stays the attributed wrap-up.
        XCTAssertEqual(party.summary.style, .attributed)
        XCTAssertTrue(party.summary.shareText.contains("Aydin — 1: Balcony"))
    }

    func testSummaryForAPartyEndedEarly() throws {
        let aydin = GroupMember(id: "a", name: "Aydin")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .full, title: title, estimateMinutes: 5, steps: [], symbol: "sparkles")
        }
        var party = GroupParty(groupID: UUID(), generation: 1, name: "Friday",
                               items: [item("one", "Balcony"), item("two", "Bins")],
                               startedAt: t0, starter: aydin, members: [aydin])
        party.completions = ["one": GroupCheck(completionID: UUID(), member: aydin, completedAt: t0.addingTimeInterval(300))]
        party.endedAt = t0.addingTimeInterval(3_900)
        let summary = party.summary
        XCTAssertFalse(summary.isComplete)
        XCTAssertEqual(summary.completedTasks, 1)
        XCTAssertEqual(summary.elapsedText, "1 hr 5 min")
        XCTAssertTrue(summary.shareText.contains("1 of 2 tasks done together in 1 hr 5 min."))
    }

    private func twoMemberParty(t0: Date) -> (GroupParty, GroupMember, GroupMember) {
        let aydin = GroupMember(id: "a", name: "Aydin")
        let bec = GroupMember(id: "b", name: "Bec")
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .full, title: title, estimateMinutes: 5, steps: ["Step one.", "Step two."], symbol: "sparkles")
        }
        let party = GroupParty(groupID: UUID(), generation: 1, name: "Weekly Refresh",
                               items: [item("one", "Balcony"), item("two", "Bins")],
                               startedAt: t0, starter: aydin, members: [aydin, bec])
        return (party, aydin, bec)
    }

    func testUncompleteOnlyByTheCheckingMember() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var (party, aydin, bec) = twoMemberParty(t0: t0)
        try party.apply(.complete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(60))
        XCTAssertThrowsError(try party.apply(.uncomplete(partyID: party.id, taskID: "one"), by: bec, at: t0.addingTimeInterval(120))) {
            XCTAssertEqual($0 as? GroupFailure, .notYours)
        }
        try party.apply(.uncomplete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(180))
        XCTAssertNil(party.effectiveCompletions["one"])
        XCTAssertNotNil(party.completions["one"]) // the check stays in the record; the retraction speaks
        XCTAssertEqual(party.retractions?.count, 1)
        XCTAssertTrue(party.isActive)
        try party.apply(.uncomplete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(240))
        XCTAssertEqual(party.retractions?.count, 1)
    }

    func testRetractingTheCompletingCheckReopensTheParty() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var (party, aydin, bec) = twoMemberParty(t0: t0)
        try party.apply(.complete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(60))
        try party.apply(.complete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(120))
        XCTAssertTrue(party.isComplete); XCTAssertFalse(party.isActive)
        try party.apply(.uncomplete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(180))
        XCTAssertTrue(party.isActive)
        XCTAssertFalse(party.isComplete)
        XCTAssertNil(party.quickCompletion(for: "two"))
        XCTAssertNotNil(party.quickCompletion(for: "one"))
        var (ended, aydin2, _) = twoMemberParty(t0: t0)
        try ended.apply(.complete(partyID: ended.id, taskID: "one"), by: aydin2, at: t0.addingTimeInterval(60))
        try ended.apply(.end(partyID: ended.id), by: aydin2, at: t0.addingTimeInterval(120))
        XCTAssertThrowsError(try ended.apply(.uncomplete(partyID: ended.id, taskID: "one"), by: aydin2, at: t0.addingTimeInterval(180))) {
            XCTAssertEqual($0 as? GroupFailure, .closed)
        }
    }

    func testMergeCannotResurrectARetractedCheck() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var (party, aydin, bec) = twoMemberParty(t0: t0)
        try party.apply(.complete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(60))
        try party.apply(.complete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(120))
        let completed = party
        try party.apply(.uncomplete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(180))
        let reopened = party
        var state = GroupState(records: [], parties: [reopened])
        state.merge(GroupState(records: [], parties: [completed]))
        XCTAssertTrue(state.parties[0].isActive)
        XCTAssertNil(state.parties[0].effectiveCompletions["two"])
        var forward = GroupState(records: [], parties: [completed])
        forward.merge(GroupState(records: [], parties: [reopened]))
        XCTAssertTrue(forward.parties[0].isActive)
        XCTAssertEqual(forward.parties[0].retractions?.count, 1)
    }

    func testPauseHereAndResumeAreLatestWins() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var (party, aydin, bec) = twoMemberParty(t0: t0)
        XCTAssertNil(party.currentPause(for: "one"))
        try party.apply(.pauseHere(partyID: party.id, taskID: "one", stepIndex: 1), by: bec, at: t0.addingTimeInterval(60))
        XCTAssertEqual(party.currentPause(for: "one")?.stepIndex, 1)
        XCTAssertEqual(party.currentPause(for: "one")?.memberID, "b")
        XCTAssertThrowsError(try party.apply(.pauseHere(partyID: party.id, taskID: "one", stepIndex: 5), by: aydin, at: t0.addingTimeInterval(90))) {
            XCTAssertEqual($0 as? GroupFailure, .invalid)
        }
        try party.apply(.resumeItem(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(120))
        XCTAssertNil(party.currentPause(for: "one"))
        XCTAssertEqual(party.pauses?.count, 2)
        XCTAssertTrue(party.valid)
    }

    func testBiteScopePartyIsValidAndLegacyPayloadDecodes() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let aydin = GroupMember(id: "a", name: "Aydin")
        func item(_ id: String, _ title: String) -> PartyItem {
            PartyItem(taskID: id, scope: .bite, title: title, estimateMinutes: 2, steps: [], symbol: "sparkles")
        }
        let bites = GroupParty(groupID: UUID(), generation: 1, name: "Small pieces",
                               items: [item("one", "One small piece"), item("two", "Another small piece")],
                               startedAt: t0, starter: aydin, members: [aydin])
        XCTAssertTrue(bites.valid)
        let encoded = try JSONEncoder().encode(bites)
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "retractions"); json.removeValue(forKey: "pauses")
        let legacy = try JSONDecoder().decode(GroupParty.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.retractions); XCTAssertNil(legacy.pauses)
        XCTAssertTrue(legacy.valid)
        XCTAssertEqual(legacy, bites)
    }

    func testRetractedChecksVanishFromTheSummary() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var (party, aydin, bec) = twoMemberParty(t0: t0)
        try party.apply(.complete(partyID: party.id, taskID: "one"), by: aydin, at: t0.addingTimeInterval(60))
        try party.apply(.complete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(120))
        try party.apply(.uncomplete(partyID: party.id, taskID: "two"), by: bec, at: t0.addingTimeInterval(180))
        let summary = party.summary
        XCTAssertEqual(summary.completedTasks, 1)
        XCTAssertEqual(summary.tallies.map(\.member.name), ["Aydin"])
        XCTAssertEqual(summary.orderedTaskTitles, ["Balcony"])
    }
}
