import SwiftUI

private enum WatchPalette {
    static let background = Color(red: 0.10, green: 0.07, blue: 0.06)
    static let cream = Color(red: 1, green: 0.97, blue: 0.89)
    static let muted = Color(red: 0.80, green: 0.75, blue: 0.70)
    static let coral = Color(red: 1, green: 0.65, blue: 0.59)
}

private struct WatchScreenLayout: ViewModifier {
    func body(content: Content) -> some View {
        ZStack {
            WatchPalette.background.ignoresSafeArea()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(WatchPalette.cream)
        .tint(WatchPalette.coral)
    }
}

struct WatchPartyHomeView: View {
    @EnvironmentObject private var store: WatchCompanionStore
    @State private var showingDetails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let summary = store.summary {
                    finished(summary)
                } else if let snapshot = store.snapshot {
                    statusBanner(snapshot)
                    switch snapshot.state {
                    case .ready: ready(snapshot)
                    case .active, .paused: active(snapshot)
                    case .empty: recovery("No party ready", detail: snapshot.statusMessage ?? "Open Cleaning Party on your iPhone to make a plan.")
                    case .blocked: recovery("Party unavailable", detail: snapshot.statusMessage ?? "Check the iPhone before continuing.")
                    case .unsupported: recovery("Update required", detail: snapshot.statusMessage ?? "Update Cleaning Party on both devices.")
                    }
                } else {
                    recovery("Connect your iPhone", detail: "Open Cleaning Party on your iPhone to load the latest plan.")
                }
                if let status = store.statusText {
                    Text(status).font(.footnote).foregroundStyle(WatchPalette.muted).accessibilityLabel(status)
                }
                if store.isSending { ProgressView("Sending…") }
                if store.pendingCommand != nil {
                    Button("Check save status") { store.retryPendingCommand() }.buttonStyle(.bordered)
                } else if !store.phoneReachable {
                    Text("Changes need a reachable iPhone.").font(.caption).foregroundStyle(WatchPalette.muted)
                }
                Button("Refresh from iPhone") { store.refresh() }.font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .modifier(WatchScreenLayout())
        .navigationTitle("Cleaning Party")
        .sheet(isPresented: $showingDetails) {
            if let snapshot = store.snapshot, let task = (snapshot.state == .active || snapshot.state == .paused) ? snapshot.activeItem : snapshot.suggestion {
                TaskDetailView(task: task)
            }
        }
    }

    private func statusBanner(_ snapshot: WatchPartySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if store.isStale { Label("Last update expired", systemImage: "clock") }
            if !store.phoneReachable { Label("iPhone not reachable", systemImage: "iphone.slash") }
            if let note = snapshot.statusMessage { Text(note).font(.caption) }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(WatchPalette.coral)
        .accessibilityElement(children: .combine)
    }

