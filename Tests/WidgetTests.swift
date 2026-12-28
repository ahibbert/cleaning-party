import XCTest
@testable import CleaningParty

final class WidgetSnapshotTests: XCTestCase {
    func testRoutesRejectUntrustedShapes() throws {
        let epoch = UUID(), item = WidgetSuggestion(taskID: "a", scope: "bite", title: "A", minutes: 2)
        let date = Date()
        let snapshot = PartyWidgetSnapshot(epoch: epoch, createdAt: date, expiresAt: date.addingTimeInterval(3600), preferences: WidgetPlanningPreferences(size: "small", minutes: 5, lightEffort: false), state: .ready, suggestions: [item])
        let url = try XCTUnwrap(snapshot.startURL(for: item))
        XCTAssertEqual(WidgetRoute(url: url), .start(epoch: epoch, token: item.id))
        XCTAssertEqual(WidgetRoute(url: PartyWidgetConstants.homeURL), .home)
        for suffix in ["&task=arbitrary", "&epoch=\(epoch)", "#fragment"] { XCTAssertNil(WidgetRoute(url: try XCTUnwrap(URL(string: url.absoluteString + suffix)))) }
        for raw in ["https://start?epoch=\(epoch)&token=\(item.id)", "cleaningparty-widget://start/path", "cleaningparty-widget://home?start=1", "cleaningparty-widget://start?epoch=no&token=no", "cleaningparty-widget://user@home", "cleaningparty-widget://home:123"] { XCTAssertNil(WidgetRoute(url: try XCTUnwrap(URL(string: raw)))) }
    }
    func testLegacySuggestionDecodesWithoutPicture() throws {
        let data = Data("""
        {"id":"00000000-0000-0000-0000-000000000001","taskID":"a","scope":"bite","title":"A","minutes":2}
        """.utf8)
        XCTAssertNil(try JSONDecoder().decode(WidgetSuggestion.self, from: data).symbol)
    }
    func testSwapIsLocalEpochScopedAndRejectsRedeliveryAndExpiry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = WidgetSnapshotStorage(root: root), date = Date()
        let a = WidgetSuggestion(taskID: "a", scope: "full", title: "A", minutes: 2), b = WidgetSuggestion(taskID: "b", scope: "bite", title: "B", minutes: 3)
        let snapshot = PartyWidgetSnapshot(epoch: UUID(), createdAt: date, expiresAt: date.addingTimeInterval(3600), preferences: WidgetPlanningPreferences(size: "small", minutes: 5, lightEffort: false), state: .ready, suggestions: [a, b])
        try storage.write(snapshot)
        XCTAssertTrue(try storage.cycle(epoch: snapshot.epoch, displayedToken: a.id, at: date))
        XCTAssertEqual(storage.selected(in: snapshot), b)
        XCTAssertEqual(storage.read(), snapshot) // Household/app-authored snapshot untouched.
        XCTAssertFalse(try storage.cycle(epoch: snapshot.epoch, displayedToken: a.id, at: date))
        XCTAssertFalse(try storage.cycle(epoch: UUID(), displayedToken: b.id, at: date))
        XCTAssertFalse(try storage.cycle(epoch: snapshot.epoch, displayedToken: b.id, at: snapshot.expiresAt))
        var changed = snapshot; changed.epoch = UUID(); try storage.write(changed)
        XCTAssertEqual(storage.selected(in: changed), a)
    }
}

