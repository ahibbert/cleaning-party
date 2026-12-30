import SwiftUI
import CloudKit

@main
struct CleaningPartyApp: App {
    @UIApplicationDelegateAdaptor(PartyAppDelegate.self) private var delegate
    @StateObject private var store: PartyStore
    @StateObject private var cloud: CloudSync
    @StateObject private var watchBridge: WatchCompanionBridge
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("cleaning-party-release-welcomed-v3") private var welcomed = false
    @AppStorage(PartyLocalKeys.size) private var widgetSize = PartySize.small.rawValue
    @AppStorage(PartyLocalKeys.minutes) private var widgetMinutes = 5
    @AppStorage(PartyLocalKeys.effort) private var widgetLightEffort = false
    private let testing: Bool
    init() {
        testing = ProcessInfo.processInfo.arguments.contains("-ui-testing")
        let url = testing ? URL.applicationSupportDirectory.appending(path: "CleaningPartyUITests/household.json") : nil
        if testing, ProcessInfo.processInfo.arguments.contains("-ui-testing-reset"), let url { try? FileManager.default.removeItem(at: url) }
        if testing, ProcessInfo.processInfo.arguments.contains("-ui-testing-reset") {
            for key in [PartyLocalKeys.size, PartyLocalKeys.minutes, PartyLocalKeys.effort, PartyLocalKeys.clock, PartyLocalKeys.quietRewards, PartyLocalKeys.reduceMotion, PartyLocalKeys.reminderSound, "cleaning-party-release-welcomed-v3", "party.local.reminderOptInAnchor", "cleaningParty.groupMemberName"] { UserDefaults.standard.removeObject(forKey: key) }
        }
        let connection = testing ? CloudSync(storageRoot: URL.applicationSupportDirectory.appending(path: "CleaningPartyUITests"), testing: true) : CloudSync()
        _cloud = StateObject(wrappedValue: connection)
        let partyStore = PartyStore(fileURL: url)
        #if DEBUG
        if testing, ProcessInfo.processInfo.arguments.contains("-ui-testing-group-invite"),
           var run = try? partyStore.groupProposal(.start(groupID: TaskGroupTemplate.weeklyID), name: "Sam") {
            let partner = GroupMember(id: "fixture-partner", name: "Sam")
            run.starter = partner
            run.members = [partner]
            _ = partyStore.commitGroup(run, quick: nil, reward: nil)
        }
        #endif
        let companion = WatchCompanionBridge()
        partyStore.lifecycleMutationBlocked = !testing && connection.requiresMutationFence(for: partyStore)
        partyStore.widgetPublishingEnabled = !testing
        partyStore.onWatchStateChange = { [weak companion] in companion?.publishLatestSnapshot() }
        partyStore.refreshWidgetSnapshot()
        _store = StateObject(wrappedValue: partyStore)
        _watchBridge = StateObject(wrappedValue: companion)
    }
    var body: some Scene {
        WindowGroup {
            PartyRootView().environmentObject(store).environmentObject(cloud).tint(PartyTheme.coral)
                .environment(\.partyReducedMotionForTesting, testing && ProcessInfo.processInfo.arguments.contains("-ui-testing-reduce-motion"))
                .task {
                    if !testing {
                        cloud.bind(store)
                        watchBridge.activate(with: store)
                    }
                }
                .onOpenURL { url in
                    guard !testing, WidgetRoute(url: url) != nil else { return }
                    if cloud.requiresMutationFence(for: store) { store.lifecycleMutationBlocked = true }
                    _ = store.handleWidgetURL(url)
                    NotificationCenter.default.post(name: Notification.Name("CleaningPartyOpenHome"), object: nil)
                }
                .onChange(of: widgetSize) { _, _ in store.refreshWidgetSnapshot() }
                .onChange(of: widgetMinutes) { _, _ in store.refreshWidgetSnapshot() }
                .onChange(of: widgetLightEffort) { _, _ in store.refreshWidgetSnapshot() }
                .sheet(isPresented: Binding(get: { !welcomed && (!testing || ProcessInfo.processInfo.arguments.contains("-ui-testing-onboarding")) }, set: { if !$0 { welcomed = true } })) {
                    PartyWelcomeView { welcomed = true }
                    .environmentObject(store)
                    .environmentObject(cloud)
                }
                .task(id: scenePhase) {
                    guard !testing, scenePhase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: GroupState.pollInterval) } catch { return }
                        guard !Task.isCancelled else { return }
                        await cloud.refreshGroupParties()
                    }
                }
                .task(id: scenePhase) {
                    guard !testing, scenePhase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(30)) } catch { return }
                        guard !Task.isCancelled else { return }
                        await cloud.refresh()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    store.refreshWidgetSnapshot()
                    if phase == .active, !testing {
                        watchBridge.publishLatestSnapshot()
                        Task { await cloud.refresh() }
                        consumePendingPartyIntent()
                    }
                }
                .task { if !testing { await PartyLiveActivityBridge.reconcile(store.active) } }
                .onChange(of: store.active) { _, active in
                    guard !testing else { return }
                    Task { await PartyLiveActivityBridge.reconcile(active) }
                }
                .task(id: scenePhase) {
                    guard !testing, scenePhase == .active else { return }
                    while !Task.isCancelled {
                        consumePendingPartyIntent()
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .cleaningPartyInvitation)) { notification in
                    if !testing, let metadata = notification.object as? CKShare.Metadata { cloud.pendingInvitation = metadata }
                }
                .safeAreaInset(edge: .top) {
                    if welcomed && cloud.pendingInvitation != nil {
                        Button("Open household invitation", systemImage: "person.2.fill") {
                            NotificationCenter.default.post(name: Notification.Name("CleaningPartyOpenSettings"), object: nil)
                        }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44).background(PartyTheme.cream)
                    }
                }
        }
    }

    @MainActor private func consumePendingPartyIntent() {
        guard let defaults = UserDefaults(suiteName: "group.com.aydinsareffhibbert.cleaningparty") else { return }
        if defaults.bool(forKey: "party.intent.pendingFinish.v1") {
            defaults.removeObject(forKey: "party.intent.pendingFinish.v1")
            store.finish()
        }
        guard let requested = defaults.object(forKey: "party.intent.pendingStartMinutes.v1") as? Int else { return }
        defaults.removeObject(forKey: "party.intent.pendingStartMinutes.v1")
        guard store.canStartParty else { return }
        let choices = PartySize.allCases.flatMap { size in size.minutes.filter { $0 <= requested }.map { (size, $0) } }
            .sorted { $0.1 > $1.1 }
        for (size, minutes) in choices {
            let items = store.candidates(size: size, minutes: minutes)
            guard !items.isEmpty else { continue }
            var selected: [PartyItem] = []
            var budget = minutes
            for item in items where item.estimateMinutes <= budget {
                selected.append(item)
                budget -= item.estimateMinutes
            }
            guard !selected.isEmpty else { continue }
            store.start(PartyPlan(size: size, minutes: minutes, items: selected))
            if store.active != nil { return }
        }
        _ = store.startSmallestThing()
    }
}
