import SwiftUI
import WidgetKit

private let watchRoute = URL(string: "cleaningparty-watch://party")!

private struct PartyEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchPartySnapshot?
}

private struct PartyProvider: TimelineProvider {
    func placeholder(in context: Context) -> PartyEntry { PartyEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (PartyEntry) -> Void) {
        completion(PartyEntry(date: .now, snapshot: WatchSnapshotStorage.loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PartyEntry>) -> Void) {
        let now = Date()
        let snapshot = WatchSnapshotStorage.loadSnapshot()
        var entries = [PartyEntry(date: now, snapshot: snapshot)]
        if let expiry = snapshot?.expiresAt, expiry > now {
            entries.append(PartyEntry(date: expiry, snapshot: snapshot))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(60 * 30))))
    }
}

private struct PartyComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PartyEntry

    private var task: WatchTaskCard? {
        guard let snapshot = entry.snapshot, snapshot.isFresh(at: entry.date),
              snapshot.state == .ready || snapshot.state == .active || snapshot.state == .paused else { return nil }
        return (snapshot.state == .active || snapshot.state == .paused) ? snapshot.activeItem : snapshot.suggestion
    }

    private var status: String {
        guard let snapshot = entry.snapshot else { return "Open app" }
        guard snapshot.isFresh(at: entry.date) else { return "Open app to refresh" }
        switch snapshot.state {
        case .ready: return "Ready"
        case .active: return "Party in progress"
        case .paused: return "Paused"
        case .empty: return "No party ready"
        case .blocked: return "Unavailable"
        case .unsupported: return "Update required"
        }
    }

    var body: some View {
        Group {
            if family == .accessoryCircular {
                VStack(spacing: 2) {
                    Image(systemName: "house.fill").font(.title3)
                    Text(task == nil ? "PARTY" : entry.snapshot?.state == .active ? "GO" : entry.snapshot?.state == .paused ? "PAUSE" : "PARTY")
                        .font(.system(.caption2, design: .rounded, weight: .bold))
                }
                .accessibilityLabel(status)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(status).font(.caption2.weight(.semibold))
                    HStack(spacing: 6) {
                        if let task {
                            PartyIcon(symbol: task.symbol,
                                      index: task.taskID.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 3 },
                                      size: 25)
                        }
                        Text(task?.title ?? "Cleaning Party").font(.headline).lineLimit(2)
                    }
                    if let task, entry.snapshot?.state == .ready { Text("About \(task.estimateMinutes) min").font(.caption2) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(status). \(task?.title ?? "Open Cleaning Party")")
                .privacySensitive(task != nil)
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(watchRoute)
    }
}

@main
struct CleaningPartyWatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CleaningPartyWatchComplication", provider: PartyProvider()) { entry in
            PartyComplicationView(entry: entry)
        }
        .configurationDisplayName("Cleaning Party")
        .description("See your current or suggested cleaning task.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}
