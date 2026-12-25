import Foundation
#if os(iOS)
import WidgetKit
#endif

@MainActor
extension PartyStore {
    // Match PartyLocalKeys without importing SwiftUI into the core test target.
    private func widgetPreferences(defaults: UserDefaults) -> WidgetPlanningPreferences {
        let size = PartySize(rawValue: defaults.string(forKey: "party.local.lastSize") ?? "small") ?? .small
        let savedMinutes = defaults.object(forKey: "party.local.lastMinutes") as? Int ?? size.defaultMinutes
        return WidgetPlanningPreferences(size: size.rawValue, minutes: size.minutes.contains(savedMinutes) ? savedMinutes : size.defaultMinutes, lightEffort: defaults.bool(forKey: "party.local.effort"))
    }

    /// Called after durable changes, fence changes, preference changes and app activation.
    func refreshWidgetSnapshot() {
        guard widgetPublishingEnabled, let storage = WidgetSnapshotStorage.shared else { return }
        do {
            if try publishWidgetSnapshot(to: storage, defaults: .standard, at: Date()) {
                #if os(iOS)
                WidgetCenter.shared.reloadTimelines(ofKind: PartyWidgetConstants.kind)
                #endif
            }
        } catch {
            // Widget failure must never roll back a household save. Existing widget
            // data expires; starts always revalidate against the live app store.
        }
    }

    @discardableResult
    func publishWidgetSnapshot(to storage: WidgetSnapshotStorage, defaults: UserDefaults, at date: Date) throws -> Bool {
        let preferences = widgetPreferences(defaults: defaults)
        let state: PartyWidgetSnapshot.State = widgetMutationsBlocked ? .blocked : active != nil ? .active : .ready
        let items = state == .ready ? candidates(size: PartySize(rawValue: preferences.size) ?? .small, minutes: preferences.minutes, effort: preferences.lightEffort ? .lightPhysical : nil).prefix(40).map {
            WidgetSuggestion(taskID: $0.taskID, scope: $0.scope.rawValue, title: String($0.title.prefix(120)), minutes: $0.estimateMinutes, symbol: $0.symbol.utf8.count <= 128 ? $0.symbol : nil)
        } : []
        let previous = storage.read()
        let preserveTokens = previous?.epoch == widgetActionEpoch && previous?.preferences == preferences && previous?.isFresh(at: date) == true
        // Keep tokens on equivalent republishes (especially launch before onOpenURL).
        let suggestions = items.map { item in
            var refreshed = item
            if preserveTokens, let old = previous?.suggestions.first(where: { $0.taskID == item.taskID && $0.scope == item.scope && $0.title == item.title && $0.minutes == item.minutes }) {
                refreshed.id = old.id
            }
            return refreshed
        }
        let createdAt = preserveTokens ? previous!.createdAt : date
        let expiresAt = preserveTokens ? previous!.expiresAt : date.addingTimeInterval(PartyWidgetConstants.validity)
        var snapshot = PartyWidgetSnapshot(epoch: widgetActionEpoch, createdAt: createdAt, expiresAt: expiresAt, preferences: preferences, state: state == .ready && suggestions.isEmpty ? .empty : state, suggestions: suggestions, activeTitle: active?.currentItem.map { String($0.title.prefix(120)) }, activePaused: active?.paused ?? false)
        if let previous, previous.epoch == snapshot.epoch, previous.preferences == snapshot.preferences,
           previous.state == snapshot.state, previous.suggestions == snapshot.suggestions,
           previous.activeTitle == snapshot.activeTitle, previous.activePaused == snapshot.activePaused,
           previous.isFresh(at: date) { return false }
        // Preference changes must revoke old selection and tokens even without a store save.
        if previous?.preferences != preferences { snapshot.suggestions = items }
        try storage.write(snapshot)
        return true
    }

    /// Only the foreground app calls this. Untrusted URLs contain no task ID,
    /// duration, household identity or command beyond the allowlisted route.
    @discardableResult
    func handleWidgetURL(_ url: URL, storage: WidgetSnapshotStorage? = .shared, defaults: UserDefaults = .standard, at date: Date = Date()) -> Bool {
        guard let route = WidgetRoute(url: url) else { return false }
        if case .home = route { return true }
        // An already-running party is preserved and shown, regardless of old links.
        if active != nil { return true }
        guard case let .start(epoch, token) = route, !widgetMutationsBlocked,
              epoch == widgetActionEpoch, let storage, let snapshot = storage.read(), snapshot.epoch == epoch,
              snapshot.isFresh(at: date), snapshot.state == .ready,
              snapshot.preferences == widgetPreferences(defaults: defaults),
              let selected = storage.selected(in: snapshot), selected.id == token,
              let size = PartySize(rawValue: snapshot.preferences.size),
              let item = candidates(size: size, minutes: snapshot.preferences.minutes, effort: snapshot.preferences.lightEffort ? .lightPhysical : nil).first(where: {
                  $0.taskID == selected.taskID && $0.scope.rawValue == selected.scope && $0.estimateMinutes == selected.minutes && String($0.title.prefix(120)) == selected.title
              }) else { refreshWidgetSnapshot(); return false }
        start(PartyPlan(size: size, minutes: snapshot.preferences.minutes, items: [item]))
        return active != nil
    }
}
