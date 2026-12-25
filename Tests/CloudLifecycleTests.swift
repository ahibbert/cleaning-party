#if canImport(CloudKit)
import XCTest
@testable import CleaningParty

@MainActor final class CloudLifecycleTests: XCTestCase {
    private func fixture() throws -> (URL, PartyStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: "CleaningPartyLifecycle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, PartyStore(fileURL: root.appending(path: "household.json"), installationID: "test-installation"))
    }
    func testPendingResetSurvivesRelaunchAndCannotUploadOldHousehold() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(store.markQuickCompletion(taskID: "floor-trash"))
        let journal = root.appending(path: "release-connection-v3.json")
        try Data("{\"operation\":\"resetLocal\",\"retiredZoneNames\":[]}".utf8).write(to: journal, options: .atomic)
        let cloud = CloudSync(storageRoot: root, testing: true)
        cloud.bind(store)
        XCTAssertTrue(store.lifecycleMutationBlocked)
        XCTAssertFalse(store.markQuickCompletion(taskID: "dining-table"))
        await cloud.resumeLifecycle()
        XCTAssertFalse(cloud.connected); XCTAssertNil(cloud.pendingLifecycleAction)
        XCTAssertEqual(store.points, 0); XCTAssertFalse(store.lifecycleMutationBlocked)
        let reopened = CloudSync(storageRoot: root, testing: true)
        XCTAssertFalse(reopened.connected); XCTAssertNil(reopened.savedHouseholdKey)
    }
    func testFailedJournalSaveLeavesCurrentHouseholdAndContextUnchanged() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(store.markQuickCompletion(taskID: "floor-trash"))
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)
        // An owned directory occupying the file path makes the atomic journal save fail.
        try FileManager.default.createDirectory(at: root.appending(path: "release-connection-v3.json"), withIntermediateDirectories: false)
        await cloud.beginLifecycle("resetLocal")
        XCTAssertEqual(store.points, 5); XCTAssertNil(cloud.pendingLifecycleAction)
        XCTAssertFalse(store.lifecycleMutationBlocked)
    }
    func testCorruptJournalIsPreservedUntilExplicitLocalRecovery() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appending(path: "release-connection-v3.json")
        let damaged = Data("broken journal bytes".utf8); try damaged.write(to: journal)
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)
        XCTAssertTrue(cloud.hasDamagedConnection); XCTAssertTrue(store.lifecycleMutationBlocked)
        XCTAssertEqual(try Data(contentsOf: journal), damaged)
        await cloud.prepareDamagedConnectionRecovery()
        XCTAssertTrue(cloud.recoveryIsPrepared)
        await cloud.recoverDamagedConnection()
        XCTAssertFalse(cloud.hasDamagedConnection); XCTAssertFalse(cloud.connected)
        XCTAssertFalse(store.lifecycleMutationBlocked)
        let copies = cloud.retainedBackups()
        XCTAssertTrue(copies.contains { (try? Data(contentsOf: $0)) == damaged })
        XCTAssertGreaterThanOrEqual(copies.count, 2)
    }
    func testInvitationJoinWaitsForPendingLifecycleOperationBeforeCloudKit() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appending(path: "release-connection-v3.json")
        try Data("{\"operation\":\"resetLocal\",\"retiredZoneNames\":[]}".utf8).write(to: journal)
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)

        XCTAssertEqual(cloud.invitationJoinBlockReason, "A household change is still pending. Retry or finish it before joining.")
        await cloud.acceptInvitation()
        XCTAssertEqual(cloud.status, cloud.invitationJoinBlockReason)
        XCTAssertTrue(store.lifecycleMutationBlocked)
    }
    func testInvitationJoinWaitsForUnreadableLifecycleAndUnblocksAfterRecovery() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appending(path: "release-connection-v3.json")
        let damaged = Data("broken journal bytes".utf8); try damaged.write(to: journal)
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)

        XCTAssertNotNil(cloud.invitationJoinBlockReason)
        await cloud.acceptInvitation()
        XCTAssertTrue(cloud.hasDamagedConnection)
        XCTAssertTrue(store.lifecycleMutationBlocked)

        await cloud.prepareDamagedConnectionRecovery()
        await cloud.recoverDamagedConnection()
        XCTAssertNil(cloud.invitationJoinBlockReason, "Joining becomes available after explicit local recovery clears the unreadable journal.")
        await cloud.acceptInvitation()
        XCTAssertFalse(cloud.hasDamagedConnection)
    }
    func testDamagedRecoveryBacksUpPausedPartyBeforeConfirmationAndCancelPreservesIt() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        store.start(store.guestResetPlan())
        store.togglePause()
        let active = try XCTUnwrap(store.active)
        XCTAssertTrue(active.paused)
        let journal = root.appending(path: "release-connection-v3.json")
        let damaged = Data("broken journal bytes".utf8); try damaged.write(to: journal)
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)

        await cloud.prepareDamagedConnectionRecovery()
        XCTAssertTrue(cloud.recoveryIsPrepared)
        let snapshotBackups = try cloud.retainedBackups().filter { url in
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return object["active"] is [String: Any]
        }
        XCTAssertFalse(snapshotBackups.isEmpty, "The full snapshot must include the active party before confirmation.")

        cloud.cancelDamagedConnectionRecovery()
        XCTAssertFalse(cloud.recoveryIsPrepared)
        XCTAssertEqual(store.active, active)
        XCTAssertTrue(store.active?.paused == true)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.points, 0)
        XCTAssertTrue(cloud.hasDamagedConnection)
        XCTAssertTrue(store.lifecycleMutationBlocked)
        XCTAssertEqual(try Data(contentsOf: journal), damaged)

        await cloud.prepareDamagedConnectionRecovery()
        XCTAssertTrue(cloud.recoveryIsPrepared)
        await cloud.recoverDamagedConnection()
        XCTAssertNil(store.active)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.points, 0)
        XCTAssertFalse(cloud.hasDamagedConnection)
        XCTAssertFalse(store.lifecycleMutationBlocked)
        XCTAssertTrue(cloud.retainedBackups().contains { url in
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return object["active"] is [String: Any]
        }, "The reset must retain the active party in its pre-reset backup.")
    }
    func testDamagedRecoveryBackupFailureLeavesActivePartyAndOriginalJournal() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        store.start(store.guestResetPlan())
        let active = try XCTUnwrap(store.active)
        let journal = root.appending(path: "release-connection-v3.json")
        let damaged = Data("broken journal bytes".utf8); try damaged.write(to: journal)
        // Prevent creation of the backup folder so recovery cannot proceed.
        try Data("occupied".utf8).write(to: root.appending(path: "BeforeJoining"))
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)

        await cloud.prepareDamagedConnectionRecovery()
        XCTAssertFalse(cloud.recoveryIsPrepared)
        XCTAssertTrue(cloud.hasDamagedConnection)
        XCTAssertTrue(store.lifecycleMutationBlocked)
        XCTAssertEqual(store.active, active)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(try Data(contentsOf: journal), damaged)
    }
    func testBackupDeletionRejectsFilesOutsideItsScope() async throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = CloudSync(storageRoot: root, testing: true); cloud.bind(store)
        let unrelated = root.appending(path: "keep.json"); try Data("keep".utf8).write(to: unrelated)
        XCTAssertThrowsError(try cloud.deleteRetainedBackup(unrelated))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        await cloud.beginLifecycle("resetLocal")
        let backup = try XCTUnwrap(cloud.retainedBackups().first)
        try cloud.deleteRetainedBackup(backup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }
    func testReminderUsesActivityAndNextPermittedFutureTime() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let activity = calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 9))!
        var settings = PartySettings(); settings.reminderDays = 2; settings.reminderHour = 19; settings.reminderMinute = 15
        let before = calendar.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 8))!
        let expected = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 19, minute: 15))!
        XCTAssertEqual(ReminderService.nextDate(settings: settings, lastActivity: activity, now: before, calendar: calendar), expected)
        let past = calendar.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 20))!
        let future = try XCTUnwrap(ReminderService.nextDate(settings: settings, lastActivity: activity, now: past, calendar: calendar))
        XCTAssertGreaterThan(future, past)
        XCTAssertEqual(calendar.component(.hour, from: future), 19)
        XCTAssertEqual(calendar.component(.minute, from: future), 15)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let local = try XCTUnwrap(ReminderService.nextDate(settings: settings, lastActivity: activity, now: past, calendar: calendar))
        XCTAssertGreaterThan(local, past); XCTAssertEqual(calendar.component(.hour, from: local), 19)
    }
}
#endif
