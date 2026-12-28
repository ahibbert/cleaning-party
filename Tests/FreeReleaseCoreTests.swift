import XCTest
@testable import CleaningParty

final class FreeReleaseLogicTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 10000)
    func testExclusionUndoIsOrderIndependentAndSeparateFromCompletionUndo() {
        let task = HouseholdTask(id: "table", name: "Table", frequencyDays: 7)
        let timing = TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: 60, finishedAt: date)
        let session = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 60, work: [timing], endedAt: date)
        let exclude = TimingEstimateExclusion(timingID: timing.id, createdAt: date)
        let concurrent = TimingEstimateExclusion(timingID: timing.id, createdAt: date)
        let undo = TimingEstimateExclusion(timingID: timing.id, createdAt: date, undoneExclusionID: exclude.id)
        XCTAssertEqual(PartyLogic.statistics(taskID: task.id, scope: .full, sessions: [session], exclusions: [exclude]).count, 0)
        XCTAssertEqual(PartyLogic.statistics(taskID: task.id, scope: .full, sessions: [session], exclusions: [undo, exclude]).averageSeconds, 60)
        XCTAssertTrue(TimingEstimateExclusion.excludedTimingIDs([undo, exclude, concurrent]).contains(timing.id))
        XCTAssertEqual(PartyLogic.schedule(task, sessions: [session], now: date).lastCompletedAt, date)
        XCTAssertEqual(session.pointsEarned, 7); XCTAssertTrue(session.work[0].completed)
        let completionUndo = PartySession(id: UUID(), size: .small, targetSeconds: 0, elapsedSeconds: 0, work: [], endedAt: date, correctedTimingID: timing.id)
        XCTAssertEqual(PartyLogic.statistics(taskID: task.id, scope: .full, sessions: [session, completionUndo], exclusions: [undo, exclude]).count, 0)
        XCTAssertNil(PartyLogic.schedule(task, sessions: [session, completionUndo], now: date).lastCompletedAt)
    }
    func testExclusionDropsAutomaticLearningBelowThreeAndLocalOverrideWins() {
        let task = HouseholdTask(id: "table", name: "Table", estimateMinutes: 10)
        let work = (0..<3).map { _ in TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: 120, finishedAt: date) }
        let session = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 360, work: work, endedAt: date)
        XCTAssertEqual(PartyLogic.estimate(task, sessions: [session]), 2)
        XCTAssertEqual(PartyLogic.estimate(task, sessions: [session], exclusions: [TimingEstimateExclusion(timingID: work[0].id, createdAt: date)]), 10)
        XCTAssertEqual(PartyLogic.estimate(task, sessions: [session], overrides: [PartyLogic.planningKey(task.id, .full): 4]), 4)
    }
    func testRoutinePreservesOrderUsesBiteAndOmitsDeletedAndCompletedTasks() {
        let a = HouseholdTask(id: "a", name: "A", estimateMinutes: 20, biteEstimateMinutes: 2)
        var b = a; b.id = "b"; b.isDeleted = true
        var c = a; c.id = "c"
        let routine = GuestResetRoutine(items: [GuestResetItem(taskID: "missing"), GuestResetItem(taskID: "b"), GuestResetItem(taskID: "c", scope: .full), GuestResetItem(taskID: "a")])
        let plan = PartyLogic.guestResetPlan(routine, tasks: [a, b, c], sessions: [], now: date)
        XCTAssertEqual(plan.items.map(\.taskID), ["c", "a"]); XCTAssertEqual(plan.items.first?.scope, .bite)
        let tiny = PartyLogic.guestResetPlan(routine, tasks: [a,b,c], sessions: [], now: date, tiny: true)
        XCTAssertEqual(tiny.minutes, 2); XCTAssertEqual(tiny.items.count, 1)
        let quick = QuickCompletion(id: UUID(), taskID: "c", title: "C", completedAt: date, undoneCompletionID: nil)
        XCTAssertEqual(PartyLogic.guestResetPlan(routine, tasks: [a,b,c], sessions: [], quickCompletions: [quick], now: date).items.map(\.taskID), ["a"])
    }
    func testMeaningfulActivityIgnoresUndoneQuickAndEmptyParty() {
        let quick = QuickCompletion(id: UUID(), taskID: "a", title: "A", completedAt: date, undoneCompletionID: nil)
        let undo = QuickCompletion(id: UUID(), taskID: "a", title: "A", completedAt: date.addingTimeInterval(10), undoneCompletionID: quick.id)
        let empty = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 0, work: [], endedAt: date)
        XCTAssertNil(PartyLogic.meaningfulActivity(sessions: [empty], quickCompletions: [quick, undo]))
        XCTAssertEqual(PartyLogic.meaningfulActivity(sessions: [], quickCompletions: [quick]), date)
    }
}

