import SwiftUI

struct TaskListView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @AppStorage(PartyLocalKeys.effort) private var lightEffort = false
    @State private var editing: HouseholdTask?
    @State private var quickUndoID: UUID?
    @State private var showingActiveParty = false
    private var filtered: [HouseholdTask] { store.visibleTasks.filter { (!lightEffort || $0.effort == .lightPhysical || $0.effort == .unknown) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PartyHeading(eyebrow: "Your home, your rhythm", title: "The task\nlist.", subtitle: "All the things, in a thoughtful order. Tap a task to make it yours.")
                NavigationLink { TaskGroupsView() } label: {
                    Label("Task groups · start a shared checklist", systemImage: "person.2.fill")
                        .font(.headline).foregroundStyle(PartyTheme.ink).frame(maxWidth: .infinity, minHeight: 48).partyCard()
                }.buttonStyle(.plain).accessibilityIdentifier("openTaskGroups")
                if !store.openIdeas.isEmpty {
                    Text("Noted for later").font(.title3.bold())
                    ForEach(store.openIdeas) { idea in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(idea.title).font(.headline)
                            HStack(spacing: 16) {
                                Button("Convert") { _ = store.convertIdea(id: idea.id) }.accessibilityIdentifier("convertIdea-\(idea.id.uuidString)")
                                Button("Edit and convert") {
                                    if let taskID = store.convertIdea(id: idea.id), let converted = store.tasks.first(where: { $0.id == taskID }) { editing = converted }
                                }
                                Button("Dismiss", role: .destructive) { store.dismissIdea(id: idea.id) }
                            }.font(.subheadline)
                        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
                    }
                }
                Toggle("Light physical effort", isOn: $lightEffort).accessibilityIdentifier("taskEffortFilter")
                if lightEffort && filtered.isEmpty { Button("Show all effort levels") { lightEffort = false }.frame(minHeight: 44) }
                ForEach([TaskReadiness.ready, .upcoming, .fresh, .whenever], id: \.self) { state in
                    let tasks = filtered.filter { store.schedule($0).state == state }
                    if !tasks.isEmpty {
                        Text(state.title).font(.title3.bold())
                        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                            taskCardLayout {
                              Button { editing = task } label: {
                                taskContentLayout {
                                    PartyIcon(symbol: task.symbol, index: index)
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(task.name).font(.headline)
                                        Text("\(task.priority.title) priority · \(task.frequencyDays.map { PartyLogic.rhythmTitle($0) } ?? "No repeat set") · about \(store.estimate(task)) min").font(.caption).foregroundStyle(.secondary)
                                        Text("Effort: \(task.effort.title)").font(.caption)
                                        if !task.tags.isEmpty { Text(task.tags.joined(separator: " · ")).font(.caption) }
                                        let schedule = store.schedule(task)
                                        Text("Last full done: \(schedule.lastCompletedAt.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Not yet")").font(.caption).foregroundStyle(.secondary)
                                        Text("Next suggested: \(schedule.nextSuggestedAt.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Not set")").font(.caption).foregroundStyle(.secondary)
                                        let whole = store.statistics(task, scope: .full)
                                        if let average = whole.averageSeconds {
                                            Label("Household average: \(PartyLogic.clock(average)) · \(whole.count) completed", systemImage: "stopwatch")
                                                .font(.subheadline.weight(.semibold)).foregroundStyle(PartyTheme.ink)
                                        } else {
                                            Text("No whole-job timing yet").font(.caption).foregroundStyle(.secondary)
                                        }
                                        let piece = store.statistics(task, scope: .bite)
                                        if let average = piece.averageSeconds {
                                            Text("Small piece average: \(PartyLogic.clock(average)) · \(piece.count) completed").font(.caption).foregroundStyle(.secondary)
                                        } else if store.statistics(task, scope: .bite).count > 0 {
                                            Text("Small piece timing is not available for the current estimate").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    if !dynamicTypeSize.isAccessibilitySize {
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                    }
                                }.foregroundStyle(PartyTheme.ink)
                              }.buttonStyle(.plain).accessibilityIdentifier("task-\(task.id)")
                              quickTick(task)
                            }.partyCard()
                        }
                    }
                }
                if filtered.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("No tasks yet", systemImage: "checklist", description: Text("Tap + to add your first task."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                NavigationLink("Your party history →") { PartyHistoryView() }.font(.headline)
            }.partyPage()
        }.background(PartyTheme.cream).navigationTitle("Tasks").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Find a task")
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add task", systemImage: "plus") { editing = HouseholdTask() }.accessibilityIdentifier("addTask") } }
            .sheet(item: $editing) { task in NavigationStack { TaskEditorView(task: task) } }
            .sheet(isPresented: $showingActiveParty) { NavigationStack { ActivePartyView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showingActiveParty = false } } } } }
            .safeAreaInset(edge: .bottom) {
                if let id = quickUndoID {
                    toastLayout { Label("Done", systemImage: "checkmark.circle.fill").bold(); if !dynamicTypeSize.isAccessibilitySize { Spacer() }; Button("Undo") { store.undoQuickCompletion(id: id); if store.notice == nil { quickUndoID = nil } }.bold().accessibilityIdentifier("undoQuickToast") }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding().background(PartyTheme.mint, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal)
                        // Keep Undo independently accessible; a container identifier propagates to its children.
                        .accessibilityElement(children: .contain)
                }
            }
            .task(id: quickUndoID) {
                guard let id = quickUndoID else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, quickUndoID == id { quickUndoID = nil }
            }
    }
    private var taskCardLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
    }
    private var taskContentLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 18))
    }
    private var toastLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
    }
    private func quickTick(_ task: HouseholdTask) -> some View {
        let schedule = store.schedule(task)
        let inParty = store.active.map { party in party.plan.items.contains { $0.taskID == task.id } } ?? false
        return Button {
            if inParty { showingActiveParty = true }
            else if store.markQuickCompletion(taskID: task.id) {
                quickUndoID = store.effectiveQuickCompletions.filter { $0.taskID == task.id }.max { $0.completedAt < $1.completedAt }?.id
            }
        } label: {
            Image(systemName: inParty ? "timer" : schedule.state == .fresh ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(schedule.state == .fresh ? PartyTheme.mint : PartyTheme.coral).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!inParty && (!store.canQuickComplete(taskID: task.id) || schedule.state == .fresh))
            .accessibilityLabel(inParty ? "Continue \(task.name) in your active party" : schedule.state == .fresh ? "\(task.name), done for now" : "Mark \(task.name) complete without timing")
            .accessibilityIdentifier("quickComplete-\(task.id)")
    }
}

