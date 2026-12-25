import Foundation

/// Presentation data only. The extension never opens the household store or CloudKit.
enum PartyWidgetConstants {
    static let group = "group.com.aydinsareffhibbert.cleaningparty"
    static let kind = "CleaningPartyNextTask"
    static let scheme = "cleaningparty-widget"
    static let homeURL = URL(string: "cleaningparty-widget://home")!
    // A bounded cache survives overnight; the app still validates every Start.
    static let validity: TimeInterval = 7 * 24 * 60 * 60
}

struct WidgetSuggestion: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var taskID: String
    var scope: String
    var title: String
    var minutes: Int
    var symbol: String? = nil
}

struct WidgetPlanningPreferences: Codable, Equatable {
    var size: String
    var minutes: Int
    var lightEffort: Bool
}

struct PartyWidgetSnapshot: Codable, Equatable {
    enum State: String, Codable { case ready, empty, blocked, active }
    var version = 1
    var epoch: UUID
    var createdAt: Date
    var expiresAt: Date
    var preferences: WidgetPlanningPreferences
    var state: State
    var suggestions: [WidgetSuggestion]
    var activeTitle: String?
    var activePaused: Bool = false

    func isFresh(at date: Date) -> Bool {
        version == 1 && createdAt <= date && date < expiresAt && expiresAt.timeIntervalSince(createdAt) <= PartyWidgetConstants.validity
    }
    func startURL(for suggestion: WidgetSuggestion) -> URL? {
        guard state == .ready, suggestions.contains(suggestion) else { return nil }
        var url = URLComponents()
        url.scheme = PartyWidgetConstants.scheme; url.host = "start"
        url.queryItems = [URLQueryItem(name: "epoch", value: epoch.uuidString), URLQueryItem(name: "token", value: suggestion.id.uuidString)]
        return url.url
    }
}

enum WidgetRoute: Equatable {
    case home
    case start(epoch: UUID, token: UUID)

    init?(url: URL) {
        guard url.absoluteString.utf8.count <= 256,
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false),
              value.scheme == PartyWidgetConstants.scheme, value.user == nil, value.password == nil,
              value.port == nil, value.path.isEmpty, value.fragment == nil else { return nil }
        if value.host == "home", value.query == nil { self = .home; return }
        guard value.host == "start", let items = value.queryItems, items.count == 2,
              Set(items.map(\.name)) == Set(["epoch", "token"]),
              let epochValue = items.first(where: { $0.name == "epoch" })?.value, let epoch = UUID(uuidString: epochValue),
              let tokenValue = items.first(where: { $0.name == "token" })?.value, let token = UUID(uuidString: tokenValue) else { return nil }
        self = .start(epoch: epoch, token: token)
    }
}

/// Atomic files, with a separate epoch-scoped selection so an extension cannot
/// overwrite app-authored content during a concurrent household update.
struct WidgetSnapshotStorage {
    let root: URL
    private struct Selection: Codable { var epoch: UUID; var token: UUID }
    private var snapshotURL: URL { root.appendingPathComponent("next-task-v1.json") }
    private var selectionURL: URL { root.appendingPathComponent("next-task-selection-v1.json") }

    static var shared: Self? {
        #if os(iOS)
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PartyWidgetConstants.group) else { return nil }
        return Self(root: root.appendingPathComponent("NextTaskWidget", isDirectory: true))
        #else
        return nil
        #endif
    }
    func read() -> PartyWidgetSnapshot? {
        guard let size = try? snapshotURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 131_072,
              let data = try? Data(contentsOf: snapshotURL), let value = try? JSONDecoder().decode(PartyWidgetSnapshot.self, from: data),
              value.version == 1, value.suggestions.count <= 40,
              Set(value.suggestions.map(\.id)).count == value.suggestions.count,
              value.suggestions.allSatisfy({ !$0.taskID.isEmpty && $0.taskID.utf8.count <= 512 && $0.title.count <= 120 && ($0.symbol == nil || $0.symbol!.utf8.count <= 128) && ["full", "bite"].contains($0.scope) && (1...240).contains($0.minutes) }) else { return nil }
        return value
    }
    func selected(in snapshot: PartyWidgetSnapshot) -> WidgetSuggestion? {
        guard snapshot.state == .ready else { return nil }
        if let data = try? Data(contentsOf: selectionURL), data.count <= 1024,
           let selection = try? JSONDecoder().decode(Selection.self, from: data), selection.epoch == snapshot.epoch,
           let item = snapshot.suggestions.first(where: { $0.id == selection.token }) { return item }
        return snapshot.suggestions.first
    }
    func write(_ snapshot: PartyWidgetSnapshot) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resource = URLResourceValues(); resource.isExcludedFromBackup = true
        var directory = root; try? directory.setResourceValues(resource)
    }
    /// Compare the displayed selection as well as epoch: redelivered or stale swap
    /// intents have no effect. No timer, completion or reward mutations occur here.
    @discardableResult func cycle(epoch: UUID, displayedToken: UUID, at date: Date) throws -> Bool {
        guard let snapshot = read(), snapshot.epoch == epoch, snapshot.isFresh(at: date), snapshot.state == .ready,
              snapshot.suggestions.count > 1, selected(in: snapshot)?.id == displayedToken,
              let index = snapshot.suggestions.firstIndex(where: { $0.id == displayedToken }) else { return false }
        let next = snapshot.suggestions[(index + 1) % snapshot.suggestions.count]
        try JSONEncoder().encode(Selection(epoch: epoch, token: next.id)).write(to: selectionURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
}
