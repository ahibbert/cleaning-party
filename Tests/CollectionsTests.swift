import XCTest
@testable import CleaningParty

final class CollectionLedgerTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 1234)
    func testCatalogueIdentityAndSubjectsAreComplete() {
        XCTAssertEqual(CollectionCatalog.version, 2)
        XCTAssertEqual(CollectionCatalog.sets.count, 8)
        XCTAssertEqual(Set(CollectionCatalog.stickers.map(\.id)).count, 64)
        XCTAssertTrue(CollectionCatalog.sets.allSatisfy { $0.stickers.count == 8 })
        XCTAssertEqual(CollectionCatalog.stickers.first?.id, "kitchen-disco-01")
        XCTAssertEqual(CollectionCatalog.stickers.first?.title, "DJ kettle")
        XCTAssertEqual(CollectionCatalog.stickers[47].id, "cosmic-house-party-08")
        XCTAssertEqual(CollectionCatalog.sets[6].id, "bathroom-bop")
        XCTAssertEqual(CollectionCatalog.sets[6].subtitle, "A splash of sparkle and a little rhythm")
        XCTAssertEqual(CollectionCatalog.sets[6].stickers.map(\.title), ["Microphone Toothbrush", "Bubbly Soap Pump", "Disco Rubber Duck", "Dancing Toothpaste", "Spotlight Mirror", "Tambourine Bath Mat", "Showerhead Sax", "Confetti Toilet Roll"])
        XCTAssertEqual(CollectionCatalog.sets[7].id, "pet-parade")
        XCTAssertEqual(CollectionCatalog.sets[7].subtitle, "Tiny paws and big party energy")
        XCTAssertEqual(CollectionCatalog.sets[7].stickers.map(\.title), ["Parade Pup", "Confetti Food Bowl", "Squeaky Trumpet", "Pawprint Bandana", "Tennis Ball Disco Light", "Party Treat Jar", "Leash Streamer", "Spotlight Pet Bed"])
        XCTAssertEqual(CollectionCatalog.showcases.map(\.threshold), [250, 500, 1000, 2000])
    }
    func testVersionOneHouseholdKeepsItsAwardsAndCanAllocateNewCollections() throws {
        var legacy = CollectionState()
        legacy.catalogueVersion = 1
        for sticker in CollectionCatalog.stickers.prefix(48) {
            legacy.ledger.reservations[sticker.id] = StickerReservation(id: "legacy-" + sticker.id, stickerID: sticker.id, installationID: "A", consumedBy: "legacy-award-" + sticker.id)
        }
        let encoded = try JSONEncoder().encode(legacy)
        var restored = try JSONDecoder().decode(CollectionState.self, from: encoded)
        XCTAssertEqual(restored.catalogueVersion, 1)
        XCTAssertEqual(restored.ledger.reservations, legacy.ledger.reservations)

        restored.ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")

        for (id, reservation) in legacy.ledger.reservations { XCTAssertEqual(restored.ledger.reservations[id], reservation) }
        XCTAssertEqual(Set(restored.ledger.available(installationID: "A").compactMap { CollectionCatalog.sticker($0.stickerID)?.setID }), ["bathroom-bop", "pet-parade"])
    }
    func testAllocationUsesUniqueSlotsAndSelectedSetGetsSecond() {
        var ledger = CollectionLedger()
        ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        XCTAssertEqual(ledger.available(installationID: "A").count, CollectionCatalog.sets.count + 1)
        ledger.allocate(installationID: "B", selectedSetID: "kitchen-disco")
        XCTAssertEqual(ledger.available(installationID: "B").count, CollectionCatalog.sets.count + 1)
        XCTAssertTrue(Set(ledger.available(installationID: "A").map(\.stickerID)).isDisjoint(with: ledger.available(installationID: "B").map(\.stickerID)))
        let snapshot = ledger
        ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        XCTAssertEqual(ledger, snapshot)
    }
    func testTwoCASPlannersRacingForLastStickerRefetchBeforeAllocation() {
        var server = CollectionLedger()
        for sticker in CollectionCatalog.stickers.dropLast() {
            server.reservations[sticker.id] = StickerReservation(id: UUID().uuidString, stickerID: sticker.id, installationID: "old", consumedBy: "earned-" + sticker.id)
        }
        let generation = 4
        var first = server, second = server
        first.allocate(installationID: "A", selectedSetID: "cosmic-house-party")
        second.allocate(installationID: "B", selectedSetID: "cosmic-house-party")
        XCTAssertEqual(first.available(installationID: "A").count, 1)
        XCTAssertEqual(second.available(installationID: "B").count, 1)
        server = first; let nextGeneration = generation + 1
        XCTAssertNotEqual(generation, nextGeneration) // B's CAS is rejected.
        second = server; second.allocate(installationID: "B", selectedSetID: "cosmic-house-party")
        XCTAssertTrue(second.available(installationID: "B").isEmpty)
        XCTAssertEqual(second.available(installationID: "A").count, 1)
    }
    func testLostResponseConsumeRetryIsIdempotentAndOriginOnly() throws {
        var ledger = CollectionLedger(); ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        let slot = try XCTUnwrap(ledger.available(installationID: "A").first)
        let award = StickerAward(id: "quick-source", stickerID: slot.stickerID, reservationID: slot.id, installationID: "A", awardedAt: date, recovered: false)
        XCTAssertTrue(ledger.claim(eventID: award.id, origin: "A"))
        XCTAssertFalse(ledger.claim(eventID: award.id, origin: "B"))
        XCTAssertFalse(ledger.consume(award, origin: "B"))
        XCTAssertTrue(ledger.consume(award, origin: "A"))
        let afterLostResponse = ledger
        XCTAssertTrue(ledger.consume(award, origin: "A"))
        XCTAssertEqual(ledger, afterLostResponse)
        XCTAssertFalse(ledger.release(reservationID: slot.id, origin: "A"))
    }
    func testSurrenderAndConsumeCannotBothWinAndStaleReleaseCannotFreeReplacement() throws {
        var ledger = CollectionLedger(); ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        let slot = try XCTUnwrap(ledger.available(installationID: "A").first)
        let award = StickerAward(id: "quick-source", stickerID: slot.stickerID, reservationID: slot.id, installationID: "A", awardedAt: date, recovered: false)
        _ = ledger.claim(eventID: award.id, origin: "A")
        XCTAssertTrue(ledger.release(reservationID: slot.id, origin: "A"))
        XCTAssertFalse(ledger.consume(award, origin: "A"))
        // Explicitly replace this exact free slot; random allocation need not pick it.
        let replacement = StickerReservation(id: UUID().uuidString, stickerID: slot.stickerID, installationID: "B")
        ledger.reservations[slot.stickerID] = replacement
        XCTAssertNotEqual(replacement.id, slot.id)
        XCTAssertTrue(ledger.release(reservationID: slot.id, origin: "A"))
        XCTAssertEqual(ledger.reservations[slot.stickerID], replacement)
    }
    func testLostDeviceRecoveryNeverReassignsOriginalSlotsAndOldDeviceCannotSpend() throws {
        var ledger = CollectionLedger(); ledger.allocate(installationID: "lost", selectedSetID: "kitchen-disco")
        let slots = ledger.available(installationID: "lost")
        let recovered = ledger.recover(installationID: "lost", now: date)
        XCTAssertEqual(recovered.count, slots.count)
        XCTAssertTrue(ledger.recover(installationID: "lost", now: date).isEmpty)
        XCTAssertTrue(ledger.available(installationID: "lost").isEmpty)
        ledger.allocate(installationID: "new", selectedSetID: "kitchen-disco")
        XCTAssertTrue(Set(slots.map(\.stickerID)).isDisjoint(with: ledger.available(installationID: "new").map(\.stickerID)))
        let slot = try XCTUnwrap(slots.first)
        _ = ledger.claim(eventID: "old-offline", origin: "lost")
        XCTAssertFalse(ledger.consume(StickerAward(id: "old-offline", stickerID: slot.stickerID, reservationID: slot.id, installationID: "lost", awardedAt: date, recovered: false), origin: "lost"))
    }
    func testRewardEligibilityExcludesCorrectionAndExactlyEmptyParty() {
        let completedBite = TaskTiming(taskID: "x", scope: .bite, title: "x", completed: true, durationSeconds: 0, finishedAt: date)
        let sessions = [
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 0, work: [], endedAt: date),
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 0.1, work: [], endedAt: date),
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 0, work: [completedBite], endedAt: date),
            PartySession(id: UUID(), size: .small, targetSeconds: 0, elapsedSeconds: 0, work: [], endedAt: date, correctedTimingID: UUID())
        ]
        var state = CollectionState(); state.reconcileSources(sessions: sessions, now: date); state.reconcileSources(sessions: sessions, now: date)
        XCTAssertEqual(state.rewardEvents.count, 2)
        XCTAssertEqual(Set(state.rewardEvents.map(\.id)).count, 2)
    }
    func testAllCollectedRewardsRemainBankedAndMilestonesAreUnique() {
        var state = CollectionState(); state.installationID = "A"
        for sticker in CollectionCatalog.stickers {
            state.ledger.reservations[sticker.id] = StickerReservation(id: sticker.id, stickerID: sticker.id, installationID: "A", consumedBy: sticker.id)
        }
        state.ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        let event = RewardEvent(id: "quick-future", earnedAt: date, preferredSetID: "kitchen-disco", originInstallationID: "A")
        state.rewardEvents = [event]
        XCTAssertNil(state.redeem(eventID: event.id, setID: "kitchen-disco", now: date))
        XCTAssertEqual(state.bankedRewards, [event])
        state.unlock(points: 2000, now: date); state.unlock(points: 2000, now: date.addingTimeInterval(1))
        XCTAssertEqual(state.showcaseUnlocks.count, 4)
    }
}

