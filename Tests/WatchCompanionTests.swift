import XCTest
@testable import CleaningParty

final class WatchCompanionContractTests: XCTestCase {
    func testSummaryDecodesWithoutOptionalRewardFieldsAndRoundTripsReward() throws {
        let olderPayload = #"{"elapsedSeconds":12,"completedTasks":1,"hapticsEnabled":true}"#.data(using: .utf8)!
        let older = try JSONDecoder().decode(WatchPartySummary.self, from: olderPayload)
        XCTAssertNil(older.sticker)
        XCTAssertNil(older.savedRewardEnvelope)

        let summary = WatchPartySummary(elapsedSeconds: 12, completedTasks: 1, hapticsEnabled: true,
                                        sticker: WatchStickerReward(imageName: "sticker-kitchen-disco-01", title: "DJ kettle", showsArtwork: true),
                                        savedRewardEnvelope: false)
        XCTAssertEqual(try JSONDecoder().decode(WatchPartySummary.self, from: JSONEncoder().encode(summary)), summary)
    }

    func testElapsedTimeAdvancesWhileRunningAndFreezesWhenPaused() {
        let startedAt = Date(timeIntervalSince1970: 1_000)
        let snapshot = WatchPartySnapshot(
            generation: "generation",
            revision: 4,
            publishedAt: startedAt,
            expiresAt: startedAt.addingTimeInterval(600),
            state: .active,
            elapsedSeconds: 90,
            timerUpdatedAt: startedAt,
            timerPaused: false
        )

        XCTAssertEqual(snapshot.displayedElapsedSeconds(at: startedAt.addingTimeInterval(30)), 120)

        let paused = WatchPartySnapshot(
            generation: "generation",
            revision: 5,
            publishedAt: startedAt,
            expiresAt: startedAt.addingTimeInterval(600),
            state: .paused,
            elapsedSeconds: 90,
            timerUpdatedAt: startedAt,
            timerPaused: true
        )
        XCTAssertEqual(paused.displayedElapsedSeconds(at: startedAt.addingTimeInterval(30)), 90)
    }
}