struct TaskEditorView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dismiss) private var dismiss
    @State var task: HouseholdTask
    @State private var deleteConfirmation = false
    @State private var personalFull = false
    @State private var personalBite = false
    @State private var fullMinutes = 10
    @State private var biteMinutes = 3
    @State private var attemptedSave = false
    @State private var quickUndoID: UUID?
    @State private var pauseDate = Date().addingTimeInterval(7 * 86400)
    private let symbols = ["sparkles", "table.furniture.fill", "sofa.fill", "fork.knife", "refrigerator.fill", "basket.fill", "teddybear.fill", "trash.fill", "house.fill", "sun.max.fill", "washer.fill"]
    private var isExisting: Bool { store.tasks.contains { $0.id == task.id } }
    var body: some View {
        Form {
            Section("Make it yours") {
                TextField("Task name", text: $task.name).accessibilityIdentifier("taskName")
                Picker("Priority", selection: $task.priority) { Text("Not set").tag(TaskPriority.unset); Text("Low").tag(TaskPriority.low); Text("Medium").tag(TaskPriority.normal); Text("High").tag(TaskPriority.high) }
                Toggle("Repeat regularly", isOn: Binding(get: { task.frequencyDays != nil }, set: { task.frequencyDays = $0 ? 7 : nil }))
                if let days = task.frequencyDays {
                    Picker("Rhythm", selection: Binding(get: { task.frequencyDays ?? 7 }, set: { task.frequencyDays = $0 })) {
                        ForEach(Array(Set([1, 2, 3, 7, 14, 30, 90, days])).sorted(), id: \.self) { Text(PartyLogic.rhythmTitle($0)).tag($0) }
                    }.accessibilityIdentifier("taskRhythm")
                    Text("These are gentle rhythms, not deadlines. A suggestion appears when the time has passed — nothing is ever overdue here.").font(.caption)
                }
                Picker("Party icon", selection: $task.symbol) { ForEach(symbols, id: \.self) { symbol in Label(Self.symbolTitle(symbol), systemImage: symbol).tag(symbol) } }
            }
            Section {
                Stepper("Whole job: \(task.estimateMinutes) min", value: $task.estimateMinutes, in: 1...240).onChange(of: task.estimateMinutes) { _, _ in task.editedEstimate = true }
                Stepper("Small piece: \(task.biteEstimateMinutes) min", value: $task.biteEstimateMinutes, in: 1...5).onChange(of: task.biteEstimateMinutes) { _, _ in task.editedBiteEstimate = true }
                TextField("Small piece title", text: $task.smallTitle, axis: .vertical)
            } header: { Text("Party-sized pieces") } footer: { Text("A whole job and a small piece have separate completion averages. Three matching completions can inform an estimate; your edited estimate takes precedence.") }
            Section("A clear first action and finish line") {
                TextField("Whole job first action", text: $task.firstAction, axis: .vertical)
                TextField("Whole job stopping point", text: $task.stoppingPoint, axis: .vertical)
                TextField("Small piece first action", text: $task.biteFirstAction, axis: .vertical)
                TextField("Small piece stopping point", text: $task.biteStoppingPoint, axis: .vertical)
                Text("Use a physical first step and a visible finish line. Leaving guidance empty uses your existing steps.").font(.caption)
                Picker("Effort", selection: $task.effort) { ForEach(TaskEffort.allCases, id: \.self) { Text($0.title).tag($0) } }
                TextField("Optional tags, separated by commas", text: Binding(get: { task.tags.joined(separator: ", ") }, set: { task.tags = $0.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }))
            }
            Section("Planning on this device") {
                Toggle("Use my whole-job planning time", isOn: $personalFull)
                if personalFull { Stepper("Whole job: \(fullMinutes) min", value: $fullMinutes, in: 1...240) }
                Toggle("Use my small-piece planning time", isOn: $personalBite)
                if personalBite { Stepper("Small piece: \(biteMinutes) min", value: $biteMinutes, in: 1...5) }
                Text("Saved with this task on this device. Household observations stay visible and unchanged. Turn off to use the shared estimate again.").font(.caption)
            }
            Section("Whole job steps · one per line") { TextEditor(text: Binding(get: { task.steps.joined(separator: "\n") }, set: { task.steps = $0.components(separatedBy: "\n") })).frame(minHeight: 140).accessibilityLabel("Whole job steps") }
            Section("Small piece steps · one per line") { TextEditor(text: Binding(get: { task.smallSteps.joined(separator: "\n") }, set: { task.smallSteps = $0.components(separatedBy: "\n") })).frame(minHeight: 100).accessibilityLabel("Small piece steps") }
            if isExisting {
                Section("Already done it?") {
                    if let id = quickUndoID {
                        HStack { Label("Done · not timed", systemImage: "checkmark.circle.fill"); Spacer(); Button("Undo") { store.undoQuickCompletion(id: id); if store.notice == nil { quickUndoID = nil } } }
                    } else {
                        Button("Complete again · without timing") {
                            if store.markQuickCompletion(taskID: task.id, allowRepeat: true) { quickUndoID = store.effectiveQuickCompletions.filter { $0.taskID == task.id }.max { $0.completedAt < $1.completedAt }?.id }
                        }.disabled(store.active.map { $0.plan.items.contains { $0.taskID == task.id } } ?? false).accessibilityIdentifier("completeAgain")
                    }
                }
                if task.frequencyDays != nil {
                    Section("This cycle") {
                        if let skip = store.activeCycleSkip(for: task.id) {
                            Text(store.suggestionReason(task)).font(.subheadline)
                            Button("Undo pause") { store.undoCycleSkip(id: skip.id) }.accessibilityIdentifier("undoCycleSkip")
                        } else {
                            Button("Not this cycle") { store.skipCycle(taskID: task.id) }.accessibilityIdentifier("skipCycle")
                            DatePicker("Pause until", selection: $pauseDate, displayedComponents: .date)
                            Button("Pause this one") { store.pauseTask(taskID: task.id, until: pauseDate) }.accessibilityIdentifier("pauseTask")
                        }
                    }
                }
                Section("Household timing") {
                    TimingStatView(title: "Whole job", stats: store.statistics(task, scope: .full))
                    TimingStatView(title: "Small piece", stats: store.statistics(task, scope: .bite))
                    NavigationLink("Task history") { PartyHistoryView(taskID: task.id) }
                }
                Section { Button("Delete task", role: .destructive) { deleteConfirmation = true } }
            }
            if attemptedSave, let notice = store.notice { Section { Text(notice).foregroundStyle(PartyTheme.coralText) } }
        }.scrollContentBackground(.hidden).background(PartyTheme.cream)
            .navigationTitle(isExisting ? "Edit task" : "New task").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        task.steps = task.steps.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        task.smallSteps = task.smallSteps.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        attemptedSave = true; store.upsert(task)
                        if store.notice == nil {
                            store.setPlanningOverride(taskID: task.id, scope: .full, minutes: personalFull ? fullMinutes : nil)
                            if store.notice == nil { store.setPlanningOverride(taskID: task.id, scope: .bite, minutes: personalBite ? biteMinutes : nil) }
                            if store.notice == nil { dismiss() }
                        }
                    }.disabled(task.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("saveTask")
                }
            }
            .onAppear {
                personalFull = store.localPlanningOverrides[PartyLogic.planningKey(task.id, .full)] != nil
                personalBite = store.localPlanningOverrides[PartyLogic.planningKey(task.id, .bite)] != nil
                fullMinutes = store.estimate(task); biteMinutes = store.estimate(task, scope: .bite)
            }
            .confirmationDialog("Delete this task? Its history stays in your collection.", isPresented: $deleteConfirmation) {
                Button("Delete task", role: .destructive) { store.delete(task); if store.notice == nil { dismiss() } }
            }
    }
    private static func symbolTitle(_ symbol: String) -> String {
        ["sparkles": "Sparkles", "table.furniture.fill": "Table", "sofa.fill": "Sofa", "fork.knife": "Fork & knife", "refrigerator.fill": "Fridge", "basket.fill": "Basket", "teddybear.fill": "Teddy", "trash.fill": "Bin", "house.fill": "House", "sun.max.fill": "Sun", "washer.fill": "Washing machine"][symbol] ?? symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " ").capitalized
    }
}