@MainActor final class WidgetStartTests: XCTestCase {
    private func fixture() throws -> (URL, PartyStore, WidgetSnapshotStorage, UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WidgetTests-" + UUID().uuidString)
        let store = PartyStore(fileURL: root.appendingPathComponent("household.json"), installationID: "widget-tests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WidgetTests-" + UUID().uuidString))
        defaults.set("small", forKey: "party.local.lastSize"); defaults.set(5, forKey: "party.local.lastMinutes")
        return (root, store, WidgetSnapshotStorage(root: root.appendingPathComponent("widget")), defaults)
    }
    private func startURL(_ store: PartyStore, _ storage: WidgetSnapshotStorage, _ defaults: UserDefaults) throws -> URL {
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        let snapshot = try XCTUnwrap(storage.read())
        return try XCTUnwrap(snapshot.startURL(for: XCTUnwrap(storage.selected(in: snapshot))))
    }
    func testPictureMetadataRefreshKeepsExistingActionToken() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults)
        var legacy = try XCTUnwrap(storage.read())
        let token = try XCTUnwrap(legacy.suggestions.first?.id)
        for index in legacy.suggestions.indices { legacy.suggestions[index].symbol = nil }
        try storage.write(legacy)
        XCTAssertTrue(try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date()))
        let refreshed = try XCTUnwrap(storage.read())
        XCTAssertEqual(refreshed.suggestions.first?.id, token)
        XCTAssertNotNil(refreshed.suggestions.first?.symbol)
        XCTAssertTrue(store.handleWidgetURL(url, storage: storage, defaults: defaults))
    }
    func testStartSurvivesColdLaunchAndRepeatedDeliveryKeepsOriginalTimer() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults)
        let reopened = PartyStore(fileURL: root.appendingPathComponent("household.json"), installationID: "widget-tests")
        XCTAssertFalse(try reopened.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date()))
        XCTAssertTrue(reopened.handleWidgetURL(url, storage: storage, defaults: defaults))
        let active = try XCTUnwrap(reopened.active)
        XCTAssertTrue(reopened.handleWidgetURL(url, storage: storage, defaults: defaults))
        XCTAssertEqual(reopened.active, active)
        XCTAssertTrue(reopened.sessions.isEmpty); XCTAssertEqual(reopened.points, 0)
        reopened.finish()
        XCTAssertFalse(reopened.handleWidgetURL(url, storage: storage, defaults: defaults))
    }
    func testDeletedTaskPreferenceChangeAndFencesRejectOldStart() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let firstURL = try startURL(store, storage, defaults)
        defaults.set(true, forKey: "party.local.effort")
        XCTAssertFalse(store.handleWidgetURL(firstURL, storage: storage, defaults: defaults)); XCTAssertNil(store.active)
        defaults.set(false, forKey: "party.local.effort")
        let url = try startURL(store, storage, defaults)
        let selected = try XCTUnwrap(storage.selected(in: XCTUnwrap(storage.read())))
        store.delete(try XCTUnwrap(store.tasks.first(where: { $0.id == selected.taskID })))
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults)); XCTAssertNil(store.active)
        let fencedURL = try startURL(store, storage, defaults)
        store.lifecycleMutationBlocked = true
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        XCTAssertEqual(storage.read()?.state, .blocked)
        XCTAssertFalse(store.handleWidgetURL(fencedURL, storage: storage, defaults: defaults))
        store.lifecycleMutationBlocked = false
        XCTAssertFalse(store.handleWidgetURL(fencedURL, storage: storage, defaults: defaults))
    }
    func testResetRejectsOldTokenEvenWithSameSeedTaskIDs() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults)
        XCTAssertTrue(store.resetForNewLocalHousehold())
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults)); XCTAssertNil(store.active)
        let resetURL = try startURL(store, storage, defaults), resetEpoch = store.widgetActionEpoch
        let newInstallation = PartyStore(fileURL: root.appendingPathComponent("household.json"), installationID: "different-widget-installation")
        XCTAssertNotEqual(newInstallation.widgetActionEpoch, resetEpoch)
        XCTAssertFalse(newInstallation.handleWidgetURL(resetURL, storage: storage, defaults: defaults))
        XCTAssertNil(newInstallation.active)
    }
    func testUnchangedCloudPollAndUnrelatedSettingsSaveKeepDisplayedAction() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults), original = try XCTUnwrap(storage.read())
        XCTAssertTrue(store.mergeRemoteHousehold(tasks: store.tasks, sessions: store.sessions, quick: store.quickCompletions, events: store.rewardEvents, awards: store.stickerAwards, showcases: store.showcaseUnlocks, timingExclusions: store.timingExclusions, guestResetRoutine: store.guestResetRoutine))
        var settings = store.settings; settings.remindersEnabled.toggle(); settings.audio = "Quiet"
        store.updateSettings(settings)
        XCTAssertEqual(store.widgetActionEpoch, original.epoch)
        XCTAssertFalse(try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date()))
        XCTAssertEqual(storage.read(), original)
        XCTAssertTrue(store.handleWidgetURL(url, storage: storage, defaults: defaults))
        XCTAssertNotEqual(store.widgetActionEpoch, original.epoch) // Successful Start consumes its revision.
    }
    func testEquivalentHouseholdReplacementStillRevokesDisplayedAction() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults), epoch = store.widgetActionEpoch
        XCTAssertTrue(store.replaceHousehold(tasks: store.tasks, sessions: store.sessions, sharedSettings: nil))
        XCTAssertNotEqual(store.widgetActionEpoch, epoch)
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults)); XCTAssertNil(store.active)
    }
    func testOvernightActionSurvivesButHasHardSevenDayExpiry() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults), snapshot = try XCTUnwrap(storage.read())
        let nextMorning = snapshot.createdAt.addingTimeInterval(12 * 3600)
        XCTAssertTrue(snapshot.isFresh(at: nextMorning))
        XCTAssertEqual(snapshot.expiresAt.timeIntervalSince(snapshot.createdAt), PartyWidgetConstants.validity, accuracy: 0.001)
        XCTAssertFalse(try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: nextMorning))
        XCTAssertEqual(storage.read()?.expiresAt, snapshot.expiresAt) // Republishing does not renew tokens indefinitely.
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults, at: snapshot.expiresAt))
        XCTAssertTrue(store.handleWidgetURL(url, storage: storage, defaults: defaults, at: nextMorning))
    }
    func testExpiryAndChangedSelectionRejectStart() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try startURL(store, storage, defaults), snapshot = try XCTUnwrap(storage.read())
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults, at: snapshot.expiresAt))
        let selected = try XCTUnwrap(storage.selected(in: snapshot))
        XCTAssertTrue(try storage.cycle(epoch: snapshot.epoch, displayedToken: selected.id, at: Date()))
        XCTAssertFalse(store.handleWidgetURL(url, storage: storage, defaults: defaults)); XCTAssertNil(store.active)
    }
    func testSnapshotTracksHomePreferencesAndActiveEmptyStates() throws {
        let (root, store, storage, defaults) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        defaults.set("medium", forKey: "party.local.lastSize"); defaults.set(10, forKey: "party.local.lastMinutes")
        defaults.set(true, forKey: "party.local.effort")
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        let filtered = try XCTUnwrap(storage.read())
        XCTAssertEqual(filtered.preferences, WidgetPlanningPreferences(size: "medium", minutes: 10, lightEffort: true))
        XCTAssertEqual(filtered.suggestions.map(\.taskID), Array(store.candidates(size: .medium, minutes: 10, effort: .lightPhysical).prefix(40)).map(\.taskID))
        defaults.set(false, forKey: "party.local.effort")
        let url = try startURL(store, storage, defaults)
        XCTAssertTrue(store.handleWidgetURL(url, storage: storage, defaults: defaults))
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        XCTAssertEqual(storage.read()?.state, .active); XCTAssertTrue(storage.read()?.suggestions.isEmpty == true)
        store.togglePause()
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        XCTAssertTrue(storage.read()?.activePaused == true)
        store.finish()
        for task in store.tasks { store.delete(task) }
        try store.publishWidgetSnapshot(to: storage, defaults: defaults, at: Date())
        XCTAssertEqual(storage.read()?.state, .empty)
    }
}
