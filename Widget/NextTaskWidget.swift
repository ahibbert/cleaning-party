import SwiftUI
import WidgetKit

struct NextTaskEntry: TimelineEntry {
    var date: Date
    var snapshot: PartyWidgetSnapshot?
    var suggestion: WidgetSuggestion?
}

struct NextTaskProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextTaskEntry {
        let date = Date(), item = WidgetSuggestion(taskID: "preview", scope: "bite", title: "Clear a little space", minutes: 3)
        return NextTaskEntry(date: date, snapshot: PartyWidgetSnapshot(epoch: UUID(), createdAt: date, expiresAt: date.addingTimeInterval(PartyWidgetConstants.validity), preferences: WidgetPlanningPreferences(size: "small", minutes: 5, lightEffort: false), state: .ready, suggestions: [item]), suggestion: item)
    }
    func getSnapshot(in context: Context, completion: @escaping (NextTaskEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry(at: Date()))
    }
    private func entry(at date: Date) -> NextTaskEntry {
        guard let storage = WidgetSnapshotStorage.shared, let snapshot = storage.read(), snapshot.isFresh(at: date) else { return NextTaskEntry(date: date, snapshot: nil, suggestion: nil) }
        return NextTaskEntry(date: date, snapshot: snapshot, suggestion: storage.selected(in: snapshot))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NextTaskEntry>) -> Void) {
        let current = entry(at: Date())
        guard let snapshot = current.snapshot else {
            completion(Timeline(entries: [current], policy: .after(Date().addingTimeInterval(1800)))); return
        }
        // Even if reload is deferred, WidgetKit has an explicit nonactionable expiry entry.
        let expired = NextTaskEntry(date: snapshot.expiresAt, snapshot: nil, suggestion: nil)
        completion(Timeline(entries: [current, expired], policy: .after(snapshot.expiresAt)))
    }
}

