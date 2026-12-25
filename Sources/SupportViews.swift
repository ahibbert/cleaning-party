import SwiftUI

struct GuestResetView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = GuestResetRoutine()
    @State private var selectedTaskID = ""
    @State private var activePresented = false
    @State private var saveNotice: String?
    private var plan: PartyPlan { store.guestResetPlan() }
    private var hasUnsavedChanges: Bool { draft != store.guestResetRoutine }
    var body: some View {
        List {
            Section {
                PartyHeading(eyebrow: "A household choice", title: "A welcoming reset.", subtitle: "Choose your own comfortable baseline. Ten minutes is a budget, never a promise.")
                Text("Ideas: clear a seat or table space, collect dishes and rubbish, open a walking route, then choose any urgent mess that matters to you.").font(.subheadline)
            }.listRowBackground(Color.clear)
            Section("Your saved reset") {
                TextField("Reset name", text: $draft.title)
                Picker("Time budget", selection: $draft.budgetMinutes) { ForEach([2,5,10,15,20,25,30], id: \.self) { Text("\($0) minutes").tag($0) } }
                ForEach($draft.items) { $item in
                    VStack(alignment: .leading, spacing: 8) {
                        if let task = store.visibleTasks.first(where: { $0.id == item.taskID }) {
                            Text(task.name).font(.headline)
                            Picker("Scope for \(task.name)", selection: $item.scope) { Text("Whole job").tag(TaskScope.full); Text("Small piece").tag(TaskScope.bite) }
                            if store.schedule(task).state == .fresh { Text("Whole job done for now · not repeated in this reset").font(.caption) }
                            else if store.estimate(task, scope: item.scope) > draft.budgetMinutes { Text("Larger than this budget. The reset will try its small piece, or leave it for later.").font(.caption) }
                            else { Text("About \(store.estimate(task, scope: item.scope)) minutes").font(.caption) }
                        } else { Text("Task no longer available · skipped when starting").foregroundStyle(.secondary) }
                    }.padding(.vertical, 4)
                }.onMove { draft.items.move(fromOffsets: $0, toOffset: $1) }.onDelete { draft.items.remove(atOffsets: $0) }
                Picker("Add a task", selection: $selectedTaskID) {
                    Text("Choose a task").tag("")
                    ForEach(store.visibleTasks.filter { task in !draft.items.contains { $0.taskID == task.id } }) { Text($0.name).tag($0.id) }
                }
                Button("Add selected task") { guard !selectedTaskID.isEmpty else { return }; draft.items.append(GuestResetItem(taskID: selectedTaskID)); selectedTaskID = "" }.disabled(selectedTaskID.isEmpty).frame(minHeight: 44)
                Button("Save reset") {
                    store.updateGuestResetRoutine(draft)
                    let saved = store.guestResetRoutine
                    if saved.title == draft.title && saved.budgetMinutes == draft.budgetMinutes && saved.items == draft.items {
                        draft = saved; saveNotice = "Reset saved. The ready sequence below is up to date."
                    } else { saveNotice = store.notice ?? "The reset was not saved. Your previous reset is still available." }
                }.frame(minHeight: 44).disabled(!hasUnsavedChanges || store.lifecycleMutationBlocked).accessibilityIdentifier("saveGuestReset")
                if hasUnsavedChanges {
                    Label("Save your changes to update the preview and enable Start.", systemImage: "pencil.circle").font(.caption).accessibilityIdentifier("guestResetUnsaved")
                } else if let saveNotice { Text(saveNotice).font(.caption) }
                Text("Drag with Edit, or use VoiceOver reorder actions. Deleted tasks and work done for now stay visible here but do not become false completions.").font(.caption)
            }
            Section("Ready sequence") {
                if hasUnsavedChanges { Text("This preview uses your saved reset. Save edits above to update it.").font(.caption).foregroundStyle(.secondary) }
                if plan.items.isEmpty { Text("Nothing fits this reset right now. Choose another piece or adjust the saved budget.") }
                ForEach(plan.items) { item in Text("\(item.title) · \(item.scope == .full ? "Whole job" : "Small piece") · about \(item.estimateMinutes) min") }
                Button("Start saved reset · \(plan.minutes) minutes") { store.start(plan); if store.active != nil { activePresented = true } }.disabled(hasUnsavedChanges || plan.items.isEmpty || store.active != nil || store.lifecycleMutationBlocked).frame(minHeight: 44).accessibilityIdentifier("startGuestReset")
                Button("Tiny reset · 2 minutes") { let tiny = store.guestResetPlan(tiny: true); store.start(tiny); if store.active != nil { activePresented = true } }.disabled(hasUnsavedChanges || store.guestResetPlan(tiny: true).items.isEmpty || store.active != nil || store.lifecycleMutationBlocked).frame(minHeight: 44).accessibilityIdentifier("tinyGuestReset")
                Text("Each start freezes its sequence. Skip, pause or finish here any time; unfinished work stays unfinished.").font(.caption)
            }
        }.scrollContentBackground(.hidden).background(PartyTheme.cream).navigationTitle("Guest reset")
            .toolbar { EditButton() }.onAppear { draft = store.guestResetRoutine }
            .fullScreenCover(isPresented: $activePresented) { NavigationStack { ActivePartyView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { activePresented = false } } } }.onChange(of: store.active == nil) { _, ended in if ended { activePresented = false; dismiss() } } }
    }
}

