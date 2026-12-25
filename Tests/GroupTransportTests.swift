#if canImport(CloudKit)
import CloudKit
import XCTest
@testable import CleaningParty

/// Only the network is a fixture. Commands and the fast poll go through
/// CloudSync, using real CKRecords and independent protected snapshot files.
@MainActor final class GroupTransportTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let start = GroupAction.start(groupID: TaskGroupTemplate.weeklyID)
    private var records: [String: CKRecord] = [:]
    private var beforeSave: (() async throws -> Void)?
    private var loseReply = false
    private var saves = 0
    private var polls = 0

    private func clone(_ record: CKRecord) -> CKRecord {
        let copy = CKRecord(recordType: record.recordType, recordID: record.recordID)
        copy["payload"] = record["payload"] as? Data
        return copy
    }

    private func device(_ id: String, trial: PartyStore? = nil) throws -> (PartyStore, CloudSync) {
        let folder = root.appending(path: id)
        let key = id + "/owner/family"
        let store = trial ?? PartyStore(fileURL: folder.appending(path: "home.json"), installationID: id, cloudHouseholdKey: key)
        let context: [String: Any] = ["account": id, "owner": "owner", "zoneName": "family", "shared": true]
        try JSONSerialization.data(withJSONObject: ["context": context, "retiredZoneNames": []])
            .write(to: folder.appending(path: "release-connection-v3.json"))
        let fixture = CloudSync.GroupTransport(authorize: {}, read: { [unowned self] in
            self.records.values.map(self.clone)
        }, save: { [unowned self] batch in
            self.saves += 1
            if let race = self.beforeSave {
                self.beforeSave = nil
                try await race()
                throw CKError(_nsError: NSError(domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue))
            }
            for record in batch { self.records[record.recordID.recordName] = self.clone(record) }
            if self.loseReply {
                self.loseReply = false
                throw URLError(.networkConnectionLost)
            }
        }, poll: { [unowned self] ids in
            self.polls += 1
            return ids.compactMap { self.records[$0.recordName] }.map(self.clone)
        })
        let cloud = CloudSync(storageRoot: folder, testing: true, groupFixture: fixture)
        cloud.bind(store)
        cloud.browsingGroups = true
        return (store, cloud)
    }

    func testSimultaneousStartAndChecksReplayOnConfirmedWinner() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, one) = try device("a")
        let (b, two) = try device("b")
        beforeSave = { [start] in _ = try await two.performGroup(start, name: "Bec", store: b) }
        let run = try await one.performGroup(start, name: "Aydin", store: a)
        XCTAssertEqual(run.starter.name, "Bec")
        XCTAssertEqual(run, b.groupState.activeParties.first)
        _ = try await one.performGroup(.join(partyID: run.id), name: "Aydin", store: a)
        beforeSave = { _ = try await two.performGroup(.complete(partyID: run.id, taskID: "balcony"), name: "Bec", store: b) }
        let merged = try await one.performGroup(.complete(partyID: run.id, taskID: "floor-trash"), name: "Aydin", store: a)
        XCTAssertEqual(merged.completions["balcony"]?.member.name, "Bec")
        XCTAssertEqual(merged.completions["floor-trash"]?.member.name, "Aydin")
        beforeSave = { _ = try await two.performGroup(.complete(partyID: run.id, taskID: "floor-items"), name: "Bec", store: b) }
        let same = try await one.performGroup(.complete(partyID: run.id, taskID: "floor-items"), name: "Aydin", store: a)
        XCTAssertEqual(same.completions["floor-items"]?.member.name, "Bec")
        XCTAssertEqual(a.points, 15)
        XCTAssertEqual(a.rewardEvents.count, 3)
        XCTAssertEqual(records.values.filter { $0.recordType == "CPGroupParty" }.count, 1)
        XCTAssertEqual(records.values.filter { $0.recordType == "CPQuickCompletion" }.count, 3)
    }

    func testLostReplyAndForegroundPollUseActualCommandPath() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, one) = try device("a")
        let (b, two) = try device("b")
        let run = try await one.performGroup(start, name: "Aydin", store: a)
        await two.refreshGroupParties()
        XCTAssertEqual(b.groupState.activeParties.first, run)
        let action = GroupAction.complete(partyID: run.id, taskID: "balcony")
        loseReply = true
        do { _ = try await one.performGroup(action, name: "Aydin", store: a); XCTFail("Expected lost response") }
        catch { XCTAssertNil(a.groupState.activeParties.first?.completions["balcony"]) }
        let clock = ContinuousClock()
        let origin = clock.now
        try await Task.sleep(for: GroupState.pollInterval)
        await two.refreshGroupParties()
        XCTAssertEqual(b.groupState.activeParties.first?.completions["balcony"]?.member.name, "Aydin")
        print("GROUP_POLL_FIXTURE actual CloudSync fast poll with in-memory CKRecord transport, no network: \(origin.duration(to: clock.now))")
        XCTAssertEqual(polls, 2)
        let writes = saves
        _ = try await one.performGroup(action, name: "Aydin", store: a)
        XCTAssertEqual(saves, writes)
        XCTAssertEqual(a.points, 5)
        XCTAssertEqual(b.points, 5)
    }

    func testPromotionRaceStopsAtFirstConflictAndPreservesRecovery() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trial = PartyStore(fileURL: root.appending(path: "a/home.json"), installationID: "a")
        let first = try trial.performLocalGroup(start, name: "Aydin")
        _ = try trial.performLocalGroup(.end(partyID: first.id), name: "Aydin")
        _ = try trial.performLocalGroup(start, name: "Aydin")
        XCTAssertTrue(trial.prepareCloudHousehold("a/owner/family", promoteTrial: true))
        let (a, one) = try device("a", trial: trial)
        let (b, two) = try device("b")
        beforeSave = { [start] in _ = try await two.performGroup(start, name: "Bec", store: b) }
        try await one.promoteLocalParties(records: [], store: a)
        XCTAssertEqual(a.groupState.activeParties.first?.starter.name, "Bec")
        XCTAssertEqual(a.groupState.parties.count, 1)
        XCTAssertEqual(records.values.filter { $0.recordType == "CPGroupParty" }.count, 1)
        let backup = try XCTUnwrap(one.retainedBackups().first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: backup)) as? [String: Any])
        let groups = try XCTUnwrap(json["groupState"] as? [String: Any])
        XCTAssertEqual((groups["parties"] as? [Any])?.count, 2)
    }

    func testStaleStartDoesNotCreateNextRunAndFencePreventsPublication() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, one) = try device("a")
        let (b, two) = try device("b")
        let run = try await one.performGroup(start, name: "Aydin", store: a)
        _ = try await one.performGroup(.end(partyID: run.id), name: "Aydin", store: a)
        let closed = try await two.performGroup(start, name: "Bec", store: b)
        XCTAssertFalse(closed.isActive)
        XCTAssertEqual(b.groupState.parties.count, 1)
        beforeSave = { b.lifecycleMutationBlocked = true }
        do { _ = try await two.performGroup(start, name: "Bec", store: b); XCTFail("Expected mutation fence") }
        catch { XCTAssertTrue(b.groupState.activeParties.isEmpty) }
        XCTAssertEqual(records.values.filter { $0.recordType == "CPGroupParty" }.count, 1)
    }

    func testRerunThroughTransportStartsTheNextGenerationForBothDevices() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, one) = try device("a")
        let (b, two) = try device("b")
        let run = try await one.performGroup(start, name: "Aydin", store: a)
        for item in run.items {
            _ = try await one.performGroup(.complete(partyID: run.id, taskID: item.taskID), name: "Aydin", store: a)
        }
        let finished = try XCTUnwrap(a.groupState.parties.first { $0.id == run.id })
        XCTAssertTrue(finished.isComplete)
        let fresh = try await one.performGroup(.rerun(sourcePartyID: run.id), name: "Aydin", store: a)
        XCTAssertEqual(fresh.generation, 2)
        XCTAssertEqual(fresh.items, run.items)
        XCTAssertTrue(fresh.completions.isEmpty)
        XCTAssertTrue(fresh.isActive)
        XCTAssertEqual(records.values.filter { $0.recordType == "CPGroupParty" }.count, 2)
        await two.refreshGroupParties()
        XCTAssertEqual(b.groupState.activeParties.first, fresh)
        _ = try await two.performGroup(.join(partyID: fresh.id), name: "Bec", store: b)
        XCTAssertEqual(b.groupState.activeParties.first?.members.count, 2)
    }
}
#endif
