import CloudKit
import XCTest
@testable import CleaningParty

@MainActor
final class HouseholdSharedSettingsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func make(_ name: String = "home", now: Date = Date(timeIntervalSince1970: 100)) -> PartyStore {
        PartyStore(fileURL: root.appending(path: name + ".json"), now: { now }, installationID: name)
    }

    func testNewerIncomingSharedSettingChangesWrapUpStyle() {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        store.merge(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings(updatedAt: Date(timeIntervalSince1970: 200), wrapUpStyle: WrapUpStyle.namesNoTotals.rawValue))
        XCTAssertEqual(store.settings.wrapUpStyleMode, .namesNoTotals)
    }

    func testOlderAndEqualIncomingSharedSettingsAreIgnored() {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        store.updateSettings({ var value = store.settings; value.wrapUpStyle = WrapUpStyle.namesNoTotals.rawValue; return value }())
        let timestamp = store.sharedSettings.updatedAt
        for date in [timestamp.addingTimeInterval(-1), timestamp] {
            store.merge(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings(updatedAt: date, wrapUpStyle: WrapUpStyle.collectiveOnly.rawValue))
        }
        XCTAssertEqual(store.settings.wrapUpStyleMode, .namesNoTotals)
    }

    func testIncomingSharedSettingDoesNotChangeDeviceLocalPreferences() {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        var local = store.settings
        local.audio = "Quiet"; local.audioURL = "https://music.example.com/list"
        local.remindersEnabled = true; local.reminderDays = 5; local.reminderHour = 8; local.reminderMinute = 25
        store.updateSettings(local)
        let incoming = HouseholdSharedSettings(updatedAt: Date(timeIntervalSince1970: 300), wrapUpStyle: WrapUpStyle.collectiveOnly.rawValue)
        store.merge(tasks: [], sessions: [], sharedSettings: incoming)
        XCTAssertEqual(store.settings.wrapUpStyleMode, .collectiveOnly)
        XCTAssertEqual(store.settings.audio, "Quiet")
        XCTAssertEqual(store.settings.audioURL, "https://music.example.com/list")
        XCTAssertTrue(store.settings.remindersEnabled)
        XCTAssertEqual(store.settings.reminderDays, 5)
        XCTAssertEqual(store.settings.reminderHour, 8)
        XCTAssertEqual(store.settings.reminderMinute, 25)
    }

    func testReplaceHouseholdAppliesSharedStyleAndKeepsDeviceLocalPreferences() {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = make()
        var local = store.settings
        local.audio = "Quiet"; local.audioURL = "https://music.example.com/list"
        local.remindersEnabled = true; local.reminderDays = 6; local.reminderHour = 7; local.reminderMinute = 45
        store.updateSettings(local)
        XCTAssertTrue(store.replaceHousehold(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings(updatedAt: Date(timeIntervalSince1970: 300), wrapUpStyle: WrapUpStyle.namesNoTotals.rawValue)))
        XCTAssertEqual(store.settings.wrapUpStyleMode, .namesNoTotals)
        XCTAssertEqual(store.settings.audio, "Quiet")
        XCTAssertEqual(store.settings.audioURL, "https://music.example.com/list")
        XCTAssertTrue(store.settings.remindersEnabled)
        XCTAssertEqual(store.settings.reminderDays, 6)
        XCTAssertEqual(store.settings.reminderHour, 7)
        XCTAssertEqual(store.settings.reminderMinute, 45)
    }

    func testPreWrapUpStyleSettingsPayloadStillDefaultsToAttributed() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PartySettings())) as? [String: Any])
        object.removeValue(forKey: "wrapUpStyle")
        let legacy = try JSONDecoder().decode(PartySettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.wrapUpStyleMode, .attributed)
    }

    func testMissingLegacyAndInvalidHouseholdSettingRecordsAreIgnored() throws {
        XCTAssertNil(CloudSync.decodeSharedSettingRecord(nil))
        let zone = CKRecordZone.ID(zoneName: "household", ownerName: "owner")
        let missingPayload = CKRecord(recordType: "CPHouseholdSetting", recordID: CKRecord.ID(recordName: "household-setting", zoneID: zone))
        XCTAssertNil(CloudSync.decodeSharedSettingRecord(missingPayload))
        let legacy = CKRecord(recordType: "CPHouseholdSetting", recordID: CKRecord.ID(recordName: "household-setting", zoneID: zone))
        legacy["payload"] = Data("{}".utf8) as CKRecordValue
        XCTAssertNil(CloudSync.decodeSharedSettingRecord(legacy))
        let invalid = CKRecord(recordType: "CPHouseholdSetting", recordID: CKRecord.ID(recordName: "household-setting", zoneID: zone))
        invalid["payload"] = try JSONEncoder().encode(HouseholdSharedSettings(updatedAt: Date(), wrapUpStyle: " ")) as CKRecordValue
        XCTAssertNil(CloudSync.decodeSharedSettingRecord(invalid))

        let store = make("invalid")
        store.updateSettings({ var value = store.settings; value.wrapUpStyle = WrapUpStyle.namesNoTotals.rawValue; return value }())
        store.merge(tasks: [], sessions: [], sharedSettings: HouseholdSharedSettings(updatedAt: Date(timeIntervalSince1970: 1_000), wrapUpStyle: "unknown"))
        XCTAssertEqual(store.settings.wrapUpStyleMode, .namesNoTotals)
    }

    func testHouseholdSettingRecordRoundTrips() throws {
        let zone = CKRecordZone.ID(zoneName: "household", ownerName: "owner")
        let expected = HouseholdSharedSettings(updatedAt: Date(timeIntervalSince1970: 500), wrapUpStyle: WrapUpStyle.collectiveOnly.rawValue)
        let record = CKRecord(recordType: "CPHouseholdSetting", recordID: CKRecord.ID(recordName: "household-setting", zoneID: zone))
        record["payload"] = try JSONEncoder().encode(expected) as CKRecordValue
        XCTAssertEqual(CloudSync.decodeSharedSettingRecord(record), expected)
    }
}