struct NextTaskWidgetView: View {
    let entry: NextTaskEntry
    @Environment(\.widgetFamily) private var family
    private let ink = Color(red: 0.17, green: 0.22, blue: 0.19)
    private let coral = Color(red: 0.81, green: 0.29, blue: 0.22)
    private var isMedium: Bool { family == .systemMedium }
    private var isLarge: Bool { family == .systemLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("NEXT LITTLE THING", systemImage: "sparkles").font(.system(size: 10, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            if let snapshot = entry.snapshot, snapshot.state == .ready, let item = entry.suggestion, let url = snapshot.startURL(for: item) {
                if isLarge {
                    Spacer(minLength: 0)
                    HStack(alignment: .center, spacing: 18) {
                        PartyIcon(symbol: pictureSymbol(item), size: 92)
                        taskText(item)
                    }
                } else {
                    HStack(alignment: .center, spacing: isMedium ? 14 : 8) {
                        PartyIcon(symbol: pictureSymbol(item), size: isMedium ? 48 : 34)
                        taskText(item)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Link(destination: url) {
                        Label(isMedium || isLarge ? "Start tracking" : "Start", systemImage: "play.fill").font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(.white).background(coral, in: Capsule())
                    }.accessibilityLabel("Start tracking \(item.title), about \(item.minutes) minutes")
                    if snapshot.suggestions.count > 1 {
                        Button(intent: ChooseAnotherWidgetTask(epoch: snapshot.epoch, token: item.id)) {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 14, weight: .bold))
                                .foregroundStyle(coral).frame(width: 44, height: 44)
                                .background(Color(red: 1, green: 0.82, blue: 0.28), in: Circle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel("Choose another task")
                            .accessibilityHint("Changes the suggestion without starting a timer")
                    }
                }
            } else {
                Text(statusTitle).font(.headline).lineLimit(2)
                Text(statusDetail).font(.caption).foregroundStyle(ink.opacity(0.75)).lineLimit(isMedium ? 3 : 2).privacySensitive()
                Spacer(minLength: 0)
                Link(destination: PartyWidgetConstants.homeURL) {
                    Text(entry.snapshot?.state == .active ? "Return to party →" : "Open Cleaning Party →").font(.caption.bold())
                }.foregroundStyle(coral)
            }
        }
        .foregroundStyle(ink)
        .containerBackground(Color(red: 0.98, green: 0.96, blue: 0.90), for: .widget)
        .widgetURL(PartyWidgetConstants.homeURL)
    }
    private func pictureSymbol(_ item: WidgetSuggestion) -> String {
        guard let symbol = item.symbol, !symbol.isEmpty else { return "sparkles" }
        return symbol
    }
    private func taskText(_ item: WidgetSuggestion) -> some View {
        VStack(alignment: .leading, spacing: isLarge ? 8 : 2) {
            Text(item.title).font(isLarge ? .title2.bold() : .headline)
                .lineLimit(isLarge ? 3 : 2).minimumScaleFactor(0.8).invalidatableContent().privacySensitive()
            Text("About \(item.minutes) min").font(isLarge ? .body : .caption)
                .foregroundStyle(ink.opacity(0.75)).invalidatableContent()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var statusTitle: String {
        switch entry.snapshot?.state {
        case .active: entry.snapshot?.activePaused == true ? "Your party is paused" : "A party is in progress"
        case .blocked: "Household changes paused"
        case .empty: "No task fits just yet"
        default: "A little refresh?"
        }
    }
    private var statusDetail: String {
        switch entry.snapshot?.state {
        case .active: entry.snapshot?.activeTitle ?? "Your current timer is kept in the app."
        case .blocked: "Open the app to finish or recover your household connection."
        case .empty: "Try another duration or effort choice in the app."
        default: "Open the app for your latest next task."
        }
    }
}

struct CleaningPartyNextTaskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PartyWidgetConstants.kind, provider: NextTaskProvider()) { entry in NextTaskWidgetView(entry: entry) }
            .configurationDisplayName("Next little thing")
            .description("A next task, its estimated time, and a little nudge to begin.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

import ActivityKit

struct PartyLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PartyActivityAttributes.self) { context in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cleaning Party").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Text(context.state.stepTitle).font(.headline).lineLimit(2)
                    Text("Step \(context.state.stepNumber) of \(context.state.totalSteps)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                timer(context.state)
                Button(intent: FinishPartyLiveActivityIntent()) {
                    Text("Finish here").font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 8)
                }.buttonStyle(.borderedProminent).tint(Color(red: 0.81, green: 0.29, blue: 0.22))
            }.padding().activityBackgroundTint(Color(red: 0.98, green: 0.96, blue: 0.90)).activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "sparkles").foregroundStyle(.orange) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.stepTitle).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.trailing) { timer(context.state) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack { Text("Step \(context.state.stepNumber) of \(context.state.totalSteps)"); Spacer(); Button(intent: FinishPartyLiveActivityIntent()) { Label("Finish here", systemImage: "checkmark") } }
                }
            } compactLeading: {
                Image(systemName: "sparkles")
            } compactTrailing: {
                timer(context.state)
            } minimal: {
                Image(systemName: "sparkles")
            }
        }
    }

    @ViewBuilder private func timer(_ state: PartyActivityAttributes.ContentState) -> some View {
        if state.paused {
            Text("Paused").font(.caption.monospacedDigit())
        } else {
            Text(timerInterval: Date.now...state.endDate, countsDown: true).font(.caption.monospacedDigit()).monospacedDigit()
        }
    }
}

@main
struct CleaningPartyWidgetBundle: WidgetBundle {
    var body: some Widget {
        CleaningPartyNextTaskWidget()
        PartyLiveActivityWidget()
        StartPartyControlWidget()
    }
}

struct StartPartyControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.aydinsareffhibbert.cleaningparty.start") {
            ControlWidgetButton(action: StartPartyIntent()) {
                Label("Start a party", systemImage: "sparkles")
            }
        }
        .displayName("Start a party")
        .description("Begin a small Cleaning Party session.")
    }
}