    private func ready(_ snapshot: WatchPartySnapshot) -> some View {
        let task = snapshot.suggestion
        return VStack(alignment: .leading, spacing: 10) {
            Text(snapshot.isMix ? "First of \(snapshot.lineup.count) tasks" : "Ready").font(.headline)
            if let task {
                HStack(alignment: .center, spacing: 9) {
                    PartyIcon(symbol: task.symbol, index: artIndex(task.taskID), size: 42)
                    Text(task.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                Text("\(task.scope == "bite" ? "Small piece" : "Whole job") · about \(task.estimateMinutes) min")
                    .font(.caption).foregroundStyle(WatchPalette.muted)
                if !task.firstAction.isEmpty { Text(task.firstAction).font(.subheadline) }
                Button("Task details") { showingDetails = true }.font(.footnote)
            } else { Text("No task selected yet.").font(.body) }
            if let minutes = snapshot.partyMinutes { Text("Party time: \(minutes) minutes").font(.caption) }
            if snapshot.allowedActions.contains(.chooseNext) {
                Button("Swap task") { store.submit(.chooseNext, planToken: snapshot.planToken) }
                    .buttonStyle(.bordered)
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
                    .accessibilityLabel("Swap to another suggested task")
            }
            if snapshot.allowedActions.contains(.start) {
                prominentButton("Let’s party") { store.submit(.start, planToken: snapshot.planToken) }
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
                    .accessibilityHint("Starts this displayed plan on your iPhone")
            }
        }
    }

    private func active(_ snapshot: WatchPartySnapshot) -> some View {
        let task = snapshot.activeItem
        return VStack(alignment: .leading, spacing: 9) {
            Text(snapshot.state == .paused ? "Paused" : "Party in progress").font(.headline)
                .accessibilityLabel(snapshot.state == .paused ? "Party paused" : "Party in progress")
            if let partyID = snapshot.activePartyID, store.taskCompletionPartyID == partyID {
                Label("Task done · reward at party end", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WatchPalette.coral)
            }
            if let index = snapshot.activeItemIndex, let count = snapshot.activeItemCount, count > 1 {
                Text("Task \(index) of \(count)").font(.caption).foregroundStyle(WatchPalette.muted)
            }
            if let task {
                HStack(alignment: .center, spacing: 9) {
                    PartyIcon(symbol: task.symbol, index: artIndex(task.taskID), size: 42)
                    Text(task.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsed = snapshot.displayedElapsedSeconds(at: context.date) ?? 0
                    let remaining = (snapshot.targetSeconds ?? 0) - elapsed
                    Text(remaining > 0 ? "\(clock(ceil(remaining))) left" : "+\(clock(-remaining)) overtime")
                        .font(.title3.monospacedDigit().weight(.semibold))
                    if remaining <= 0 && snapshot.allowedActions.contains(.keepGoing) {
                        Button("Keep going") { store.submit(.keepGoing) }
                            .buttonStyle(.bordered)
                            .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
                    }
                }
                Button("Task details") { showingDetails = true }.font(.footnote)
            }
            if snapshot.state == .paused, snapshot.allowedActions.contains(.resume) {
                prominentButton("Resume") { store.submit(.resume) }
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
            } else if snapshot.state == .active, snapshot.allowedActions.contains(.pause) {
                prominentButton("Pause") { store.submit(.pause) }
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
            }
            if snapshot.allowedActions.contains(.completeCurrent) {
                Button(task?.scope == "bite" ? "Small piece done" : "Whole job done") { store.submit(.completeCurrent) }
                    .buttonStyle(.bordered)
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
            }
            if snapshot.allowedActions.contains(.finishHere) {
                Button("Finish here") { store.submit(.finishHere) }.buttonStyle(.bordered)
                    .disabled(store.isSending || !store.phoneReachable || store.pendingCommand != nil)
            }
        }
    }

    private func finished(_ summary: WatchPartySummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Party saved", systemImage: "sparkles").font(.headline).foregroundStyle(WatchPalette.coral)
            Text("\(clock(summary.elapsedSeconds)) spent cleaning").font(.title3)
            if summary.completedTasks > 0 {
                Text("\(summary.completedTasks) \(summary.completedTasks == 1 ? "task done" : "tasks done")")
            }
            if let sticker = summary.sticker {
                VStack(spacing: 4) {
                    if let artwork = store.stickerArtwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 76, height: 76)
                            .accessibilityHidden(true)
                    }
                    Text("New sticker")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WatchPalette.coral)
                    Text(sticker.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            } else if summary.savedRewardEnvelope == true {
                Label("Sticker envelope saved in Collections", systemImage: "envelope.fill")
                    .font(.caption)
                    .foregroundStyle(WatchPalette.muted)
            }
            prominentButton("Done") { store.dismissSummary() }
        }
    }

    private func prominentButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(WatchPalette.background)
        }
        .buttonStyle(.borderedProminent)
        .tint(WatchPalette.coral)
    }

    private func clock(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func recovery(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(WatchPalette.coral)
            Text(detail).font(.body).fixedSize(horizontal: false, vertical: true)
            if store.pendingCommand != nil { Text("Change awaiting confirmation").font(.caption.weight(.semibold)) }
        }.accessibilityElement(children: .contain)
    }

    private func artIndex(_ taskID: String) -> Int {
        taskID.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 3 }
    }
}

private struct TaskDetailView: View {
    let task: WatchTaskCard
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    PartyIcon(symbol: task.symbol, index: task.taskID.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 3 }, size: 48)
                    Text(task.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                Text("Start with").font(.caption.weight(.bold))
                Text(task.firstAction).fixedSize(horizontal: false, vertical: true)
                Text("Stop when").font(.caption.weight(.bold))
                Text(task.stoppingPoint).fixedSize(horizontal: false, vertical: true)
                ForEach(Array((task.steps ?? []).enumerated()), id: \.offset) { _, step in
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .modifier(WatchScreenLayout())
        .navigationTitle("Task steps")
    }
}