struct TimingStatView: View {
    var title: String
    var stats: TimingStatistics
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(stats.averageSeconds.map { "\(PartyLogic.clock($0)) average · \(stats.count) completed" } ?? "Not timed yet · 0 completed")
            Text("Unfinished contributions: \(PartyLogic.clock(stats.contributionSeconds))").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct HouseholdHistoryEntry: Identifiable {
    let id: String
    let date: Date
    var session: PartySession? = nil
    var quick: QuickCompletion? = nil
}
struct PartyHistoryView: View {
    @EnvironmentObject private var store: PartyStore
    var taskID: String? = nil
    @State private var undoTiming: TaskTiming?
    @State private var undoQuick: QuickCompletion?
    @State private var confirmingUndo = false
    private var entries: [HouseholdHistoryEntry] {
        let parties = store.historySessions.filter { session in taskID.map { id in session.work.contains { $0.taskID == id } } ?? true }.map { HouseholdHistoryEntry(id: "party-" + $0.id.uuidString, date: $0.endedAt, session: $0) }
        let quick = store.quickCompletions.filter { $0.undoneCompletionID == nil && (taskID == nil || $0.taskID == taskID) }.map { HouseholdHistoryEntry(id: "quick-" + $0.id.uuidString, date: $0.completedAt, quick: $0) }
        return (parties + quick).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }
    var body: some View {
        List {
            if entries.isEmpty { Text("Your first party is still ahead. There’s no rush.").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                Section {
                    if let session = entry.session {
                        ForEach(session.work.filter { taskID == nil || $0.taskID == taskID }) { work in
                            VStack(alignment: .leading, spacing: 6) {
                                Label(work.title, systemImage: work.completed ? "checkmark.circle.fill" : "heart.fill").font(.headline)
                                Text("\(work.scope == .full ? "Whole job" : "Small piece") · \(PartyLogic.clock(work.durationSeconds)) · \(work.completed ? "Completed" : "Unfinished contribution")").font(.caption).foregroundStyle(.secondary)
                                if work.completed {
                                    Button("Undo completion") { undoTiming = work; undoQuick = nil; confirmingUndo = true }.frame(minHeight: 44).accessibilityLabel("Undo completion of \(work.title)").accessibilityIdentifier("undoCompletion")
                                    if store.isTimingExcluded(timingID: work.id) {
                                        Text("Excluded from planning averages · completion and time kept").font(.caption)
                                        Button("Include this timing again") {
                                            let undone = Set(store.timingExclusions.compactMap(\.undoneExclusionID))
                                            for event in store.timingExclusions.filter({ $0.timingID == work.id && $0.undoneExclusionID == nil && !undone.contains($0.id) }) { store.undoTimingExclusion(id: event.id) }
                                        }.frame(minHeight: 44).accessibilityLabel("Include timing for \(work.title) in averages again").accessibilityIdentifier("undoTimingExclusion")
                                    } else {
                                        Button("Exclude timing from estimates") { store.excludeTimingFromEstimates(timingID: work.id) }.frame(minHeight: 44).accessibilityLabel("Exclude timing for \(work.title) from estimates").accessibilityIdentifier("excludeTiming")
                                        Text("Use for an interrupted sample. Completion, recorded time and rewards stay unchanged.").font(.caption)
                                    }
                                }
                            }
                        }
                        Text("\(PartyLogic.clock(session.elapsedSeconds)) time given · \(store.sessions.first(where: { $0.id == session.id })?.pointsEarned ?? session.pointsEarned) points").font(.caption.bold())
                    }
                    if let quick = entry.quick {
                        let undone = store.quickCompletions.contains { $0.undoneCompletionID == quick.id }
                        VStack(alignment: .leading, spacing: 6) {
                            Label(quick.title, systemImage: undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill").font(.headline)
                            Text(undone ? "Completion undone · not timed" : "Completed · not timed").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("untimedHistory")
                            Text("5 party points · timing averages unchanged").font(.caption)
                            if store.isGroupCompletion(quick.id) { Text("Saved in shared party history").font(.caption) }
                            else if !undone { Button("Undo completion") { undoQuick = quick; undoTiming = nil; confirmingUndo = true }.accessibilityIdentifier("undoQuickHistory") }
                        }
                    }
                } header: { Text(entry.date.formatted(date: .abbreviated, time: .shortened)) }
            }
        }.scrollContentBackground(.hidden).background(PartyTheme.cream).navigationTitle("Party history")
            .confirmationDialog("Undo this completion?", isPresented: $confirmingUndo, titleVisibility: .visible) {
                Button("Undo completion") {
                    if let quick = undoQuick { store.undoQuickCompletion(id: quick.id) }
                    if let timing = undoTiming { store.undoCompletion(timingID: timing.id) }
                    undoQuick = nil; undoTiming = nil
                }
                Button("Cancel", role: .cancel) { undoQuick = nil; undoTiming = nil }
            } message: { Text("The task’s completion status will be corrected. Your earned stickers and party points stay yours.") }
    }
}