@MainActor final class FreeReleaseStoreTests: XCTestCase {
    func testWelcomeSavesSelectedStarterIntervalsAndKeepsEstablishedTasks() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "test")
        XCTAssertTrue(store.canCustomizeStarterTasks)
        var preferences = store.settings
        preferences.audio = "Quiet"
        XCTAssertTrue(store.applyWelcomeSetup(starterIntervals: ["dining-table": 0, "floor-trash": 3], preferences: preferences))

        let restored = PartyStore(fileURL: file, installationID: "test")
        XCTAssertEqual(Set(restored.visibleTasks.map(\.id)), ["dining-table", "floor-trash"])
        XCTAssertNil(try XCTUnwrap(restored.visibleTasks.first { $0.id == "dining-table" }).frequencyDays)
        XCTAssertEqual(restored.visibleTasks.first { $0.id == "floor-trash" }?.frequencyDays, 3)
        XCTAssertEqual(restored.settings.audio, "Quiet")
        XCTAssertFalse(restored.canCustomizeStarterTasks)
        XCTAssertTrue(restored.applyWelcomeSetup(starterIntervals: ["dining-table": 1], preferences: restored.settings))
        XCTAssertEqual(restored.tasks, store.tasks)
    }

    func testFailedWelcomeSaveRollsBackTasksAndPreferencesTogether() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = parent.appending(path: "household.json")
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = PartyStore(fileURL: file, installationID: "test")
        let originalTasks = store.tasks
        let originalSettings = store.settings
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        var preferences = originalSettings
        preferences.audio = "Quiet"
        XCTAssertFalse(store.applyWelcomeSetup(starterIntervals: ["dining-table": 0], preferences: preferences))
        XCTAssertEqual(store.tasks, originalTasks)
        XCTAssertEqual(store.settings, originalSettings)
        XCTAssertTrue(store.canCustomizeStarterTasks)
        XCTAssertNotNil(store.notice)
    }

    func testTinyRoutineSkipAndBudgetAcknowledgementSurviveRelaunch() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var now = Date(timeIntervalSince1970: 10000)
        let store = PartyStore(fileURL: file, now: { now }, installationID: "test")
        let plan = store.guestResetPlan(tiny: true)
        XCTAssertEqual(plan.minutes, 2); XCTAssertFalse(plan.items.isEmpty)
        store.start(plan); now = now.addingTimeInterval(130)
        store.acknowledgeBudgetPrompt()
        let restored = PartyStore(fileURL: file, now: { now }, installationID: "test")
        XCTAssertTrue(try XCTUnwrap(restored.active).budgetPromptAcknowledged)
        restored.skipCurrent()
        XCTAssertFalse(restored.sessions.flatMap(\.work).contains(where: \.completed))
        XCTAssertEqual(restored.sessions.count, 1); XCTAssertNotNil(restored.meaningfulActivityAt)
    }
    func testFailedSaveRollsBackNewStateAndActiveAcknowledgement() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = parent.appending(path: "household.json")
        defer { try? FileManager.default.removeItem(at: parent) }
        var now = Date(timeIntervalSince1970: 10000)
        let store = PartyStore(fileURL: file, now: { now }, installationID: "test")
        store.start(store.guestResetPlan(tiny: true)); now = now.addingTimeInterval(130)
        let oldRoutine = store.guestResetRoutine
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.acknowledgeBudgetPrompt(); XCTAssertFalse(try XCTUnwrap(store.active).budgetPromptAcknowledged)
        var routine = oldRoutine; routine.title = "Changed"
        store.updateGuestResetRoutine(routine); XCTAssertEqual(store.guestResetRoutine, oldRoutine)
        store.setPlanningOverride(taskID: "dining-table", scope: .full, minutes: 2)
        XCTAssertTrue(store.localPlanningOverrides.isEmpty); XCTAssertNotNil(store.notice)
    }
    func testRemoteMergeFailureRollsBackEveryFamilyAndOutOfOrderExclusionPersists() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = parent.appending(path: "household.json")
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = PartyStore(fileURL: file, installationID: "test")
        let task = HouseholdTask(id: "remote", name: "Remote")
        let date = Date(timeIntervalSince1970: 10000)
        let timing = TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: 60, finishedAt: date)
        let event = TimingEstimateExclusion(timingID: timing.id, createdAt: date)
        XCTAssertTrue(store.mergeRemoteHousehold(tasks: [], sessions: [], quick: [], events: [], awards: [], showcases: [], timingExclusions: [event], guestResetRoutine: nil))
        let session = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 60, work: [timing], endedAt: date)
        store.merge(tasks: [task], sessions: [session], sharedSettings: nil)
        XCTAssertEqual(store.statistics(task, scope: .full).count, 0)
        let oldTasks = store.tasks, oldSessions = store.sessions, oldEvents = store.timingExclusions
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let another = HouseholdTask(id: "new", name: "New")
        let newEvent = TimingEstimateExclusion(timingID: UUID(), createdAt: date)
        var routine = GuestResetRoutine(); routine.title = "Remote changed"; routine.updatedAt = date
        XCTAssertFalse(store.mergeRemoteHousehold(tasks: [another], sessions: [], quick: [], events: [], awards: [], showcases: [], timingExclusions: [newEvent], guestResetRoutine: routine))
        XCTAssertEqual(store.tasks, oldTasks); XCTAssertEqual(store.sessions, oldSessions); XCTAssertEqual(store.timingExclusions, oldEvents)
        XCTAssertEqual(store.guestResetRoutine.title, GuestResetRoutine().title)
    }
    func testLifecycleFenceBlocksUserMutationsButAllowsRemoteRecoveryAndReset() throws {
        let date = Date(timeIntervalSince1970: 2000)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, now: { date }, installationID: "test")
        let initialTasks = store.tasks
        store.lifecycleMutationBlocked = true
        let task = HouseholdTask(id: "blocked", name: "Blocked", smallTitle: "Do one small part of blocked", updatedAt: date)
        store.upsert(task); XCTAssertEqual(store.tasks, initialTasks)
        XCTAssertFalse(store.markQuickCompletion(taskID: try XCTUnwrap(store.tasks.first?.id)))
        store.start(store.guestResetPlan(tiny: true)); XCTAssertNil(store.active)
        store.setPlanningOverride(taskID: "dining-table", scope: .full, minutes: 2)
        XCTAssertTrue(store.localPlanningOverrides.isEmpty)
        var routine = store.guestResetRoutine; routine.title = "Blocked"
        store.updateGuestResetRoutine(routine); XCTAssertNotEqual(store.guestResetRoutine.title, "Blocked")
        XCTAssertTrue(store.mergeRemoteHousehold(tasks: [task], sessions: [], quick: [], events: [], awards: [], showcases: [], timingExclusions: [], guestResetRoutine: nil))
        XCTAssertTrue(store.tasks.contains(task))
        XCTAssertTrue(store.resetForNewLocalHousehold()); XCTAssertFalse(store.tasks.contains(task))
        store.lifecycleMutationBlocked = false; store.upsert(task); XCTAssertTrue(store.tasks.contains(task))
    }
    func testPortableExportExcludesSpendableIdentityAndNewStateRoundtrips() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: file, installationID: "PRIVATE-INSTALLATION")
        store.setPlanningOverride(taskID: "dining-table", scope: .full, minutes: 2)
        XCTAssertEqual(PartyStore(fileURL: file, installationID: "PRIVATE-INSTALLATION").localPlanningOverrides["dining-table|full"], 2)
        let text = String(decoding: try store.portableExportData(), as: UTF8.self)
        XCTAssertFalse(text.contains("PRIVATE-INSTALLATION")); XCTAssertFalse(text.contains("reservations")); XCTAssertFalse(text.contains("cloudHousehold"))
    }
}