struct SupportGuidesView: View {
    @EnvironmentObject private var store: PartyStore
    @State private var editing: HouseholdTask?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PartyHeading(eyebrow: "Optional experiments", title: "Make home work for you.", subtitle: "Try one small change, then keep what helps.")
                VStack(alignment: .leading, spacing: 12) {
                    Label("A basket review", systemImage: "basket.fill").font(.title2.bold())
                    Text("Choose one recurring category. Group it, choose an easy-to-reach home using what you already have, try it, then review whether it helps.")
                    Text("Optional sorting prompts: rubbish, dishes, laundry, things with a home, things still needing a home. You can stop after one category.")
                    Text("Finish line: one category has a trial home. No storage purchase or perfect room required.")
                    Button("Make an editable basket-review task") {
                        var task = HouseholdTask(); task.name = "Try a home for one recurring category"; task.smallTitle = "Group one basket category"; task.estimateMinutes = 10; task.biteEstimateMinutes = 2; task.symbol = "basket.fill"; task.firstAction = "Choose one recurring category from the basket."; task.stoppingPoint = "One category has an accessible trial home."; task.biteFirstAction = "Put just that category together."; task.biteStoppingPoint = "That one category is grouped."; task.steps = ["Group one recurring category.", "Choose an accessible place using storage you already have.", "Try it in daily use.", "Review whether the location helps; adjust if needed."]; task.smallSteps = ["Choose one category.", "Group those items together."]; editing = task
                    }.frame(minHeight: 44)
                }.partyCard()
                VStack(alignment: .leading, spacing: 12) {
                    Label("Clean alongside someone", systemImage: "person.2.fill").font(.title2.bold())
                    Text("An optional in-person usability experiment: agree a comfortable start time, then each choose your own task and timer on your own device. Silence is welcome.")
                    Text("Say whether a check-in would help. Each person can pause or stop independently; nobody needs to match the other's pace.")
                    Text("The app does not detect whether someone else is cleaning. There is no partner tracking, activity notification, remote presence or extra reward.").font(.subheadline)
                    Text("Afterwards, ask: did starting together help? Keep it only if it felt useful.")
                }.partyCard()
            }.partyPage()
        }.background(PartyTheme.cream).navigationTitle("Useful experiments")
            .sheet(item: $editing) { task in NavigationStack { TaskEditorView(task: task) } }
    }
}
