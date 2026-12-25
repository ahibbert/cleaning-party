#if canImport(CloudKit)
import XCTest
import CloudKit
@testable import CleaningParty

@MainActor final class GroupCloudRecordTests: XCTestCase {
    func testZoneRecordRoundTripAndWrongIdentityRejection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PartyStore(fileURL: root.appending(path: "fixture.json"), installationID: "a")
        let cloud = CloudSync(storageRoot: root, testing: true)
        cloud.bind(store)
        let group = TaskGroupTemplate.weekly
        let start = try await cloud.performGroup(.start(groupID: group.id), name: "Bec", store: store)
        let party = try await cloud.performGroup(.complete(partyID: start.id, taskID: "balcony"), name: "Bec", store: store)
        let zone = CKRecordZone.ID(zoneName: "fixture", ownerName: CKCurrentUserDefaultName)
        let template = CKRecord(recordType: "CPTaskGroup", recordID: .init(recordName: "group-" + group.id.uuidString, zoneID: zone))
        template["payload"] = try JSONEncoder().encode(group) as CKRecordValue
        let record = CKRecord(recordType: "CPGroupParty", recordID: .init(recordName: "group-party-" + party.id.uuidString, zoneID: zone))
        record["payload"] = try JSONEncoder().encode(party) as CKRecordValue
        let decoded = try cloud.decodeGroups([record, template])
        XCTAssertEqual(decoded.parties.first?.completions["balcony"]?.member.name, "Bec")
        XCTAssertEqual(decoded, store.groupState)
        XCTAssertEqual(try cloud.decodeGroups([]), GroupState())
        let wrong = CKRecord(recordType: "CPGroupParty", recordID: .init(recordName: "wrong", zoneID: zone))
        wrong["payload"] = record["payload"]
        XCTAssertThrowsError(try cloud.decodeGroups([wrong]))
        XCTAssertThrowsError(try cloud.decodeGroups([record, record]))
        record["payload"] = Data("truncated".utf8) as CKRecordValue
        XCTAssertThrowsError(try cloud.decodeGroups([record]))
        XCTAssertEqual(store.groupState, decoded)
    }
}
#endif