@MainActor
final class WatchPartyCommandTests: XCTestCase {
    private func fileURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "watch-companion-\(UUID().uuidString)/household.json")
    }

    func testStartCommandIsDurableAndReplayDoesNotStartAgain() throws {
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var clock = Date(timeIntervalSince1970: 2_000)
        let store = PartyStore(fileURL: file, now: { clock }, installationID: "watch-test")
        let task = HouseholdTask(id: "watch-task", name: "Clear one surface", estimateMinutes: 1, biteEstimateMinutes: 1)
        store.upsert(task)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)

        let published = store.makeWatchSnapshot()
        XCTAssertEqual(published.suggestion?.taskID, task.id)
        let command = WatchPartyCommand(
            generation: published.generation,
            expectedRevision: published.revision,
            issuedAt: clock,
            action: .start,
            planSignature: published.planSignature,
            planToken: published.planToken,
            actionLeaseToken: published.actionLeaseToken
        )

        let first = store.handleWatchCommand(command)
        XCTAssertEqual(first.status, .accepted)
        let startedPartyID = try XCTUnwrap(store.active?.id)
        let acceptedRevision = store.watchRevision

        clock = clock.addingTimeInterval(10)
        let restored = PartyStore(fileURL: file, now: { clock }, installationID: "watch-test")
        let revisionAfterRestore = restored.watchRevision
        let replay = restored.handleWatchCommand(command)
        XCTAssertEqual(replay.status, .accepted)
        XCTAssertEqual(restored.active?.id, startedPartyID)
        XCTAssertEqual(restored.watchRevision, revisionAfterRestore)
        XCTAssertGreaterThanOrEqual(revisionAfterRestore, acceptedRevision)
        XCTAssertEqual(restored.sessions.count, 0)
    }

    func testCommandWithOldRevisionIsRejectedWithoutStartingParty() throws {
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "watch-test")
        let task = HouseholdTask(id: "watch-task", name: "Clear one surface", estimateMinutes: 1, biteEstimateMinutes: 1)
        store.upsert(task)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)
        let published = store.makeWatchSnapshot()
        let command = WatchPartyCommand(
            generation: published.generation,
            expectedRevision: published.revision,
            action: .start,
            planSignature: published.planSignature,
            planToken: published.planToken,
            actionLeaseToken: published.actionLeaseToken
        )

        store.upsert(HouseholdTask(id: "another-task", name: "Put away one thing", estimateMinutes: 1, biteEstimateMinutes: 1))
        let result = store.handleWatchCommand(command)

        XCTAssertEqual(result.status, .stale)
        XCTAssertNil(store.active)
        XCTAssertEqual(store.sessions.count, 0)
    }

    func testExpiredLeaseAndUnsupportedCommandVersionCannotStartParty() throws {
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var clock = Date(timeIntervalSince1970: 3_000)
        let store = PartyStore(fileURL: file, now: { clock }, installationID: "watch-test")
        let task = HouseholdTask(id: "watch-task", name: "Clear one surface", estimateMinutes: 1, biteEstimateMinutes: 1)
        store.upsert(task)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)
        let published = store.makeWatchSnapshot()
        let expired = WatchPartyCommand(
            generation: published.generation,
            expectedRevision: published.revision,
            issuedAt: clock,
            action: .start,
            planToken: published.planToken,
            actionLeaseToken: published.actionLeaseToken
        )
        clock = clock.addingTimeInterval(61)
        XCTAssertEqual(store.handleWatchCommand(expired).status, .stale)
        XCTAssertNil(store.active)

        let refreshed = store.makeWatchSnapshot()
        let unsupported = WatchPartyCommand(
            schemaVersion: 99,
            generation: refreshed.generation,
            expectedRevision: refreshed.revision,
            issuedAt: clock,
            action: .start,
            planSignature: refreshed.planSignature,
            planToken: refreshed.planToken,
            actionLeaseToken: refreshed.actionLeaseToken
        )
        XCTAssertEqual(store.handleWatchCommand(unsupported).status, .rejected)
        XCTAssertNil(store.active)
        XCTAssertEqual(store.sessions.count, 0)
    }

    func testWatchStartSignatureMatchesDisplayedMixItemAndFitsBudget() throws {
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "watch-test")
        let task = HouseholdTask(id: "watch-mix", name: "Reset the kitchen", estimateMinutes: 10, biteEstimateMinutes: 2)
        store.upsert(task)
        store.upsert(HouseholdTask(id: "watch-mix-two", name: "Clear the table", estimateMinutes: 5, biteEstimateMinutes: 2))
        store.setPartySize(.big)
        store.setPartyMinutes(25)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)
        store.setPlanningMix(true)

        let snapshot = store.makeWatchSnapshot()
        let plan = store.currentPartyPlan
        XCTAssertTrue(store.planning.mix)
        XCTAssertTrue(snapshot.isMix)
        XCTAssertGreaterThan(snapshot.lineup.count, 1)
        XCTAssertEqual(snapshot.suggestion?.taskID, task.id)
        XCTAssertEqual(snapshot.suggestion?.scope, TaskScope.full.rawValue)
        XCTAssertEqual(plan.items.first?.taskID, snapshot.suggestion?.taskID)
        XCTAssertEqual(plan.items.first?.scope.rawValue, snapshot.suggestion?.scope)
        XCTAssertLessThanOrEqual(plan.items.reduce(0) { $0 + $1.estimateMinutes }, 25)
        XCTAssertEqual(Set(plan.items.map(\.taskID)).count, plan.items.count)

        let command = WatchPartyCommand(
            generation: snapshot.generation,
            expectedRevision: snapshot.revision,
            issuedAt: snapshot.publishedAt,
            action: .start,
            planSignature: snapshot.planSignature,
            planToken: snapshot.planToken,
            actionLeaseToken: snapshot.actionLeaseToken
        )
        let result = store.handleWatchCommand(command)
        XCTAssertEqual(result.status, .accepted)
        let startedPlan = try XCTUnwrap(store.active?.plan)
        XCTAssertEqual(startedPlan.items.map(\.taskID), snapshot.lineup.map(\.taskID))
        XCTAssertEqual(startedPlan.items.map(\.scope.rawValue), snapshot.lineup.map(\.scope))
        XCTAssertEqual(startedPlan.items.map(\.estimateMinutes), snapshot.lineup.map(\.estimateMinutes))
    }

    func testFailedWatchCompletionRollsBackTimingRewardAndReceipt() throws {
        let file = fileURL()
        let parent = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = PartyStore(fileURL: file, installationID: "watch-test")
        let task = HouseholdTask(id: "watch-failure", name: "Clear one surface", estimateMinutes: 1, biteEstimateMinutes: 1)
        store.upsert(task)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)
        store.start(store.currentPartyPlan)
        let snapshot = store.makeWatchSnapshot()
        let command = WatchPartyCommand(
            generation: snapshot.generation,
            expectedRevision: snapshot.revision,
            action: .completeCurrent,
            actionLeaseToken: snapshot.actionLeaseToken,
            partyID: snapshot.activePartyID,
            taskID: snapshot.activeItem?.taskID
        )
        let revision = store.watchRevision

        try FileManager.default.removeItem(at: parent)
        try Data("blocked".utf8).write(to: parent)
        let result = store.handleWatchCommand(command)

        XCTAssertEqual(result.status, .unavailable)
        XCTAssertNotNil(store.active)
        XCTAssertEqual(store.active?.currentIndex, 0)
        XCTAssertEqual(store.active?.work, [])
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.points, 0)
        XCTAssertEqual(store.watchRevision, revision)
        XCTAssertNotNil(store.notice)
    }

    func testFirstRefreshAndFinishReplayReturnConfirmedSummary() throws {
        let defaults = UserDefaults.standard
        let previousQuietRewards = defaults.object(forKey: PartyLocalKeys.quietRewards)
        defaults.set(false, forKey: PartyLocalKeys.quietRewards)
        defer { defaults.set(previousQuietRewards, forKey: PartyLocalKeys.quietRewards) }
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var clock = Date(timeIntervalSince1970: 10_000)
        let store = PartyStore(fileURL: file, now: { clock }, installationID: "watch-test")
        store.selectCollection("kitchen-disco")
        let task = HouseholdTask(id: "watch-finish", name: "Clear one surface", estimateMinutes: 1, biteEstimateMinutes: 1)
        store.upsert(task)
        store.selectPlanningSuggestion(taskID: task.id, scope: .full)

        let refresh = store.handleWatchCommand(WatchPartyCommand(generation: "", expectedRevision: 0, action: .refresh))
        XCTAssertEqual(refresh.status, .accepted)
        XCTAssertEqual(refresh.snapshot?.suggestion?.taskID, task.id)
        XCTAssertNil(refresh.summary)

        store.start(store.currentPartyPlan)
        clock.addTimeInterval(35)
        let snapshot = store.makeWatchSnapshot()
        let completion = WatchPartyCommand(generation: snapshot.generation, expectedRevision: snapshot.revision,
                                           issuedAt: clock, action: .completeCurrent,
                                           actionLeaseToken: snapshot.actionLeaseToken,
                                           partyID: snapshot.activePartyID, taskID: task.id)
        let result = store.handleWatchCommand(completion)
        XCTAssertEqual(result.status, .accepted)
        XCTAssertEqual(result.summary?.elapsedSeconds, 35)
        XCTAssertEqual(result.summary?.completedTasks, 1)
        let eventID = "party-" + (try XCTUnwrap(completion.partyID))
        let award = try XCTUnwrap(store.stickerAwards.first(where: { $0.id == eventID }))
        let sticker = try XCTUnwrap(CollectionCatalog.sticker(award.stickerID))
        XCTAssertEqual(result.summary?.sticker, WatchStickerReward(imageName: sticker.imageName, title: sticker.title, showsArtwork: true))
        XCTAssertEqual(result.summary?.savedRewardEnvelope, false)

        let restored = PartyStore(fileURL: file, now: { clock }, installationID: "watch-test")
        let replay = restored.handleWatchCommand(completion)
        XCTAssertEqual(replay.summary, result.summary)
        XCTAssertEqual(restored.sessions.count, 1)
        XCTAssertEqual(restored.stickerAwards.filter { $0.id == eventID }, [award])

        defaults.set(true, forKey: PartyLocalKeys.quietRewards)
        let quietReplay = restored.handleWatchCommand(completion)
        XCTAssertEqual(quietReplay.summary?.sticker, WatchStickerReward(imageName: sticker.imageName, title: sticker.title, showsArtwork: false))
    }

    func testWatchTaskCompletionEarnsOneCollectionRewardAtTheEndOfAMix() throws {
        let file = fileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var clock = Date(timeIntervalSince1970: 10_000)
        let store = PartyStore(fileURL: file, now: { clock }, installationID: "watch-mix-reward-test")
        store.selectCollection("kitchen-disco")
        let tasks = [HouseholdTask(id: "watch-mix-wipe", name: "Wipe the table", estimateMinutes: 1),
                     HouseholdTask(id: "watch-mix-sort", name: "Sort the mail", estimateMinutes: 1)]
        for task in tasks { store.upsert(task) }
        let items = tasks.map { PartyItem(taskID: $0.id, scope: .full, title: $0.name, estimateMinutes: 1, steps: [], symbol: "sparkles") }
        store.start(PartyPlan(size: .small, minutes: 5, items: items))

        func finishCurrentTask() -> WatchPartyCommandResult {
            clock.addTimeInterval(15)
            let snapshot = store.makeWatchSnapshot()
            let command = WatchPartyCommand(generation: snapshot.generation, expectedRevision: snapshot.revision,
                                            issuedAt: clock, action: .completeCurrent,
                                            actionLeaseToken: snapshot.actionLeaseToken,
                                            partyID: snapshot.activePartyID, taskID: snapshot.activeItem?.taskID)
            return store.handleWatchCommand(command)
        }

        let first = finishCurrentTask()
        XCTAssertEqual(first.status, .accepted)
        XCTAssertEqual(first.snapshot?.activeItem?.taskID, tasks[1].id)
        XCTAssertNil(first.summary)
        XCTAssertTrue(store.rewardEvents.isEmpty)

        let last = finishCurrentTask()
        XCTAssertEqual(last.status, .accepted)
        XCTAssertEqual(last.summary?.completedTasks, 2)
        XCTAssertNotNil(last.summary?.sticker)
        XCTAssertEqual(store.rewardEvents.count, 1)
        XCTAssertEqual(store.stickerAwards.count, 1)
    }
}
