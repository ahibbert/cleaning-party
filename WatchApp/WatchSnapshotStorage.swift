import Foundation

enum WatchSnapshotStorage {
    static let groupID = "group.com.aydinsareffhibbert.cleaningparty"
    private static let snapshotKey = "watch.latestSnapshot.v1"
    private static let pendingKey = "watch.pendingCommand.v1"

    static var defaults: UserDefaults? { UserDefaults(suiteName: groupID) }

    static func loadSnapshot() -> WatchPartySnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(WatchPartySnapshot.self, from: data)
    }

    static func save(_ snapshot: WatchPartySnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
    }

    static func loadPendingCommand() -> WatchPartyCommand? {
        guard let data = defaults?.data(forKey: pendingKey) else { return nil }
        return try? JSONDecoder().decode(WatchPartyCommand.self, from: data)
    }

    static func savePendingCommand(_ command: WatchPartyCommand?) {
        guard let defaults else { return }
        guard let command, let data = try? JSONEncoder().encode(command) else {
            defaults.removeObject(forKey: pendingKey)
            return
        }
        defaults.set(data, forKey: pendingKey)
    }
}