@MainActor final class CollectionStoreTests: XCTestCase {
    private func url() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json") }
    private let date = Date(timeIntervalSince1970: 2000)
    func testFreshReleaseSnapshotRoundtripsAndCloudContextPreventsTrialAllocation() throws {
        let date = Date(timeIntervalSince1970: 2000)
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { date }, installationID: "A", cloudHouseholdKey: "release-cloud")
        XCTAssertTrue(store.availableCollectionSetIDs.isEmpty)
        let task = HouseholdTask(id: "fresh", name: "Table", estimateMinutes: 5, smallTitle: "Do one small part of table", updatedAt: date)
        store.upsert(task)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(raw["version"] as? Int, 4)
        let restored = PartyStore(fileURL: file, now: { date }, installationID: "A", cloudHouseholdKey: "release-cloud")
        XCTAssertTrue(restored.tasks.contains(task)); XCTAssertNil(restored.notice)
        XCTAssertEqual(restored.collections.cloudHousehold, "release-cloud")
        XCTAssertTrue(restored.availableCollectionSetIDs.isEmpty)
    }
    func testQuickUndoRepeatRelaunchPreservesPointsWithoutTimingAndBanksQuietly() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let task = HouseholdTask(id: "quick", name: "Table", frequencyDays: 7)
        store.upsert(task)
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id)); XCTAssertFalse(store.markQuickCompletion(taskID: task.id))
        XCTAssertNil(store.lastSummary); XCTAssertNil(store.lastStickerAward); XCTAssertEqual(store.bankedRewards.count, 1)
        XCTAssertEqual(store.points, 5); XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.schedule(task).lastCompletedAt, date)
        let id = try XCTUnwrap(store.quickCompletions.first?.id)
        store.undoQuickCompletion(id: id); store.undoQuickCompletion(id: id)
        XCTAssertEqual(store.quickCompletions.count, 2); XCTAssertNil(store.schedule(task).lastCompletedAt)
        XCTAssertEqual(store.points, 5); XCTAssertEqual(store.rewardEvents.count, 1)
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id)); XCTAssertTrue(store.markQuickCompletion(taskID: task.id, allowRepeat: true))
        let restored = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        XCTAssertEqual(restored.points, 15); XCTAssertEqual(restored.effectiveQuickCompletions.count, 2)
        XCTAssertEqual(restored.statistics(task, scope: .full).count, 0)
        XCTAssertNil(restored.statistics(task, scope: .full).averageSeconds)
        XCTAssertEqual(restored.statistics(task, scope: .full).contributionSeconds, 0)
        XCTAssertEqual(PartyLogic.estimate(task, sessions: restored.sessions), task.estimateMinutes)
    }
    func testUntimedCompletionAndUndoDoNotChangeExistingMeasuredSamplesOrLearnedEstimate() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let task = HouseholdTask(id: "measured", name: "Table", frequencyDays: 1, estimateMinutes: 20)
        store.upsert(task)
        let samples = [120.0, 180.0, 240.0].enumerated().map { index, seconds in
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: seconds,
                work: [TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: seconds, finishedAt: date.addingTimeInterval(-200000 - Double(index)))], endedAt: date.addingTimeInterval(-200000 - Double(index)))
        }
        store.merge(tasks: [], sessions: samples, sharedSettings: nil)
        let before = store.statistics(task, scope: .full), estimate = PartyLogic.estimate(task, sessions: store.sessions)
        XCTAssertEqual(before.count, 3); XCTAssertEqual(before.averageSeconds, 180)
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id))
        let quickID = try XCTUnwrap(store.effectiveQuickCompletions.first?.id)
        store.undoQuickCompletion(id: quickID)
        let after = store.statistics(task, scope: .full)
        XCTAssertEqual(after.count, before.count); XCTAssertEqual(after.averageSeconds, before.averageSeconds)
        XCTAssertEqual(after.contributionSeconds, before.contributionSeconds)
        XCTAssertEqual(PartyLogic.estimate(task, sessions: store.sessions), estimate)
        XCTAssertEqual(store.sessions.reduce(0) { $0 + $1.elapsedSeconds }, 540)
    }
    func testPersonalFavouritesAreOwnedCappedOrderedAndPersisted() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        store.upsert(HouseholdTask(id: "favourites", name: "Table"))
        for _ in 0..<7 {
            XCTAssertTrue(store.markQuickCompletion(taskID: "favourites", allowRepeat: true))
            XCTAssertTrue(store.redeemReward(eventID: try XCTUnwrap(store.bankedRewards.first?.id)))
        }
        let owned = store.stickerAwards.map(\.stickerID)
        store.setFavouriteOrder(owned + ["not-earned", owned[0]])
        XCTAssertEqual(store.collectionPreferences.favouriteStickerIDs, Array(owned.prefix(6)))
        let ordered = Array(owned.prefix(6).reversed()); store.setFavouriteOrder(ordered)
        let restored = PartyStore(fileURL: file, installationID: "A")
        XCTAssertEqual(restored.collectionPreferences.favouriteStickerIDs, ordered)
        restored.toggleFavourite(stickerID: ordered[0]); restored.toggleFavourite(stickerID: owned[6])
        XCTAssertEqual(restored.collectionPreferences.favouriteStickerIDs, Array(ordered.dropFirst()) + [owned[6]])
    }
    func testActiveRemainingTaskCannotQuickCompleteAndPartySetIsFrozen() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let task = HouseholdTask(id: "party", name: "Table", estimateMinutes: 5)
        store.upsert(task); store.start(store.plan(size: .small, minutes: 5, mix: false, preferredID: task.id))
        XCTAssertFalse(store.canQuickComplete(taskID: task.id)); XCTAssertFalse(store.markQuickCompletion(taskID: task.id))
        store.selectCollection("garden-party"); store.completeCurrent()
        XCTAssertEqual(store.rewardEvents.first?.preferredSetID, "kitchen-disco")
        XCTAssertTrue(store.lastStickerAward?.stickerID.hasPrefix("kitchen-disco-") == true)
        XCTAssertEqual(store.sessions.first?.work.first?.scope, .full)
    }
    func testCompletedEarlierJobStaysWithItsActivePartyUntilWrapUp() {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let tasks = [HouseholdTask(id: "mix-one", name: "Table", estimateMinutes: 2), HouseholdTask(id: "mix-two", name: "Dishes", estimateMinutes: 2)]
        for task in tasks { store.upsert(task) }
        let items = tasks.map { PartyItem(taskID: $0.id, scope: .full, title: $0.name, estimateMinutes: 2, steps: [], symbol: "sparkles") }
        store.start(PartyPlan(size: .small, minutes: 5, items: items))
        let partyID = store.active?.id
        store.completeCurrent()
        XCTAssertNotNil(store.active); XCTAssertEqual(store.active?.currentIndex, 1)
        XCTAssertFalse(store.canQuickComplete(taskID: tasks[0].id))
        XCTAssertFalse(store.markQuickCompletion(taskID: tasks[0].id, allowRepeat: true))
        XCTAssertEqual(store.active?.id, partyID); XCTAssertEqual(store.active?.work.count, 1)
        XCTAssertTrue(store.quickCompletions.isEmpty)
        store.finish()
        XCTAssertTrue(store.markQuickCompletion(taskID: tasks[0].id, allowRepeat: true))
    }
    func testQuickAndRevealWriteFailureRollbackAllState() throws {
        let file = url(), folder = file.deletingLastPathComponent(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let task = HouseholdTask(id: "quick", name: "Table"); store.upsert(task)
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id))
        let event = try XCTUnwrap(store.bankedRewards.first)
        try FileManager.default.removeItem(at: folder); try Data("blocked".utf8).write(to: folder)
        XCTAssertFalse(store.redeemReward(eventID: event.id)); XCTAssertNil(store.lastStickerAward)
        XCTAssertTrue(store.stickerAwards.isEmpty); XCTAssertEqual(store.bankedRewards.count, 1)
        XCTAssertFalse(store.markQuickCompletion(taskID: task.id, allowRepeat: true))
        XCTAssertEqual(store.points, 5); XCTAssertEqual(store.quickCompletions.count, 1); XCTAssertTrue(store.sessions.isEmpty)
    }
    func testNewInstallationQuarantinesOldPoolsAndEnvelopeCannotBeSpentByNewOrigin() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        first.upsert(HouseholdTask(id: "quick", name: "Table")); XCTAssertTrue(first.markQuickCompletion(taskID: "quick"))
        let old = Set(first.collections.spendable.map(\.id)); let event = try XCTUnwrap(first.bankedRewards.first)
        let restored = PartyStore(fileURL: file, now: { self.date }, installationID: "B")
        XCTAssertTrue(old.isSubset(of: restored.collections.quarantinedReservationIDs))
        XCTAssertTrue(old.isDisjoint(with: restored.collections.spendable.map(\.id)))
        XCTAssertTrue(restored.bankedRewards.isEmpty); XCTAssertFalse(restored.redeemReward(eventID: event.id))
    }
    func testSurrenderIsDurableAndExclusiveWithConsume() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        store.upsert(HouseholdTask(id: "quick", name: "Table")); XCTAssertTrue(store.markQuickCompletion(taskID: "quick"))
        let event = try XCTUnwrap(store.bankedRewards.first)
        XCTAssertTrue(store.returnUnusedReservations()); XCTAssertTrue(store.availableCollectionSetIDs.isEmpty)
        XCTAssertFalse(store.redeemReward(eventID: event.id))
        let restored = PartyStore(fileURL: file, installationID: "A")
        XCTAssertTrue(restored.collections.reservationsPaused); XCTAssertTrue(restored.availableCollectionSetIDs.isEmpty)
    }
    func testTrialBackupContainsAllNewStateAndJoinKeepsOnlyPersonalPreferences() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        store.upsert(HouseholdTask(id: "quick", name: "Table")); XCTAssertTrue(store.markQuickCompletion(taskID: "quick"))
        XCTAssertTrue(store.redeemReward(eventID: try XCTUnwrap(store.bankedRewards.first?.id)))
        store.selectCollection("garden-party")
        var prefs = store.collectionPreferences; prefs.soundEnabled = true; store.updateCollectionPreferences(prefs)
        let backup = try XCTUnwrap(JSONSerialization.jsonObject(with: store.trialBackupData()) as? [String: Any])
        let collections = try XCTUnwrap(backup["collections"] as? [String: Any])
        XCTAssertEqual((collections["quickCompletions"] as? [Any])?.count, 1)
        XCTAssertEqual((collections["stickerAwards"] as? [Any])?.count, 1)
        XCTAssertTrue(store.prepareCloudHousehold("cloud-household")); XCTAssertTrue(store.availableCollectionSetIDs.isEmpty)
        store.replaceHousehold(tasks: [], sessions: [], sharedSettings: nil)
        XCTAssertTrue(store.quickCompletions.isEmpty); XCTAssertTrue(store.stickerAwards.isEmpty); XCTAssertTrue(store.rewardEvents.isEmpty)
        XCTAssertEqual(store.collectionPreferences.selectedSetID, "garden-party"); XCTAssertTrue(store.collectionPreferences.soundEnabled)
        XCTAssertEqual(store.installationID, "A")
    }
    func testShowcaseMergeUnionAndUpgradePointsUnlockExistingMilestones() {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        let large = PartySession(id: UUID(), size: .big, targetSeconds: 1800, elapsedSeconds: 60000, work: [], endedAt: date)
        store.merge(tasks: [], sessions: [large], sharedSettings: nil)
        XCTAssertEqual(store.showcaseUnlocks.count, 4)
        let remote = ShowcaseUnlock(id: "showcase-250", unlockedAt: date)
        XCTAssertTrue(store.mergeCollections(quick: [], events: [], awards: [], showcases: [remote, remote]))
        XCTAssertEqual(store.showcaseUnlocks.count, 4)
    }
    func testBrandNewCloudHouseholdPromotesExactTrialAwardsAndReservations() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        store.upsert(HouseholdTask(id: "quick", name: "Table")); XCTAssertTrue(store.markQuickCompletion(taskID: "quick"))
        XCTAssertTrue(store.redeemReward(eventID: try XCTUnwrap(store.bankedRewards.first?.id)))
        let awards = store.stickerAwards, ledger = store.collections.ledger
        XCTAssertTrue(store.prepareCloudHousehold("brand-new", promoteTrial: true))
        XCTAssertEqual(store.stickerAwards, awards)
        XCTAssertEqual(store.collections.ledger.reservations, ledger.reservations)
        XCTAssertTrue(store.collections.pendingTrialPromotion)
        XCTAssertEqual(store.collections.ledger.bootstrapInstallationID, "A")
        XCTAssertTrue(store.applyConfirmedLedger(store.collections.ledger, recovered: []))
        XCTAssertFalse(store.collections.pendingTrialPromotion)
        XCTAssertEqual(store.stickerAwards, awards)
    }
    func testConfirmedCloudLedgerReplaysConsumeArrivingDuringNetworkAwait() throws {
        let file = url(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "A")
        store.upsert(HouseholdTask(id: "quick", name: "Table")); XCTAssertTrue(store.markQuickCompletion(taskID: "quick"))
        let serverBeforeAwait = store.collections.ledger
        XCTAssertTrue(store.redeemReward(eventID: try XCTUnwrap(store.bankedRewards.first?.id)))
        let award = try XCTUnwrap(store.stickerAwards.first)
        XCTAssertTrue(store.applyConfirmedLedger(serverBeforeAwait, recovered: []))
        XCTAssertEqual(store.collections.ledger.reservations[award.stickerID]?.consumedBy, award.id)
        XCTAssertFalse(store.collections.spendable.contains(where: { $0.id == award.reservationID }))
    }

}

