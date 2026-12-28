import XCTest
@testable import CleaningParty

final class PartyLogicTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_000_000)
    private var task: HouseholdTask { HouseholdTask(id: "test", name: "Kitchen", estimateMinutes: 20, biteEstimateMinutes: 3, smallTitle: "Bring in three dishes") }
    private func session(_ work: [TaskTiming]) -> PartySession { PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: work.reduce(0) { $0 + $1.durationSeconds }, work: work, endedAt: date) }
    private func timing(scope: TaskScope, completed: Bool, duration: TimeInterval) -> TaskTiming { TaskTiming(taskID: "test", scope: scope, title: "Kitchen", completed: completed, durationSeconds: duration, finishedAt: date) }
    func testTimestampPauseAndOvertime() {
        let plan = PartyPlan(size: .small, minutes: 5, items: [])
        var active = ActiveParty(plan: plan, startedAt: date, resumedAt: date)
        XCTAssertEqual(active.elapsed(at: date.addingTimeInterval(420)), 420)
        active.accumulatedSeconds = 420; active.paused = true
        XCTAssertEqual(active.elapsed(at: date.addingTimeInterval(900)), 420)
        active.paused = false; active.resumedAt = date.addingTimeInterval(900)
        XCTAssertEqual(active.elapsed(at: date.addingTimeInterval(930)), 450)
        let encoded = try! JSONEncoder().encode(active)
        let restored = try! JSONDecoder().decode(ActiveParty.self, from: encoded)
        XCTAssertEqual(restored.elapsed(at: date.addingTimeInterval(960)), 480)
    }
    func testMatchingScopesAndUnfinishedWorkStaySeparate() {
        let history = [session([timing(scope: .full, completed: true, duration: 600), timing(scope: .bite, completed: true, duration: 60), timing(scope: .full, completed: false, duration: 100)])]
        let full = PartyLogic.statistics(taskID: "test", scope: .full, sessions: history)
        XCTAssertEqual(full.count, 1); XCTAssertEqual(full.averageSeconds, 600); XCTAssertEqual(full.contributionSeconds, 100)
        XCTAssertEqual(PartyLogic.statistics(taskID: "test", scope: .bite, sessions: history).averageSeconds, 60)
    }
    func testThreeCompletionsInformEachScopeAndUserEstimateWins() {
        let history = (0..<3).map { _ in session([timing(scope: .full, completed: true, duration: 360), timing(scope: .bite, completed: true, duration: 120)]) }
        XCTAssertEqual(PartyLogic.estimate(task, sessions: history), 6)
        XCTAssertEqual(PartyLogic.estimate(task, scope: .bite, sessions: history), 2)
        var edited = task; edited.editedEstimate = true; edited.editedBiteEstimate = true
        XCTAssertEqual(PartyLogic.estimate(edited, sessions: history), 20)
        XCTAssertEqual(PartyLogic.estimate(edited, scope: .bite, sessions: history), 3)
    }
    func testSmallPartyUsesConcretePieceAndMixFitsBudget() {
        let small = PartyLogic.plan(tasks: [task], sessions: [], size: .small, minutes: 5, mix: false)
        XCTAssertEqual(small.items.first?.scope, .bite)
        XCTAssertEqual(small.items.first?.title, "Bring in three dishes")
        var other = task; other.id = "other"
        let mix = PartyLogic.plan(tasks: [task, other], sessions: [], size: .big, minutes: 20, mix: true)
        XCTAssertEqual(mix.items.count, 2)
        XCTAssertLessThanOrEqual(mix.items.reduce(0) { $0 + $1.estimateMinutes }, 20)
    }
    func testDeletedTaskDoesNotEnterPlan() {
        var deleted = task; deleted.isDeleted = true
        XCTAssertTrue(PartyLogic.plan(tasks: [deleted], sessions: [], size: .small, minutes: 5, mix: false).items.isEmpty)
    }
    func testRecurringStatesAndWholeJobBoundary() {
        var task = self.task; task.frequencyDays = 5
        let done = session([timing(scope: .full, completed: true, duration: 100)])
        XCTAssertEqual(PartyLogic.schedule(task, sessions: [], now: date).state, .ready)
        let fresh = PartyLogic.schedule(task, sessions: [done], now: date)
        XCTAssertEqual(fresh.state, .fresh); XCTAssertEqual(fresh.nextSuggestedAt, date.addingTimeInterval(5 * 86400))
        XCTAssertEqual(PartyLogic.schedule(task, sessions: [done], now: date.addingTimeInterval(4 * 86400)).state, .upcoming)
        XCTAssertEqual(PartyLogic.schedule(task, sessions: [done], now: date.addingTimeInterval(5 * 86400)).state, .ready)
        let piece = session([timing(scope: .bite, completed: true, duration: 60), timing(scope: .full, completed: false, duration: 60)])
        XCTAssertNil(PartyLogic.schedule(task, sessions: [piece], now: date).lastCompletedAt)
    }
    func testNoRepeatDoesNotInventDeadlineAndFreshHighDoesNotHideReadyLow() {
        let done = session([timing(scope: .full, completed: true, duration: 100)])
        XCTAssertEqual(PartyLogic.schedule(task, sessions: [], now: date).state, .whenever)
        XCTAssertNil(PartyLogic.schedule(task, sessions: [done], now: date.addingTimeInterval(100 * 86400)).nextSuggestedAt)
        var high = task; high.priority = .high; high.frequencyDays = 7
        var low = task; low.id = "low"; low.priority = .low; low.frequencyDays = 7
        XCTAssertEqual(PartyLogic.ranked([high, low], sessions: [done], now: date).first?.id, "low")
    }
    func testEveryCandidateFitsAndOversizedPreferredCannotHideAnotherTask() {
        var oversized = task; oversized.biteEstimateMinutes = 8
        var fitting = task; fitting.id = "fit"; fitting.estimateMinutes = 4
        let candidates = PartyLogic.candidates(tasks: [oversized, fitting], sessions: [], size: .small, minutes: 5, now: date)
        XCTAssertEqual(candidates.map(\.taskID), ["fit"])
        XCTAssertEqual(PartyLogic.plan(tasks: [oversized, fitting], sessions: [], size: .small, minutes: 5, mix: false, preferredID: "test", now: date).items.first?.taskID, "fit")
    }
    func testContinueUnfinishedStopsAfterLaterCompletionAndRetirement() {
        let unfinished = session([timing(scope: .full, completed: false, duration: 120)])
        let continuation = PartyLogic.continuation(tasks: [task], sessions: [unfinished], size: .small, minutes: 5)
        XCTAssertEqual(continuation?.scope, .bite); XCTAssertEqual(continuation?.estimateMinutes, 3)
        let done = session([timing(scope: .full, completed: true, duration: 180)])
        XCTAssertNil(PartyLogic.continuation(tasks: [task], sessions: [unfinished, done], size: .small, minutes: 5))
        var deleted = task; deleted.isDeleted = true
        XCTAssertNil(PartyLogic.continuation(tasks: [deleted], sessions: [unfinished], size: .small, minutes: 5))
    }
    func testEarlyCompletionStartsNewIntervalAndDuplicateDoesNotExtendIt() {
        var task = self.task; task.frequencyDays = 7
        let first = session([timing(scope: .full, completed: true, duration: 60)])
        var secondWork = timing(scope: .full, completed: true, duration: 80); secondWork.finishedAt = date.addingTimeInterval(86400)
        let second = session([secondWork])
        let next = PartyLogic.schedule(task, sessions: [first, second, second], now: date.addingTimeInterval(86400)).nextSuggestedAt
        XCTAssertEqual(next, date.addingTimeInterval(8 * 86400))
    }
    func testNewPointsRuleRewardsWorkNotDuration() {
        let work = [timing(scope: .full, completed: true, duration: 60), timing(scope: .bite, completed: false, duration: 120)]
        XCTAssertEqual(PartyLogic.sessionPoints(work: work), 3 + 5 + 2)
        // Identical work at wildly different durations earns identically.
        let slow = [timing(scope: .full, completed: true, duration: 3600), timing(scope: .bite, completed: false, duration: 2400)]
        XCTAssertEqual(PartyLogic.sessionPoints(work: slow), PartyLogic.sessionPoints(work: work))
        XCTAssertEqual(PartyLogic.sessionPoints(work: []), 0)
        XCTAssertEqual(PartyLogic.sessionPoints(work: [timing(scope: .bite, completed: false, duration: 30)]), 3 + 2)
        XCTAssertEqual(PartyLogic.sessionPoints(work: [timing(scope: .full, completed: true, duration: 0)]), 3 + 5)
    }
    func testLegacySessionsKeepLegacyPointsAndFrozenSessionsKeepTheirs() {
        let legacy = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 600,
            work: [timing(scope: .full, completed: true, duration: 300), timing(scope: .full, completed: true, duration: 240), timing(scope: .bite, completed: false, duration: 60)], endedAt: date)
        XCTAssertNil(legacy.pointsAwarded)
        XCTAssertEqual(legacy.pointsEarned, 10 * 2 + 2 * 5)
        var frozen = legacy; frozen.pointsAwarded = 15
        XCTAssertEqual(frozen.pointsEarned, 15)
        var correction = legacy; correction.correctedTimingID = legacy.work[0].id; correction.pointsAwarded = 15
        XCTAssertEqual(correction.pointsEarned, 0)
        // A 1.1.0 payload (no pointsAwarded key) decodes with the legacy total.
        let encoded = try! JSONEncoder().encode(legacy)
        var json = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "pointsAwarded")
        let decoded = try! JSONDecoder().decode(PartySession.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.pointsAwarded); XCTAssertEqual(decoded.pointsEarned, legacy.pointsEarned)
    }
    func testUnknownEffortStaysEligibleUnderEffortFilters() {
        func effortTask(_ id: String, _ effort: TaskEffort) -> HouseholdTask {
            var task = HouseholdTask(id: id, name: id, estimateMinutes: 5, biteEstimateMinutes: 2)
            task.effort = effort
            return task
        }
        let tasks = [effortTask("unknown", .unknown), effortTask("light", .lightPhysical), effortTask("decisions", .decisionMaking), effortTask("seated", .worksSeated)]
        let light = PartyLogic.candidates(tasks: tasks, sessions: [], size: .small, minutes: 5, now: date, effort: .lightPhysical)
        XCTAssertEqual(Set(light.map(\.taskID)), ["unknown", "light"])
        let seated = PartyLogic.candidates(tasks: tasks, sessions: [], size: .small, minutes: 5, now: date, effort: .worksSeated)
        XCTAssertEqual(Set(seated.map(\.taskID)), ["unknown", "seated"])
        let all = PartyLogic.candidates(tasks: tasks, sessions: [], size: .small, minutes: 5, now: date)
        XCTAssertEqual(Set(all.map(\.taskID)), ["unknown", "light", "decisions", "seated"])
    }
    func testCapacityModesFilterByDemandNotByTagCompleteness() {
        func effortTask(_ id: String, _ effort: TaskEffort) -> HouseholdTask {
            var task = HouseholdTask(id: id, name: id); task.effort = effort; return task
        }
        let unknown = effortTask("u", .unknown), light = effortTask("l", .lightPhysical),
            seated = effortTask("s", .worksSeated), decisions = effortTask("d", .decisionMaking)
        for task in [unknown, light, seated, decisions] { XCTAssertTrue(PartyLogic.capacityAllows(task, mode: .any)) }
        XCTAssertTrue(PartyLogic.capacityAllows(unknown, mode: .light)); XCTAssertTrue(PartyLogic.capacityAllows(light, mode: .light))
        XCTAssertFalse(PartyLogic.capacityAllows(seated, mode: .light)); XCTAssertFalse(PartyLogic.capacityAllows(decisions, mode: .light))
        XCTAssertTrue(PartyLogic.capacityAllows(unknown, mode: .seated)); XCTAssertTrue(PartyLogic.capacityAllows(seated, mode: .seated))
        XCTAssertFalse(PartyLogic.capacityAllows(light, mode: .seated)); XCTAssertFalse(PartyLogic.capacityAllows(decisions, mode: .seated))
        XCTAssertTrue(PartyLogic.capacityAllows(unknown, mode: .lowDecisions)); XCTAssertTrue(PartyLogic.capacityAllows(light, mode: .lowDecisions))
        XCTAssertTrue(PartyLogic.capacityAllows(seated, mode: .lowDecisions)); XCTAssertFalse(PartyLogic.capacityAllows(decisions, mode: .lowDecisions))
    }
    func testReturnStateNeedsASevenDayLapseAfterRealActivity() {
        let past = session([timing(scope: .full, completed: true, duration: 60)])
        XCTAssertEqual(PartyLogic.returnState(sessions: [], now: date), .normal)
        XCTAssertEqual(PartyLogic.returnState(sessions: [past], now: date.addingTimeInterval(6 * 86400)), .normal)
        XCTAssertEqual(PartyLogic.returnState(sessions: [past], now: date.addingTimeInterval(7 * 86400)), .welcomeBack)
        XCTAssertEqual(PartyLogic.returnState(sessions: [past], now: date.addingTimeInterval(30 * 86400)), .welcomeBack)
        // Fresh activity after the lapse resets the clock.
        let recent = QuickCompletion(id: UUID(), taskID: "a", title: "A", completedAt: date.addingTimeInterval(6.5 * 86400), undoneCompletionID: nil)
        XCTAssertEqual(PartyLogic.returnState(sessions: [past], quickCompletions: [recent], now: date.addingTimeInterval(7 * 86400)), .normal)
    }
    func testDefaultBiteItemUsesOwnFieldsOrTheGentleDefaults() {
        var bare = HouseholdTask(id: "bare", name: "Bare")
        let fallback = PartyLogic.defaultBiteItem(for: bare, sessions: [])
        XCTAssertEqual(fallback.title, "Put one reachable item away")
        XCTAssertEqual(fallback.scope, .bite)
        XCTAssertEqual(fallback.estimateMinutes, 2)
        XCTAssertEqual(fallback.steps, ["Choose one reachable item with a home.", "Put it in that home."])
        XCTAssertEqual(fallback.firstAction, "Choose one reachable item with a home.")
        XCTAssertEqual(fallback.stoppingPoint, "That one item is put away.")
        bare.smallTitle = "One small piece"; bare.smallSteps = ["Do the piece."]; bare.biteEstimateMinutes = 4
        let own = PartyLogic.defaultBiteItem(for: bare, sessions: [])
        XCTAssertEqual(own.title, "One small piece")
        XCTAssertEqual(own.estimateMinutes, 4)
        XCTAssertEqual(own.steps, ["Do the piece."])
    }
    func testPlanningStateWithoutCapacityDecodesFromTheLegacyFlag() throws {
        let legacy = PartyPlanningState(size: .small, minutes: 5, lightEffortOnly: true)
        let encoded = try JSONEncoder().encode(legacy)
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "capacityRaw")
        let decoded = try JSONDecoder().decode(PartyPlanningState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.capacityMode, .light)
        var seated = decoded; seated.capacityMode = .seated
        XCTAssertEqual(seated.capacityRaw, "seated"); XCTAssertFalse(seated.lightEffortOnly)
        seated.capacityMode = .light
        XCTAssertTrue(seated.lightEffortOnly)
    }
    func testRhythmTitlesUseHouseholdWords() {
        XCTAssertEqual(PartyLogic.rhythmTitle(0), "Whenever useful")
        XCTAssertEqual(PartyLogic.rhythmTitle(1), "Every day")
        XCTAssertEqual(PartyLogic.rhythmTitle(2), "Every couple of days")
        XCTAssertEqual(PartyLogic.rhythmTitle(3), "Every few days")
        XCTAssertEqual(PartyLogic.rhythmTitle(7), "About weekly")
        XCTAssertEqual(PartyLogic.rhythmTitle(14), "About fortnightly")
        XCTAssertEqual(PartyLogic.rhythmTitle(30), "About monthly")
        XCTAssertEqual(PartyLogic.rhythmTitle(90), "Every few months")
        XCTAssertEqual(PartyLogic.rhythmTitle(5), "Every 5 days")
    }
    func testScheduleHonoursAnActiveSkipAndItsUndo() {
        var recurring = task; recurring.frequencyDays = 7
        let done = session([timing(scope: .full, completed: true, duration: 60)])
        let now = date.addingTimeInterval(8 * 86400) // rhythm says ready
        XCTAssertEqual(PartyLogic.schedule(recurring, sessions: [done], now: now).state, .ready)
        let skip = CycleSkip(taskID: recurring.id, skippedAt: now, resumeAfter: date.addingTimeInterval(14 * 86400))
        let paused = PartyLogic.schedule(recurring, sessions: [done], now: now, skips: [skip])
        XCTAssertEqual(paused.state, .fresh)
        XCTAssertEqual(paused.nextSuggestedAt, skip.resumeAfter)
        XCTAssertTrue(PartyLogic.suggestionReason(recurring, sessions: [done], now: now, skips: [skip]).hasPrefix("Paused by you · back "))
        let undo = CycleSkip(taskID: recurring.id, skippedAt: now, resumeAfter: skip.resumeAfter, undoneSkipID: skip.id)
        XCTAssertEqual(PartyLogic.schedule(recurring, sessions: [done], now: now, skips: [skip, undo]).state, .ready)
        // A lapsed skip changes nothing.
        let lapsed = CycleSkip(taskID: recurring.id, skippedAt: date, resumeAfter: date.addingTimeInterval(86400))
        XCTAssertEqual(PartyLogic.schedule(recurring, sessions: [done], now: now, skips: [lapsed]).state, .ready)
    }
    func testCycleSkipAndCapturedIdeaPayloadsRoundTrip() throws {
        let skip = CycleSkip(taskID: "kitchen", skippedAt: date, resumeAfter: date.addingTimeInterval(7 * 86400))
        XCTAssertEqual(try JSONDecoder().decode(CycleSkip.self, from: JSONEncoder().encode(skip)), skip)
        var idea = CapturedIdea(title: "Wipe the skirting boards", createdAt: date)
        XCTAssertEqual(try JSONDecoder().decode(CapturedIdea.self, from: JSONEncoder().encode(idea)), idea)
        idea.convertedTaskID = "task-1"
        XCTAssertTrue(idea.progressed(over: CapturedIdea(id: idea.id, title: idea.title, createdAt: date)))
        XCTAssertFalse(CapturedIdea(id: idea.id, title: idea.title, createdAt: date).progressed(over: idea))
    }
    func testReminderPausePushesTheNextNudgePastThePause() {
        var settings = PartySettings(); settings.reminderDays = 3; settings.reminderHour = 19; settings.reminderMinute = 0
        let calendar = Calendar(identifier: .gregorian)
        let unpaused = ReminderService.nextDate(settings: settings, lastActivity: date, now: date, calendar: calendar)
        XCTAssertNotNil(unpaused)
        let pause = date.addingTimeInterval(10 * 86400)
        let paused = ReminderService.nextDate(settings: settings, lastActivity: date, now: date, calendar: calendar, pausedUntil: pause)
        XCTAssertNotNil(paused)
        XCTAssertGreaterThan(paused!, pause)
        // A pause that has already lapsed changes nothing.
        let lapsed = ReminderService.nextDate(settings: settings, lastActivity: date, now: date, calendar: calendar, pausedUntil: date.addingTimeInterval(-86400))
        XCTAssertEqual(lapsed, unpaused)
    }
}

