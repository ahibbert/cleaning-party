import Foundation
import Combine
import WatchConnectivity

/// The iPhone remains the source of truth. WatchConnectivity only transports a
/// small snapshot and commands which PartyStore validates and saves atomically.
@MainActor
final class WatchCompanionBridge: NSObject, ObservableObject {
    private weak var store: PartyStore?
    private var session: WCSession? = WCSession.isSupported() ? .default : nil
    private var didActivate = false

    func activate(with store: PartyStore) {
        self.store = store
        guard !didActivate, let session else { return }
        didActivate = true
        session.delegate = self
        session.activate()
        publishLatestSnapshot()
    }

    func publishLatestSnapshot() {
        guard let session, session.activationState == .activated,
              let store, let data = try? JSONEncoder().encode(store.makeWatchSnapshot()) else { return }
        do {
            try session.updateApplicationContext([WatchCompanionMessageKey.snapshot: data])
        } catch {
            // Application context is a convenience cache. The next activation or
            // foreground refresh will publish the current durable phone state.
        }
    }

    private func receive(_ message: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let data = message[WatchCompanionMessageKey.command] as? Data,
              data.count <= 16_384,
              let command = try? JSONDecoder().decode(WatchPartyCommand.self, from: data),
              command.hasBoundedFields,
              let store else {
            reply([:])
            return
        }
        let result = store.handleWatchCommand(command)
        guard let resultData = try? JSONEncoder().encode(result) else {
            reply([:])
            return
        }
        var response: [String: Any] = [WatchCompanionMessageKey.result: resultData]
        var replyDataBytes = resultData.count
        if let snapshot = result.snapshot,
           let snapshotData = try? JSONEncoder().encode(snapshot) {
            response[WatchCompanionMessageKey.snapshot] = snapshotData
            replyDataBytes += snapshotData.count
            if let session, session.activationState == .activated {
                try? session.updateApplicationContext([WatchCompanionMessageKey.snapshot: snapshotData])
            }
        }
        // Keep the artwork optional so a large plan still gets its save confirmation.
        if message[WatchCompanionMessageKey.wantsStickerArtwork] as? Bool == true,
           let sticker = result.summary?.sticker, sticker.showsArtwork,
           replyDataBytes < 32_768,
           let artwork = StickerImages.watchThumbnail(sticker.imageName),
           replyDataBytes + artwork.count <= 32_768 {
            response[WatchCompanionMessageKey.stickerArtwork] = artwork
        }
        reply(response)
    }
}

extension WatchCompanionBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.publishLatestSnapshot() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            session.activate()
            self.publishLatestSnapshot()
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in self.receive(message, reply: replyHandler) }
    }
}