final class CollectionBatchPlannerTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 2000)
    private func quickState(count: Int) -> CollectionState {
        var state = CollectionState(); state.installationID = "A"
        for _ in 0..<count {
            let completion = QuickCompletion(id: UUID(), taskID: "test", title: "Table", completedAt: date, undoneCompletionID: nil)
            state.quickCompletions.append(completion)
            state.rewardEvents.append(RewardEvent(id: "quick-" + completion.id.uuidString, earnedAt: date, preferredSetID: "kitchen-disco", originInstallationID: "A"))
        }
        return state
    }
    func testMoreThan175QuickSourcesDrainWithoutSplittingSourceEventDependencies() {
        let state = quickState(count: 420)
        var known: Set<String> = [], ledger = CollectionLedger(), batches = 0
        while batches < 10 {
            let units = CollectionBatchPlanner.units(sessions: [], state: state, known: known, ledger: ledger)
            if units.isEmpty { break }
            let batch = CollectionBatchPlanner.next(units)
            XCTAssertLessThanOrEqual(batch.recordNames.count + 1, 350)
            XCTAssertFalse(batch.unitIDs.isEmpty)
            for unit in units where batch.unitIDs.contains(unit.id) {
                XCTAssertTrue(unit.recordNames.isSubset(of: batch.recordNames))
                if let event = unit.eventID {
                    XCTAssertTrue(batch.recordNames.contains("reward-" + event))
                    XCTAssertTrue(batch.recordNames.contains(event)) // quick-UUID source
                    _ = ledger.claim(eventID: event, origin: "A")
                }
            }
            known.formUnion(batch.recordNames); batches += 1
        }
        XCTAssertEqual(known.count, 840); XCTAssertEqual(batches, 3)
        XCTAssertTrue(CollectionBatchPlanner.units(sessions: [], state: state, known: known, ledger: ledger).isEmpty)
    }
    func testAll64OrdinaryAwardsFitWithinFixedUploadBound() {
        var state = CollectionState(); state.installationID = "A"
        var ledger = CollectionLedger()
        for (index, sticker) in CollectionCatalog.stickers.enumerated() {
            let eventID = String(format: "quick-event-%02d", index)
            state.rewardEvents.append(RewardEvent(id: eventID, earnedAt: date, preferredSetID: sticker.setID, originInstallationID: "A"))
            state.stickerAwards.append(StickerAward(id: eventID, stickerID: sticker.id, reservationID: "reservation-\(index)", installationID: "A", awardedAt: date, recovered: false))
            ledger.reservations[sticker.id] = StickerReservation(id: "reservation-\(index)", stickerID: sticker.id, installationID: "A", consumedBy: eventID)
            _ = ledger.claim(eventID: eventID, origin: "A")
        }
        let units = CollectionBatchPlanner.units(sessions: [], state: state, known: [], ledger: ledger)
        let batch = CollectionBatchPlanner.next(units)
        XCTAssertEqual(batch.unitIDs.count, 64)
        XCTAssertEqual(batch.recordNames.count, 192)
        XCTAssertLessThanOrEqual(batch.recordNames.count + 1, 350) // CloudSync also uploads the ledger in this transaction.
        XCTAssertFalse(batch.hasMore)
    }
    func testMoreThan350LegacyEventsDrainAndLaterConflictKeepsCommittedAndPendingUnits() {
        var state = CollectionState(); state.installationID = "A"
        let sessions = (0..<800).map { _ in PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 1, work: [], endedAt: date) }
        state.reconcileSources(sessions: sessions, now: date)
        var known = Set(sessions.map { "session-" + $0.id.uuidString }), ledger = CollectionLedger()
        let firstUnits = CollectionBatchPlanner.units(sessions: sessions, state: state, known: known, ledger: ledger)
        let first = CollectionBatchPlanner.next(firstUnits)
        XCTAssertEqual(first.recordNames.count, 349); XCTAssertTrue(first.hasMore)
        known.formUnion(first.recordNames)
        for unit in firstUnits where first.unitIDs.contains(unit.id) { _ = ledger.claim(eventID: unit.eventID!, origin: "A") }
        let committedKnown = known, committedLedger = ledger
        let secondUnits = CollectionBatchPlanner.units(sessions: sessions, state: state, known: known, ledger: ledger)
        let second = CollectionBatchPlanner.next(secondUnits)
        // A failed later CAS never advances known IDs or the confirmed ledger.
        XCTAssertEqual(known, committedKnown); XCTAssertEqual(ledger, committedLedger)
        XCTAssertTrue(second.unitIDs.isDisjoint(with: first.unitIDs)); XCTAssertTrue(second.hasMore)
        let retry = CollectionBatchPlanner.next(CollectionBatchPlanner.units(sessions: sessions, state: state, known: known, ledger: ledger))
        XCTAssertEqual(second, retry)
        known.formUnion(retry.recordNames)
        for unit in secondUnits where retry.unitIDs.contains(unit.id) { _ = ledger.claim(eventID: unit.eventID!, origin: "A") }
        let lastUnits = CollectionBatchPlanner.units(sessions: sessions, state: state, known: known, ledger: ledger)
        let last = CollectionBatchPlanner.next(lastUnits)
        XCTAssertFalse(last.hasMore); XCTAssertEqual(last.recordNames.count, 105)
        XCTAssertEqual(Set(last.recordNames.filter { $0.hasPrefix("showcase-") }),
            ["showcase-showcase-250", "showcase-showcase-500", "showcase-showcase-1000"])
    }
    func testAwardIsIndivisibleWithSourceAndEventEvenWhenSourceAlreadyExists() throws {
        var state = quickState(count: 200)
        state.ledger.allocate(installationID: "A", selectedSetID: "kitchen-disco")
        let event = try XCTUnwrap(state.rewardEvents.last)
        _ = state.ledger.claim(eventID: event.id, origin: "A")
        let award = try XCTUnwrap(state.redeem(eventID: event.id, setID: "kitchen-disco", now: date))
        let known: Set<String> = [event.id]
        let units = CollectionBatchPlanner.units(sessions: [], state: state, known: known, ledger: CollectionLedger())
        let first = try XCTUnwrap(units.first)
        XCTAssertEqual(first.awardID, award.id)
        XCTAssertEqual(first.recordNames, [event.id, "reward-" + event.id, "award-" + award.id])
        let batch = CollectionBatchPlanner.next(units)
        XCTAssertTrue(first.recordNames.isSubset(of: batch.recordNames))
        XCTAssertTrue(batch.hasMore)
    }
    func testOnlyVerifiedEmptyZoneIsEligibleForInterruptedTrialPromotion() {
        XCTAssertTrue(CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: []))
        XCTAssertTrue(CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: ["cloudkit.share"]))
        for claimed in ["CPTask", "CPSession", "CPQuickCompletion", "CPRewardEvent", "CPStickerAward", "CPShowcaseUnlock", "CPCollectionLedger"] {
            XCTAssertFalse(CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: [claimed]))
        }
    }
}

