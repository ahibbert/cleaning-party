#if os(iOS)
import Foundation
import AppIntents

struct ChooseAnotherWidgetTask: AppIntent {
    static var title: LocalizedStringResource = "Choose another cleaning task"
    static var description = IntentDescription("Shows another suggestion in the Cleaning Party widget.")
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Snapshot") var epoch: String
    @Parameter(title: "Displayed suggestion") var token: String

    init() {}
    init(epoch: UUID, token: UUID) { self.epoch = epoch.uuidString; self.token = token.uuidString }

    func perform() async throws -> some IntentResult {
        if let epoch = UUID(uuidString: epoch), let token = UUID(uuidString: token), let storage = WidgetSnapshotStorage.shared {
            _ = try storage.cycle(epoch: epoch, displayedToken: token, at: Date())
        }
        return .result()
    }
}
#endif
