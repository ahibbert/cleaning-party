import AppIntents
import ActivityKit
import Foundation

private enum PartyIntentHandoff {
    static let group = "group.com.aydinsareffhibbert.cleaningparty"
    static let defaults = UserDefaults(suiteName: group)
    static let startMinutes = "party.intent.pendingStartMinutes.v1"
    static let finishParty = "party.intent.pendingFinish.v1"
}

struct StartPartyIntent: AppIntent {
    static var title: LocalizedStringResource = "Start a cleaning party"
    static var description = IntentDescription("Start a small Cleaning Party session.")
    static var openAppWhenRun = true

    @Parameter(title: "Minutes", default: 10) var minutes: Int
    init() {}
    init(minutes: Int) { self.minutes = minutes }

    func perform() async throws -> some IntentResult {
        PartyIntentHandoff.defaults?.set(min(max(minutes, 2), 30), forKey: PartyIntentHandoff.startMinutes)
        return .result()
    }
}

struct FinishPartyLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Finish this cleaning party"
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        PartyIntentHandoff.defaults?.set(true, forKey: PartyIntentHandoff.finishParty)
        // The app consumes the handoff and records the party. This also dismisses
        // the activity if the app cannot complete that handoff.
        for activity in Activity<PartyActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}

struct CleaningPartyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartPartyIntent(), phrases: [
            "Start a cleaning party in \(.applicationName)",
            "Start a 10-minute cleaning party in \(.applicationName)"
        ], shortTitle: "Start a party", systemImageName: "sparkles")
    }
}