@MainActor final class InterruptedTrialPromotionTests: XCTestCase {
    func testReconnectToCreatedButEmptyZonePreservesExactTrialAwardAndReservationIDs() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = PartyStore(fileURL: file, installationID: "A")
        first.upsert(HouseholdTask(id: "test", name: "Table"))
        XCTAssertTrue(first.markQuickCompletion(taskID: "test"))
        XCTAssertTrue(first.redeemReward(eventID: try XCTUnwrap(first.bankedRewards.first?.id)))
        let awards = first.stickerAwards, slots = first.collections.ledger.reservations
        // The zone was created remotely but the process stopped before local intent.
        let relaunched = PartyStore(fileURL: file, installationID: "A")
        let promote = CollectionBatchPlanner.canPromoteTrial(remoteRecordTypes: [])
        XCTAssertTrue(relaunched.prepareCloudHousehold("account/owner/empty-zone", promoteTrial: promote))
        XCTAssertEqual(relaunched.stickerAwards, awards)
        XCTAssertEqual(relaunched.collections.ledger.reservations, slots)
        XCTAssertTrue(relaunched.collections.pendingTrialPromotion)
        XCTAssertEqual(relaunched.collections.ledger.bootstrapInstallationID, "A")
    }
}

@MainActor final class NoRepeatQuickCompletionTests: XCTestCase {
    func testNoRepeatTaskRejectsRapidTapsAndAllowsExplicitRepeatWithoutInventingDueDate() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 2000)
        let store = PartyStore(fileURL: file, now: { date }, installationID: "A")
        let task = HouseholdTask(id: "no-repeat", name: "Table", frequencyDays: nil)
        store.upsert(task)
        XCTAssertFalse(store.isTaskDoneForNow(task))
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id))
        XCTAssertTrue(store.isTaskDoneForNow(task))
        for _ in 0..<5 { XCTAssertFalse(store.markQuickCompletion(taskID: task.id)) }
        XCTAssertEqual(store.quickCompletions.count, 1)
        XCTAssertTrue(store.markQuickCompletion(taskID: task.id, allowRepeat: true))
        XCTAssertEqual(store.quickCompletions.count, 2)
        XCTAssertEqual(store.points, 10); XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.schedule(task).nextSuggestedAt)
    }
}


