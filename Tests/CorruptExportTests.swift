import XCTest
@testable import CleaningParty

@MainActor
final class CorruptExportTests: XCTestCase {
    func testUnreadableSnapshotBlocksStructuredHouseholdExport() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "household.json")
        try Data("{ definitely not a household snapshot".utf8).write(to: file)

        let store = PartyStore(fileURL: file, installationID: "test")

        XCTAssertTrue(store.savedHouseholdUnreadable)
        XCTAssertThrowsError(try store.portableExportData()) { error in
            XCTAssertEqual(error as? PartyStoreExportError, .savedHouseholdUnreadable)
        }
    }

    func testRecoveryExportPreservesUnreadableSnapshotBytesExactly() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "household.json")
        let original = Data([0, 255, 123, 34, 116, 97, 115, 107, 115, 34, 58, 91, 0, 10])
        try original.write(to: file)

        let store = PartyStore(fileURL: file, installationID: "test")
        let recoveryFile = folder.appending(path: "recovery.json")
        try store.unreadableSnapshotRecoveryData().write(to: recoveryFile)

        XCTAssertEqual(try Data(contentsOf: recoveryFile), original)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testReadFailureBlocksStructuredExportWithoutOfferingMissingRecoveryBytes() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "household.json")
        // A directory exists at the snapshot path, so Data(contentsOf:) reliably fails.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let store = PartyStore(fileURL: file, installationID: "test")

        XCTAssertTrue(store.savedHouseholdUnreadable)
        XCTAssertFalse(store.unreadableSnapshotRecoveryAvailable)
        XCTAssertThrowsError(try store.portableExportData()) { error in
            XCTAssertEqual(error as? PartyStoreExportError, .savedHouseholdUnreadable)
        }
        XCTAssertThrowsError(try store.unreadableSnapshotRecoveryData()) { error in
            XCTAssertEqual(error as? PartyStoreExportError, .noUnreadableSnapshot)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testHealthyHouseholdStillProducesStructuredExport() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "household.json")
        let store = PartyStore(fileURL: file, installationID: "test")

        XCTAssertFalse(store.savedHouseholdUnreadable)
        let exported = try store.portableExportData()
        XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("\"tasks\""))
    }
}
