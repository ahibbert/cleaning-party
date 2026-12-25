import Foundation

enum WatchCompanionMessageKey {
    static let command = "cleaningParty.watch.command.v1"
    static let result = "cleaningParty.watch.result.v1"
    static let snapshot = "cleaningParty.watch.snapshot.v1"
    static let wantsStickerArtwork = "cleaningParty.watch.wantsStickerArtwork.v1"
    static let stickerArtwork = "cleaningParty.watch.stickerArtwork.v1"
    static let maximumStickerArtworkBytes = 16_384
}

/// A deliberately small, versioned view of the paired iPhone's current party.
/// This is presentation data only; the watch never owns household or reward data.
enum WatchPartyState: String, Codable, Sendable {
    case ready
    case active
    case paused
    case empty
    case blocked
    case unsupported
}

enum WatchPartyAction: String, Codable, CaseIterable, Sendable {
    case refresh
    case chooseNext
    case start
    case pause
    case resume
    case completeCurrent
    case finishHere
    case keepGoing
}

struct WatchTaskCard: Codable, Equatable, Identifiable, Sendable {
    var id: String { taskID + ":" + scope }
    let taskID: String
    let scope: String
    let title: String
    let estimateMinutes: Int
    let symbol: String
    let firstAction: String
    let stoppingPoint: String
    var steps: [String]? = nil
}

struct WatchPartySnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let generation: String
    let revision: UInt64
    let publishedAt: Date
    let expiresAt: Date
    let actionLeaseExpiresAt: Date?
    let state: WatchPartyState
    let partySize: String?
    let partyMinutes: Int?
    let isMix: Bool
    let planSignature: String?
    let planToken: String?
    let actionLeaseToken: String?
    let suggestion: WatchTaskCard?
    let lineup: [WatchTaskCard]
    let activePartyID: String?
    let activeItem: WatchTaskCard?
    let activeItemIndex: Int?
    let activeItemCount: Int?
    /// Elapsed seconds at `timerUpdatedAt`; the watch derives the display from the
    /// timestamps and never needs a background process to advance the clock.
    let elapsedSeconds: TimeInterval?
    let timerUpdatedAt: Date?
    let timerPaused: Bool?
    let targetSeconds: TimeInterval?
    let budgetAcknowledged: Bool?
    let allowedActions: [WatchPartyAction]
    let statusMessage: String?

    init(
        generation: String,
        revision: UInt64,
        publishedAt: Date,
        expiresAt: Date,
        actionLeaseExpiresAt: Date? = nil,
        state: WatchPartyState,
        partySize: String? = nil,
        partyMinutes: Int? = nil,
        isMix: Bool = false,
        planSignature: String? = nil,
        planToken: String? = nil,
        actionLeaseToken: String? = nil,
        suggestion: WatchTaskCard? = nil,
        lineup: [WatchTaskCard] = [],
        activePartyID: String? = nil,
        activeItem: WatchTaskCard? = nil,
        activeItemIndex: Int? = nil,
        activeItemCount: Int? = nil,
        elapsedSeconds: TimeInterval? = nil,
        timerUpdatedAt: Date? = nil,
        timerPaused: Bool? = nil,
        targetSeconds: TimeInterval? = nil,
        budgetAcknowledged: Bool? = nil,
        allowedActions: [WatchPartyAction] = [.refresh],
        statusMessage: String? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.generation = generation
        self.revision = revision
        self.publishedAt = publishedAt
        self.expiresAt = expiresAt
        self.actionLeaseExpiresAt = actionLeaseExpiresAt
        self.state = state
        self.partySize = partySize
        self.partyMinutes = partyMinutes
        self.isMix = isMix
        self.planSignature = planSignature
        self.planToken = planToken
        self.actionLeaseToken = actionLeaseToken
        self.suggestion = suggestion
        self.lineup = lineup
        self.activePartyID = activePartyID
        self.activeItem = activeItem
        self.activeItemIndex = activeItemIndex
        self.activeItemCount = activeItemCount
        self.elapsedSeconds = elapsedSeconds
        self.timerUpdatedAt = timerUpdatedAt
        self.timerPaused = timerPaused
        self.targetSeconds = targetSeconds
        self.budgetAcknowledged = budgetAcknowledged
        self.allowedActions = allowedActions
        self.statusMessage = statusMessage
    }

    func isFresh(at date: Date = .now) -> Bool {
        schemaVersion == Self.currentSchemaVersion && expiresAt > date
    }

    func displayedElapsedSeconds(at date: Date = .now) -> TimeInterval? {
        guard let elapsedSeconds, let timerUpdatedAt else { return nil }
        guard timerPaused != true else { return max(0, elapsedSeconds) }
        return max(0, elapsedSeconds + date.timeIntervalSince(timerUpdatedAt))
    }
}

struct WatchPartyCommand: Codable, Equatable, Identifiable, Sendable {
    static let currentSchemaVersion = 1
    let schemaVersion: Int
    let id: UUID
    let generation: String
    let expectedRevision: UInt64
    let issuedAt: Date
    let action: WatchPartyAction
    let planSignature: String?
    let planToken: String?
    let actionLeaseToken: String?
    let partyID: String?
    let taskID: String?

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        id: UUID = UUID(),
        generation: String,
        expectedRevision: UInt64,
        issuedAt: Date = .now,
        action: WatchPartyAction,
        planSignature: String? = nil,
        planToken: String? = nil,
        actionLeaseToken: String? = nil,
        partyID: String? = nil,
        taskID: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.generation = generation
        self.expectedRevision = expectedRevision
        self.issuedAt = issuedAt
        self.action = action
        self.planSignature = planSignature
        self.planToken = planToken
        self.actionLeaseToken = actionLeaseToken
        self.partyID = partyID
        self.taskID = taskID
    }

    var hasBoundedFields: Bool {
        generation.utf8.count <= 128 &&
        (planToken?.utf8.count ?? 0) <= 128 &&
        (planSignature?.utf8.count ?? 0) <= 4096 &&
        (actionLeaseToken?.utf8.count ?? 0) <= 128 &&
        (partyID?.utf8.count ?? 0) <= 128 &&
        (taskID?.utf8.count ?? 0) <= 200
    }
}

/// Small durable idempotency receipt kept in the phone's household snapshot.
/// The command's presentation snapshot is regenerated from current phone state.
struct WatchCommandReceipt: Codable, Equatable, Identifiable, Sendable {
    var id: UUID { commandID }
    let commandID: UUID
    let status: WatchPartyCommandResult.Status
    let recordedAt: Date
    let revision: UInt64
    let partyID: String?
    let taskID: String?
    let message: String?
}

struct WatchPartyCommandResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case accepted
        case stale
        case rejected
        case unavailable
    }

    let commandID: UUID
    let status: Status
    let snapshot: WatchPartySnapshot?
    let message: String?
    var summary: WatchPartySummary? = nil
}

struct WatchPartySummary: Codable, Equatable, Sendable {
    let elapsedSeconds: TimeInterval
    let completedTasks: Int
    let hapticsEnabled: Bool
    var sticker: WatchStickerReward? = nil
    var savedRewardEnvelope: Bool? = nil
}

struct WatchStickerReward: Codable, Equatable, Sendable {
    let imageName: String
    let title: String
    let showsArtwork: Bool
}