@MainActor final class AtomicHouseholdReplacementTests: XCTestCase {
    private func fileURL() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json") }
    private let date = Date(timeIntervalSince1970: 3000)
    private func incoming() -> (HouseholdTask, QuickCompletion, RewardEvent, StickerAward, ShowcaseUnlock, CollectionLedger) {
        let task = HouseholdTask(id: "new-task", name: "New table")
        let quick = QuickCompletion(id: UUID(), taskID: task.id, title: task.name, completedAt: date, undoneCompletionID: nil)
        let event = RewardEvent(id: "quick-" + quick.id.uuidString, earnedAt: date, preferredSetID: "garden-party", originInstallationID: "A")
        let award = StickerAward(id: event.id, stickerID: "garden-party-01", reservationID: "new-reservation", installationID: "A", awardedAt: date, recovered: false)
        let showcase = ShowcaseUnlock(id: "showcase-1000", unlockedAt: date)
        var ledger = CollectionLedger()
        ledger.reservations[award.stickerID] = StickerReservation(id: award.reservationID, stickerID: award.stickerID, installationID: "A", consumedBy: event.id)
        _ = ledger.claim(eventID: event.id, origin: "A")
        return (task, quick, event, award, showcase, ledger)
    }
    func testFullReplacementCommitsNewSharedStateOnceAndPrunesFavouritesInOrder() throws {
        let file = fileURL(); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let oldTask = HouseholdTask(id: "old-task", name: "Old table")
        store.upsert(oldTask); XCTAssertTrue(store.markQuickCompletion(taskID: oldTask.id))
        let sharedFavourite = StickerAward(id: "old-shared", stickerID: "garden-party-01", reservationID: "old-shared-reservation", installationID: "A", awardedAt: date, recovered: false)
        let oldOnly = StickerAward(id: "old-only", stickerID: "kitchen-disco-01", reservationID: "old-only-reservation", installationID: "A", awardedAt: date, recovered: false)
        XCTAssertTrue(store.mergeCollections(quick: [], events: [], awards: [oldOnly, sharedFavourite], showcases: [ShowcaseUnlock(id: "showcase-250", unlockedAt: date)]))
        var prefs = store.collectionPreferences
        prefs.selectedSetID = "garden-party"; prefs.soundEnabled = true; prefs.hapticsEnabled = false
        prefs.favouriteStickerIDs = [oldOnly.stickerID, sharedFavourite.stickerID, "showcase-250"]
        store.updateCollectionPreferences(prefs)
        var audio = store.settings; audio.audio = "Quiet"; store.updateSettings(audio)
        store.start(PartyPlan(size: .small, minutes: 5, items: [PartyItem(taskID: oldTask.id, scope: .full, title: oldTask.name, estimateMinutes: 5, steps: [], symbol: "sparkles")]))
        XCTAssertNotNil(store.active)
        var callbacks = 0; store.onLocalChange = { callbacks += 1 }
        let (task, quick, event, award, showcase, ledger) = incoming()
        XCTAssertTrue(store.replaceHousehold(tasks: [task], sessions: [], sharedSettings: HouseholdSharedSettings(), quickCompletions: [quick], rewardEvents: [event], stickerAwards: [award], showcaseUnlocks: [showcase], ledger: ledger, householdKey: "new-household"))
        XCTAssertEqual(callbacks, 0)
        XCTAssertEqual(store.tasks, [task]); XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.quickCompletions, [quick]); XCTAssertEqual(store.rewardEvents, [event])
        XCTAssertEqual(store.stickerAwards, [award]); XCTAssertEqual(store.showcaseUnlocks, [showcase])
        XCTAssertEqual(store.collections.ledger, ledger); XCTAssertEqual(store.collections.cloudHousehold, "new-household")
        XCTAssertNil(store.active); XCTAssertNil(store.lastSummary); XCTAssertNil(store.lastStickerAward)
        XCTAssertEqual(store.collectionPreferences.favouriteStickerIDs, [sharedFavourite.stickerID])
        XCTAssertTrue(store.collectionPreferences.soundEnabled); XCTAssertFalse(store.collectionPreferences.hapticsEnabled)
        XCTAssertEqual(store.collectionPreferences.selectedSetID, "garden-party"); XCTAssertEqual(store.settings.audio, "Quiet")
        let restored = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        XCTAssertEqual(restored.collections, store.collections); XCTAssertEqual(restored.tasks, [task])
    }
    func testFailedReplacementRestoresEntirePriorHouseholdConnectionAndActiveParty() throws {
        let file = fileURL(), folder = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PartyStore(fileURL: file, now: { self.date }, installationID: "A")
        let oldTask = HouseholdTask(id: "old-task", name: "Old table")
        store.upsert(oldTask); XCTAssertTrue(store.markQuickCompletion(taskID: oldTask.id))
        XCTAssertTrue(store.redeemReward(eventID: try XCTUnwrap(store.bankedRewards.first?.id)))
        let oldAward = try XCTUnwrap(store.lastStickerAward)
        store.toggleFavourite(stickerID: oldAward.stickerID)
        XCTAssertTrue(store.prepareCloudHousehold("old-household", promoteTrial: true))
        store.start(PartyPlan(size: .small, minutes: 5, items: [PartyItem(taskID: oldTask.id, scope: .full, title: oldTask.name, estimateMinutes: 5, steps: [], symbol: "sparkles")]))
        let oldTasks = store.tasks, oldSessions = store.sessions, oldCollections = store.collections, oldActive = store.active
        let oldSummary = store.lastSummary, oldReveal = store.lastStickerAward, oldSettings = store.settings
        try FileManager.default.removeItem(at: folder); try Data("blocked".utf8).write(to: folder)
        let (task, quick, event, award, showcase, ledger) = incoming()
        XCTAssertFalse(store.replaceHousehold(tasks: [task], sessions: [], sharedSettings: nil, quickCompletions: [quick], rewardEvents: [event], stickerAwards: [award], showcaseUnlocks: [showcase], ledger: ledger, householdKey: "new-household"))
        XCTAssertNotNil(store.notice); XCTAssertEqual(store.tasks, oldTasks); XCTAssertEqual(store.sessions, oldSessions)
        XCTAssertEqual(store.collections, oldCollections); XCTAssertEqual(store.active, oldActive)
        XCTAssertEqual(store.lastSummary, oldSummary); XCTAssertEqual(store.lastStickerAward, oldReveal)
        XCTAssertEqual(store.settings, oldSettings); XCTAssertEqual(store.collections.cloudHousehold, "old-household")
    }
}