@MainActor
final class PartyStoreTests: XCTestCase {
    private func temporaryURL() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/household.json") }
    func testUndoIsDurableSharedAndDoesNotLoseRewardsOrRestoreFromStaleMerge() throws {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 1000)
        let task = HouseholdTask(id: "undo", name: "Table", frequencyDays: 7)
        let timing = TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: 180, finishedAt: date)
        let original = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 180, work: [timing], endedAt: date)
        let store = PartyStore(fileURL: url, now: { date })
        store.merge(tasks: [task], sessions: [original], sharedSettings: nil)
        let points = store.points
        store.undoCompletion(timingID: timing.id); store.undoCompletion(timingID: timing.id)
        XCTAssertEqual(store.sessions.count, 2); XCTAssertEqual(store.points, points)
        XCTAssertEqual(store.statistics(task, scope: .full).count, 0)
        XCTAssertEqual(store.statistics(task, scope: .full).contributionSeconds, 180)
        XCTAssertNil(store.schedule(task).lastCompletedAt)
        XCTAssertEqual(store.historySessions.count, 1); XCTAssertFalse(store.historySessions[0].work[0].completed)
        let restored = PartyStore(fileURL: url, now: { date })
        restored.merge(tasks: [task], sessions: [original], sharedSettings: nil)
        XCTAssertEqual(restored.statistics(task, scope: .full).count, 0)
        let otherURL = temporaryURL(); defer { try? FileManager.default.removeItem(at: otherURL.deletingLastPathComponent()) }
        let other = PartyStore(fileURL: otherURL, now: { date })
        other.merge(tasks: [task], sessions: Array(store.sessions.reversed()), sharedSettings: nil)
        XCTAssertEqual(other.statistics(task, scope: .full).count, 0); XCTAssertEqual(other.points, points)
        let encoded = try JSONEncoder().encode(original)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "correctedTimingID")
        XCTAssertNil(try JSONDecoder().decode(PartySession.self, from: JSONSerialization.data(withJSONObject: legacy)).correctedTimingID)
    }
    func testUndoWriteFailureKeepsOriginalCompletion() throws {
        let url = temporaryURL(), parent = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = PartyStore(fileURL: url)
        let task = HouseholdTask(id: "undo-failure", name: "Table")
        let timing = TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: 60, finishedAt: Date())
        let session = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 60, work: [timing], endedAt: Date())
        store.merge(tasks: [task], sessions: [session], sharedSettings: nil)
        try FileManager.default.removeItem(at: parent); try Data("blocked".utf8).write(to: parent)
        store.undoCompletion(timingID: timing.id)
        XCTAssertNotNil(store.notice); XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.statistics(task, scope: .full).count, 1)
    }
    func testSharedTaskAverageUsesBothUniqueSessionsImmediately() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: url)
        let task = HouseholdTask(id: "shared", name: "Dining table")
        func session(_ seconds: Double) -> PartySession {
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: seconds, work: [TaskTiming(taskID: task.id, scope: .full, title: task.name, completed: true, durationSeconds: seconds, finishedAt: Date())], endedAt: Date())
        }
        let firstDevice = session(60), secondDevice = session(180)
        store.merge(tasks: [task], sessions: [firstDevice], sharedSettings: nil)
        XCTAssertEqual(store.statistics(task, scope: .full).averageSeconds, 60)
        store.merge(tasks: [], sessions: [secondDevice], sharedSettings: nil)
        store.merge(tasks: [], sessions: [firstDevice, secondDevice], sharedSettings: nil)
        let restored = PartyStore(fileURL: url)
        XCTAssertEqual(restored.statistics(task, scope: .full).count, 2)
        XCTAssertEqual(restored.statistics(task, scope: .full).averageSeconds, 120)
    }
    func testMergeDeduplicatesRewardsAndKeepsNewerTombstone() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: url)
        let earlier = HouseholdTask(id: "test", name: "Old", updatedAt: Date(timeIntervalSince1970: 1))
        var tombstone = earlier; tombstone.updatedAt = Date(timeIntervalSince1970: 2); tombstone.isDeleted = true
        let session = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 60, work: [], endedAt: Date())
        var callbackCount = 0; store.onLocalChange = { callbackCount += 1 }
        store.merge(tasks: [tombstone, earlier], sessions: [session, session], sharedSettings: nil)
        store.merge(tasks: [earlier], sessions: [session], sharedSettings: nil)
        XCTAssertTrue(store.tasks.first { $0.id == "test" }!.isDeleted)
        XCTAssertEqual(store.sessions.count, 1); XCTAssertEqual(store.points, session.pointsEarned); XCTAssertEqual(callbackCount, 0)
    }
    func testPausedPartySurvivesRelaunchAndCompletionUsesActiveTime() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var date = Date(timeIntervalSince1970: 1000)
        let store = PartyStore(fileURL: url, now: { date })
        store.upsert(HouseholdTask(id: "test", name: "Task", estimateMinutes: 5))
        store.start(store.plan(size: .small, minutes: 5, mix: false, preferredID: "test"))
        date = date.addingTimeInterval(40); store.togglePause()
        date = date.addingTimeInterval(300)
        let restored = PartyStore(fileURL: url, now: { date })
        XCTAssertEqual(restored.active?.elapsed(at: date), 40)
        restored.togglePause(); date = date.addingTimeInterval(20); restored.completeCurrent()
        XCTAssertNil(restored.active); XCTAssertEqual(restored.sessions.first?.elapsedSeconds, 60)
        XCTAssertEqual(restored.sessions.first?.work.first?.durationSeconds, 60)
    }
    func testWriteFailureRollsBackCompletionAndReward() throws {
        let url = temporaryURL(); let parent = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        var date = Date(timeIntervalSince1970: 1000)
        let store = PartyStore(fileURL: url, now: { date })
        store.upsert(HouseholdTask(id: "test", name: "Task", estimateMinutes: 5))
        store.start(store.plan(size: .small, minutes: 5, mix: false, preferredID: "test"))
        // A file in place of the directory makes the write fail on simulator and device without permissions assumptions.
        try FileManager.default.removeItem(at: parent)
        try Data("blocked".utf8).write(to: parent)
        date = date.addingTimeInterval(60); store.completeCurrent()
        XCTAssertNotNil(store.notice); XCTAssertNotNil(store.active); XCTAssertTrue(store.sessions.isEmpty); XCTAssertEqual(store.points, 0); XCTAssertNil(store.lastSummary)
    }
    func testJoiningReplacesHistoryWithoutImportingLocalSessionsOrPreferences() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PartyStore(fileURL: url)
        var prefs = store.settings; prefs.audio = "Quiet"; store.updateSettings(prefs)
        store.upsert(HouseholdTask(id: "local", name: "Local"))
        store.start(store.plan(size: .small, minutes: 5, mix: false, preferredID: "local")); store.finish()
        XCTAssertFalse(store.sessions.isEmpty)
        store.replaceHousehold(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings())
        XCTAssertTrue(store.tasks.isEmpty); XCTAssertTrue(store.sessions.isEmpty); XCTAssertNil(store.active); XCTAssertEqual(store.settings.audio, "Quiet")
    }
    func testFinishedSessionFreezesDurationFreePoints() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        store.upsert(HouseholdTask(id: "test", name: "Task", estimateMinutes: 5))
        store.start(store.plan(size: .small, minutes: 5, mix: false, preferredID: "test"))
        date = date.addingTimeInterval(1500) // 25 minutes on a 5-minute party: duration must not pay.
        store.completeCurrent()
        XCTAssertEqual(store.sessions.first?.pointsAwarded, 3 + 5)
        XCTAssertEqual(store.sessions.first?.pointsEarned, 8)
        XCTAssertEqual(store.points, 8)
        let restored = PartyStore(fileURL: url, now: { date })
        XCTAssertEqual(restored.sessions.first?.pointsAwarded, 8)
        XCTAssertEqual(restored.points, 8)
    }
    func testLegacyHistoryTotalIsUnchangedByTheNewRule() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        func legacy(elapsed: TimeInterval, work: [TaskTiming]) -> PartySession {
            PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: elapsed, work: work, endedAt: date)
        }
        let timingA = TaskTiming(taskID: "a", scope: .full, title: "A", completed: true, durationSeconds: 300, finishedAt: date)
        let timingB = TaskTiming(taskID: "b", scope: .bite, title: "B", completed: false, durationSeconds: 61, finishedAt: date)
        // Legacy totals: ceil(600/60)*2 + 5 = 25 and ceil(61/60)*2 + 5 = 9.
        store.merge(tasks: [], sessions: [legacy(elapsed: 600, work: [timingA]), legacy(elapsed: 61, work: [timingA, timingB])], sharedSettings: nil)
        XCTAssertEqual(store.points, 25 + 9)
        XCTAssertEqual(PartyStore(fileURL: url, now: { date }).points, 34)
    }
    func testQuickStartFirstPartyStartsTheTopSuggestion() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        XCTAssertTrue(store.quickStartFirstParty())
        XCTAssertNotNil(store.active)
        XCTAssertEqual(store.active?.plan.items.count, 1)
        XCTAssertEqual(store.active?.plan.minutes, 5)
        XCTAssertEqual(store.active?.plan.items.first?.taskID, store.candidates(size: .small, minutes: 5).first?.taskID)
    }
    func testQuickStartWithNoTasksFallsBackWithoutStarting() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        store.replaceHousehold(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings())
        XCTAssertFalse(store.quickStartFirstParty())
        XCTAssertNil(store.active)
    }
    func testStartSmallestThingStartsATwoMinuteBiteAndNeverTwice() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        XCTAssertTrue(store.startSmallestThing())
        XCTAssertEqual(store.active?.plan.minutes, 2)
        XCTAssertEqual(store.active?.plan.items.count, 1)
        XCTAssertEqual(store.active?.plan.items.first?.scope, .bite)
        XCTAssertLessThanOrEqual(store.active?.plan.items.first?.estimateMinutes ?? 99, 2)
        XCTAssertFalse(store.startSmallestThing())
    }
    func testCapacityModeFiltersPlanningCandidatesAndSyncsTheLegacyFlag() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        let decisionIDs = Set(store.tasks.filter { $0.effort == .decisionMaking }.map(\.id))
        XCTAssertFalse(decisionIDs.isEmpty)
        store.setCapacityMode(.lowDecisions)
        XCTAssertFalse(store.planningCandidates.isEmpty)
        XCTAssertTrue(store.planningCandidates.allSatisfy { !decisionIDs.contains($0.taskID) })
        store.setCapacityMode(.light)
        XCTAssertTrue(store.planning.lightEffortOnly)
        XCTAssertTrue(store.planningCandidates.allSatisfy { item in
            store.tasks.first { $0.id == item.taskID }.map { $0.effort == .lightPhysical || $0.effort == .unknown } ?? false
        })
        store.setCapacityMode(.any)
        XCTAssertFalse(store.planning.lightEffortOnly)
        let restored = PartyStore(fileURL: url, now: { date })
        XCTAssertEqual(restored.planning.capacityMode, .any)
    }
    func testSkipCycleRestsTheTaskForOneIntervalAndUndoRestoresIt() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        var recurring = HouseholdTask(id: "weekly", name: "Weekly thing", estimateMinutes: 5)
        recurring.frequencyDays = 7
        store.upsert(recurring)
        let done = PartySession(id: UUID(), size: .small, targetSeconds: 300, elapsedSeconds: 60,
            work: [TaskTiming(taskID: "weekly", scope: .full, title: "Weekly thing", completed: true, durationSeconds: 60, finishedAt: date)], endedAt: date)
        store.merge(tasks: [], sessions: [done], sharedSettings: nil)
        let stored = store.tasks.first { $0.id == "weekly" }!
        XCTAssertEqual(store.schedule(stored).nextSuggestedAt, date.addingTimeInterval(7 * 86400))
        store.skipCycle(taskID: "weekly")
        XCTAssertEqual(store.schedule(stored).nextSuggestedAt, date.addingTimeInterval(14 * 86400))
        XCTAssertEqual(store.schedule(stored).state, .fresh)
        XCTAssertTrue(store.suggestionReason(stored).hasPrefix("Paused by you · back "))
        let skip = store.activeCycleSkip(for: "weekly")
        XCTAssertNotNil(skip)
        store.undoCycleSkip(id: skip!.id)
        XCTAssertNil(store.activeCycleSkip(for: "weekly"))
        XCTAssertEqual(store.schedule(stored).nextSuggestedAt, date.addingTimeInterval(7 * 86400))
        // Skips survive a relaunch and a household merge keeps both devices' records.
        store.skipCycle(taskID: "weekly")
        XCTAssertEqual(PartyStore(fileURL: url, now: { date }).cycleSkips.count, store.cycleSkips.count)
        let other = CycleSkip(taskID: "weekly", skippedAt: date, resumeAfter: date.addingTimeInterval(30 * 86400))
        store.merge(tasks: [], sessions: [], sharedSettings: nil, cycleSkips: [other])
        XCTAssertTrue(store.cycleSkips.contains(other))
    }
    func testCaptureConvertAndDismissIdeas() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 5000)
        let store = PartyStore(fileURL: url, now: { date })
        store.captureIdea(title: "   ")
        XCTAssertTrue(store.openIdeas.isEmpty)
        store.captureIdea(title: "  Wipe the skirting boards  ")
        XCTAssertEqual(store.openIdeas.map(\.title), ["Wipe the skirting boards"])
        let idea = store.openIdeas[0]
        let taskID = store.convertIdea(id: idea.id)
        XCTAssertNotNil(taskID)
        XCTAssertTrue(store.openIdeas.isEmpty)
        let converted = store.tasks.first { $0.id == taskID }
        XCTAssertEqual(converted?.name, "Wipe the skirting boards")
        XCTAssertEqual(converted?.smallTitle, "Wipe the skirting boards")
        XCTAssertEqual(converted?.effort, .unknown)
        XCTAssertTrue(store.candidates(size: .small, minutes: 5).contains { $0.taskID == taskID })
        XCTAssertNil(store.convertIdea(id: idea.id)) // double-convert is a no-op
        store.captureIdea(title: "Second note")
        let second = store.openIdeas[0]
        store.dismissIdea(id: second.id)
        XCTAssertTrue(store.openIdeas.isEmpty)
        XCTAssertEqual(store.capturedIdeas.count, 2) // dismissal is a flag, not a delete
        // Two devices capturing concurrently: the merge keeps both notes.
        let remote = CapturedIdea(title: "From the other phone", createdAt: date)
        store.merge(tasks: [], sessions: [], sharedSettings: nil, capturedIdeas: [remote])
        XCTAssertEqual(store.openIdeas.map(\.title), ["From the other phone"])
        XCTAssertEqual(PartyStore(fileURL: url, now: { date }).capturedIdeas.count, 3)
    }
}
