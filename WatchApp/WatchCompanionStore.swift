import Combine
import Foundation
import UIKit
import WatchConnectivity
import WatchKit
import WidgetKit

@MainActor
final class WatchCompanionStore: NSObject, ObservableObject {
    static let shared = WatchCompanionStore()
    @Published private(set) var snapshot = WatchSnapshotStorage.loadSnapshot()
    @Published private(set) var phoneReachable = WCSession.isSupported() && WCSession.default.isReachable
    @Published private(set) var isSending = false
    @Published private(set) var statusText: String?
    @Published private(set) var pendingCommand = WatchSnapshotStorage.loadPendingCommand()
    @Published private(set) var summary: WatchPartySummary?
    @Published private(set) var stickerArtwork: UIImage?
    @Published private(set) var taskCompletionPartyID: String?
    private var session: WCSession? = WCSession.isSupported() ? .default : nil

    private override init() {
        super.init()
        session?.delegate = self
        session?.activate()
    }

    var isStale: Bool { snapshot?.isFresh() != true }
    private var inFlight: WatchPartyCommand?

    func refresh() {
        guard !isSending else { return }
        guard let session, session.isReachable else {
            phoneReachable = false
            statusText = "iPhone not reachable. Showing the last saved update."
            return
        }
        phoneReachable = true
        if pendingCommand != nil { retryPendingCommand(); return }
        send(WatchPartyCommand(generation: snapshot?.generation ?? "",
                               expectedRevision: snapshot?.revision ?? 0,
                               action: .refresh))
    }

    func dismissSummary() {
        summary = nil
        stickerArtwork = nil
    }

    func submit(_ action: WatchPartyAction, planToken: String? = nil, partyID: String? = nil, taskID: String? = nil) {
        guard !isSending else { return }
        if action == .refresh { refresh(); return }
        guard let snapshot else {
            statusText = "Open Cleaning Party on your iPhone to get the latest plan."
            return
        }
        if action != .refresh && !snapshot.allowedActions.contains(action) {
            statusText = "That control is no longer available. Refresh the party before trying again."
            return
        }
        if action != .refresh && !snapshot.isFresh() {
            statusText = "This update expired. Refresh the party before making a change."
            refresh()
            return
        }
        if action != .refresh && (snapshot.actionLeaseToken == nil || snapshot.actionLeaseExpiresAt.map({ $0 > .now }) != true) {
            statusText = "Refreshing this control before making a change. Try again when the latest party appears."
            refresh()
            return
        }
        guard phoneReachable, let session, session.isReachable else {
            phoneReachable = false
            statusText = "iPhone not reachable. Reconnect to make changes."
            return
        }
        if let pendingCommand {
            statusText = "Checking whether your last change was saved…"
            send(pendingCommand)
            return
        }
        let command = WatchPartyCommand(
            generation: snapshot.generation,
            expectedRevision: snapshot.revision,
            action: action,
            planSignature: action == .start || action == .chooseNext ? snapshot.planSignature : nil,
            planToken: planToken ?? (action == .start ? snapshot.planToken : nil),
            actionLeaseToken: action == .refresh ? nil : snapshot.actionLeaseToken,
            partyID: partyID ?? snapshot.activePartyID,
            taskID: taskID ?? snapshot.activeItem?.taskID
        )
        taskCompletionPartyID = nil
        pendingCommand = command
        WatchSnapshotStorage.savePendingCommand(command)
        send(command)
    }

    func retryPendingCommand() {
        guard let pendingCommand else { refresh(); return }
        guard phoneReachable else {
            statusText = "Reconnect the iPhone to check whether this was saved."
            return
        }
        statusText = "Checking whether your last change was saved…"
        send(pendingCommand)
    }

