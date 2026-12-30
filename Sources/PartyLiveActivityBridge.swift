import ActivityKit
import Foundation

@MainActor
enum PartyLiveActivityBridge {
    static func reconcile(_ party: ActiveParty?) async {
        let activities = Activity<PartyActivityAttributes>.activities
        guard let party else {
            for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let elapsed = party.elapsed(at: Date())
        let target = Double(party.plan.minutes * 60)
        let remaining = max(0, target - elapsed)
        let state = PartyActivityAttributes.ContentState(
            stepTitle: party.currentItem?.title ?? "Wrap up your party",
            stepNumber: min(party.currentIndex + 1, party.plan.items.count),
            totalSteps: party.plan.items.count,
            endDate: Date().addingTimeInterval(remaining),
            paused: party.paused
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(max(remaining, 60)))
        if let existing = activities.first(where: { $0.attributes.partyID == party.id }) {
            await existing.update(content)
            for other in activities where other.id != existing.id { await other.end(nil, dismissalPolicy: .immediate) }
        } else {
            for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
            do {
                _ = try Activity.request(attributes: PartyActivityAttributes(partyID: party.id, partySize: party.plan.size.rawValue, targetMinutes: party.plan.minutes), content: content, pushType: nil)
            } catch {
                // Live Activities are an optional surface; the party remains usable in-app.
            }
        }
    }
}