    private func send(_ command: WatchPartyCommand) {
        guard !isSending else { return }
        guard let session, session.isReachable, let data = try? JSONEncoder().encode(command) else {
            statusText = "iPhone not reachable. Reconnect to continue."
            return
        }
        isSending = true
        inFlight = command
        session.sendMessage([WatchCompanionMessageKey.command: data,
                             WatchCompanionMessageKey.wantsStickerArtwork: true], replyHandler: { [weak self] reply in
            Task { @MainActor in self?.consume(reply, command: command) }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.inFlight?.id == command.id else { return }
                self.inFlight = nil
                self.isSending = false
                self.phoneReachable = session.isReachable
                self.statusText = command.action == .refresh
                    ? "Couldn’t refresh the party. Try again when the iPhone is available."
                    : "No confirmation yet. Check the same change when the iPhone is available."
            }
        })
    }

    private func consume(_ message: [String: Any], command: WatchPartyCommand) {
        guard inFlight?.id == command.id else { return }
        inFlight = nil
        isSending = false
        guard let data = message[WatchCompanionMessageKey.result] as? Data,
              let result = try? JSONDecoder().decode(WatchPartyCommandResult.self, from: data),
              result.commandID == command.id else {
            statusText = "The iPhone replied without a save confirmation. Check again."
            return
        }
        if let received = result.snapshot { accept(received) }
        switch result.status {
        case .accepted:
            var completedTask = false
            if pendingCommand?.id == result.commandID {
                pendingCommand = nil
                WatchSnapshotStorage.savePendingCommand(nil)
                if result.summary?.sticker?.showsArtwork == true,
                   let data = message[WatchCompanionMessageKey.stickerArtwork] as? Data,
                   data.count <= WatchCompanionMessageKey.maximumStickerArtworkBytes {
                    stickerArtwork = UIImage(data: data)
                } else {
                    stickerArtwork = nil
                }
                summary = result.summary
                if result.summary?.hapticsEnabled == true { WKInterfaceDevice.current().play(.success) }
                if command.action == .completeCurrent, result.summary == nil,
                   let partyID = command.partyID, snapshot?.activePartyID == partyID {
                    taskCompletionPartyID = partyID
                    completedTask = true
                }
            }
            statusText = command.action == .refresh || completedTask ? nil : result.message ?? "Saved on iPhone."
        case .stale:
            if pendingCommand?.id == result.commandID {
                pendingCommand = nil
                WatchSnapshotStorage.savePendingCommand(nil)
            }
            statusText = result.message ?? "Party changed on iPhone. Review the latest update before trying again."
        case .rejected, .unavailable:
            if result.status == .rejected, pendingCommand?.id == result.commandID {
                pendingCommand = nil
                WatchSnapshotStorage.savePendingCommand(nil)
            }
            statusText = result.message ?? (result.status == .unavailable
                ? "The iPhone has not confirmed this change. Check again using the same request."
                : "The iPhone could not save that change.")
        }
    }

    private func accept(_ incoming: WatchPartySnapshot) {
        guard incoming.schemaVersion == WatchPartySnapshot.currentSchemaVersion else {
            statusText = "Update Cleaning Party on both devices to continue."
            return
        }
        if let current = snapshot {
            if current.generation == incoming.generation {
                if incoming.revision < current.revision { return }
                if incoming.revision == current.revision && incoming.publishedAt < current.publishedAt { return }
            } else if incoming.publishedAt < current.publishedAt {
                return
            }
        }
        if taskCompletionPartyID != incoming.activePartyID {
            taskCompletionPartyID = nil
        }
        snapshot = incoming
        WatchSnapshotStorage.save(incoming)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension WatchCompanionStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.phoneReachable = session.isReachable
            if let data = session.receivedApplicationContext[WatchCompanionMessageKey.snapshot] as? Data,
               let received = try? JSONDecoder().decode(WatchPartySnapshot.self, from: data) {
                self.accept(received)
            }
            if session.isReachable { self.refresh() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.phoneReachable = session.isReachable
            if session.isReachable {
                if self.pendingCommand != nil { self.retryPendingCommand() }
                else { self.refresh() }
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchCompanionMessageKey.snapshot] as? Data,
              let received = try? JSONDecoder().decode(WatchPartySnapshot.self, from: data) else { return }
        Task { @MainActor in self.accept(received) }
    }
}
