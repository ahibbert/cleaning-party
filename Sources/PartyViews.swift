import SwiftUI
import AudioToolbox

struct PartyRootView: View {
    @EnvironmentObject private var store: PartyStore
    @State private var selectedTab = 0
    @State private var homeNavigationID = UUID()
    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { PartyHomeView().disabled(store.lifecycleMutationBlocked) }.id(homeNavigationID).tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
            NavigationStack { TaskListView().disabled(store.lifecycleMutationBlocked) }.tabItem { Label("Tasks", systemImage: "checklist") }.tag(1)
            NavigationStack { CollectionView().disabled(store.lifecycleMutationBlocked) }.tabItem { Label("Collection", systemImage: "sparkles") }.tag(2)
            NavigationStack { PartySettingsView() }.tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(3)
        }.foregroundStyle(PartyTheme.ink)
            .safeAreaInset(edge: .top, spacing: 0) {
                if store.lifecycleMutationBlocked { Text("Household changes are paused safely. Open Settings to finish or recover the connection.").font(.footnote).padding().frame(maxWidth: .infinity).background(PartyTheme.mint) }
                if let notice = store.notice { Text(notice).font(.footnote).padding().frame(maxWidth: .infinity).background(PartyTheme.yellow) }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CleaningPartyOpenSettings"))) { _ in selectedTab = 3 }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CleaningPartyOpenHome"))) { _ in selectedTab = 0; homeNavigationID = UUID() }
            .onReceive(NotificationCenter.default.publisher(for: .cleaningPartyStartSmallestThing)) { _ in
                selectedTab = 0; homeNavigationID = UUID()
                if store.active == nil { _ = store.startSmallestThing() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cleaningPartyReminderReschedule)) { _ in rescheduleReminder() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in rescheduleReminder() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in rescheduleReminder() }
            .onAppear { rescheduleReminder() }
            .sheet(item: $store.lastSummary) { summary in CelebrationView(session: summary) }
            .onChange(of: store.meaningfulActivityAt) { _, _ in rescheduleReminder() }
    }
    private func rescheduleReminder() {
        let settings = store.settings, activity = store.meaningfulActivityAt
        Task { _ = try? await ReminderService.schedule(settings: settings, lastActivity: activity, pausedUntil: ReminderService.storedPause()) }
    }

}

struct PartyHomeView: View {
    @EnvironmentObject private var store: PartyStore
    private var size: PartySize { store.planning.size }
    private var minutes: Int { store.planning.minutes }
    private var lightEffort: Bool { store.planning.lightEffortOnly }
    private var capacity: CapacityMode { store.planning.capacityMode }
    private var mix: Bool { store.planning.mix }
    @State private var editingSmallTask: HouseholdTask?
    @State private var browsing = false
    @State private var ideaDraft = ""
    @State private var showSetupSheet = false
    @AppStorage(PartyLocalKeys.welcomeBackShownFor) private var welcomeBackShownFor = 0.0
    @AppStorage(PartyLocalKeys.setupCardDismissed) private var setupCardDismissed = false
    @AppStorage(PartyLocalKeys.setupCompleted) private var setupCompleted = false

    private var showWelcomeBack: Bool {
        guard store.isWelcomeBack, let last = store.meaningfulActivityAt else { return false }
        return last.timeIntervalSince1970 > welcomeBackShownFor
    }
    private var showSetupCard: Bool {
        store.meaningfulActivityAt != nil && !setupCompleted && !setupCardDismissed
    }

    private var candidates: [PartyItem] { store.planningCandidates }
    private var effectiveMinutes: Int { minutes }
    private var suggestion: PartyItem? { store.selectedSuggestion }
    private var plan: PartyPlan { store.currentPartyPlan }
    private var canStartPlan: Bool {
        store.canStartPlanningParty
    }
    private var continuation: PartyItem? {
        guard let item = store.continuation(size: size, minutes: effectiveMinutes),
              let task = store.visibleTasks.first(where: { $0.id == item.taskID }),
              PartyLogic.capacityAllows(task, mode: capacity)
        else { return nil }
        return item
    }

    var body: some View {
        Group {
            if store.active != nil { ActivePartyView() }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        GroupHomeResumeSection()
                        if showWelcomeBack { welcomeBackCard }
                        if showSetupCard { setupCard }
                        ViewThatFits(in: .horizontal) {
                          HStack(alignment: .top) {
                            PartyHeading(eyebrow: "Cleaning Party", title: "Hey, you.\nReady to party?", subtitle: "Little efforts make a lovely home.", showsBrandMark: true)
                            PartyIcon(symbol: "hifispeaker.fill", index: 1)
                          }
                          PartyHeading(eyebrow: "Cleaning Party", title: "Hey, you.\nReady to party?", subtitle: "Little efforts make a lovely home.", showsBrandMark: true)
                        }
                        HStack(spacing: 10) {
                            TextField("Notice something? Pop it here…", text: $ideaDraft)
                                .textFieldStyle(.roundedBorder).submitLabel(.done)
                                .onSubmit { captureIdea() }
                                .accessibilityIdentifier("captureIdeaField")
                            Button("Add") { captureIdea() }
                                .font(.headline).frame(minHeight: 44)
                                .disabled(ideaDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .accessibilityIdentifier("captureIdeaAdd")
                        }
                        Text("CHOOSE YOUR PARTY").font(.caption.weight(.heavy)).tracking(1.5)
                        ViewThatFits(in: .horizontal) {
                            HStack { sizeButtons }
                            VStack { sizeButtons }
                        }
                        if size.minutes.count > 1 {
                            Picker("Party length", selection: Binding(get: { minutes }, set: { store.setPartyMinutes($0) })) {
                                ForEach(size.minutes, id: \.self) { Text("\($0) min").tag($0) }
                            }.pickerStyle(.segmented)
                        } else { Text("About \(minutes) minutes").font(.subheadline).foregroundStyle(.secondary) }
                        if size == .big && capacity == .any { Toggle("A mix of small jobs", isOn: Binding(get: { mix }, set: { store.setPlanningMix($0) })).font(.headline) }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Right now, I can do…").font(.headline)
                            Picker("Right now, I can do…", selection: Binding(get: { capacity }, set: { store.setCapacityMode($0) })) {
                                ForEach(CapacityMode.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.pickerStyle(.segmented).accessibilityIdentifier("capacityPicker")
                        }
                        if let item = suggestion {
                            suggestionCard(item)
                            if mix {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("YOUR MIX · ABOUT \(plan.items.reduce(0) { $0 + $1.estimateMinutes }) MIN").font(.caption.bold())
                                    ForEach(plan.items) { piece in Label(piece.title, systemImage: piece.symbol).font(.subheadline) }
                                }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
                            }
                            if minutes == 2 { Text("Tiny start · 2 minutes. Stop when enough feels enough.").font(.subheadline) }
                            Button("Let’s party  ♪") { store.start(plan) }
                                .buttonStyle(PartyButtonStyle()).disabled(!canStartPlan).accessibilityIdentifier("startParty")
                            Button("Choose your own task") { browsing = true }
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                                .accessibilityIdentifier("browseTasks")
                            Button("Start a smaller piece · \(item.title)") { makeSmaller(item) }.frame(minHeight: 44).accessibilityIdentifier("makeSmaller")
                            Button("Just one small thing · 2 minutes") { _ = store.startSmallestThing() }
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("startSmallestThing")
                        } else {
                            VStack(alignment: .leading, spacing: 12) { Text("No piece fits this choice yet. Try another duration or edit a small piece in Tasks."); if capacity != .any { Button("Show all effort levels") { store.setCapacityMode(.any) } } }.partyCard()
                        }
                        DisclosureGroup("Timer and comfort settings") {
                            NavigationLink("Your pace and senses") { Form { PersonalPartyPreferencesSection() }.navigationTitle("Your pace") }
                        }
                        if let continuation {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Pick up where you left off", systemImage: "heart.fill").font(.headline)
                                Text(continuation.title).font(.title3.bold())
                                Text("Your earlier time is already counted. This starts a fresh timer.").font(.subheadline).foregroundStyle(.secondary)
                                Button("Continue this →") {
                                    let plan = PartyPlan(size: size, minutes: effectiveMinutes, items: [continuation])
                                    if canStart(plan) { store.start(plan) }
                                }.font(.headline).disabled(!canStart(PartyPlan(size: size, minutes: effectiveMinutes, items: [continuation]))).accessibilityIdentifier("continueParty")
                            }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
                        }
                        Label("Your kind of party. Music, a podcast, or a little quiet. You choose.", systemImage: "music.note").font(.subheadline).padding(.horizontal)
                        NavigationLink("Guests in ten minutes →") { GuestResetView() }.font(.headline).frame(minHeight: 44)
                        NavigationLink("Basket review and clean-along →") { SupportGuidesView() }.font(.headline).frame(minHeight: 44)
                    }.partyPage()
                }.background(PartyTheme.cream)
            }
        }.toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $browsing) {
                NavigationStack {
                    PartyBrowseView(items: candidates, selectedID: suggestion?.taskID) { item in
                        store.selectPlanningSuggestion(item); browsing = false
                    }
                }
            }
            .sheet(item: $editingSmallTask) { task in NavigationStack { TaskEditorView(task: task) } }
            .sheet(isPresented: $showSetupSheet) { PartyWelcomeView { showSetupSheet = false } }
    }

    private var welcomeBackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text("Welcome back.").font(.title3.bold())
                Spacer()
                Button { markWelcomeBackShown() } label: { Image(systemName: "xmark") }
                    .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Dismiss")
            }
            Text("No catching up. Just one small thing, if you'd like it.").font(.subheadline)
            if let bite = store.welcomeBackBite {
                Text(bite.title).font(.headline)
                Button("Start this small piece") {
                    markWelcomeBackShown()
                    store.start(PartyPlan(size: .small, minutes: bite.estimateMinutes <= 2 ? 2 : 5, items: [bite]))
                }.font(.headline).frame(minHeight: 44).accessibilityIdentifier("welcomeBackStart")
                Button("Choose something else") { markWelcomeBackShown(); browsing = true }
                    .font(.headline).frame(minHeight: 44).accessibilityIdentifier("welcomeBackBrowse")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
    }

    private func captureIdea() {
        store.captureIdea(title: ideaDraft)
        ideaDraft = ""
    }

    private func markWelcomeBackShown() {
        if let last = store.meaningfulActivityAt { welcomeBackShownFor = last.timeIntervalSince1970 }
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text("Want to make this place more yours?").font(.headline)
                Spacer()
                Button { setupCardDismissed = true } label: { Image(systemName: "xmark") }
                    .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Dismiss")
            }
            Button("Set up my home →") { showSetupSheet = true }
                .font(.headline).frame(minHeight: 44).accessibilityIdentifier("homeSetupCard")
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
    }

    private func makeSmaller(_ item: PartyItem) {
        guard let task = store.visibleTasks.first(where: { $0.id == item.taskID }) else { return }
        let estimate = store.estimate(task, scope: .bite)
        store.setPartySize(.small); store.setPartyMinutes(estimate <= 2 ? 2 : 5)
        let piece = PartyItem(taskID: task.id, scope: .bite,
            title: task.smallTitle.isEmpty ? "One small piece of " + task.name : task.smallTitle,
            estimateMinutes: estimate, steps: task.smallSteps,
            symbol: task.symbol, firstAction: task.biteFirstAction.isEmpty ? (task.smallSteps.first ?? "Choose one reachable item and put it where it belongs.") : task.biteFirstAction,
            stoppingPoint: task.biteStoppingPoint.isEmpty ? "Finish this small piece, or stop when enough feels enough." : task.biteStoppingPoint)
        store.selectPlanningSuggestion(piece)
        if estimate <= 3 && !task.smallTitle.isEmpty && (!task.smallSteps.isEmpty || !task.biteFirstAction.isEmpty) {
            store.start(PartyPlan(size: .small, minutes: minutes, items: [piece]))
        } else {
            var draft = task
            if task.smallTitle.isEmpty || (task.smallSteps.isEmpty && task.biteFirstAction.isEmpty) {
                draft.smallTitle = "Put one reachable item away"
                draft.biteEstimateMinutes = 2
                draft.smallSteps = ["Choose one reachable item with a home.", "Put it in that home."]
                draft.biteFirstAction = "Choose one reachable item with a home."
                draft.biteStoppingPoint = "That one item is put away."
            }
            editingSmallTask = draft
        }
    }

    private var sizeButtons: some View {
        ForEach(PartySize.allCases, id: \.self) { option in
            Button {
                store.setPartySize(option)
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: option == .small ? "sparkle" : option == .medium ? "sun.max.fill" : "star.circle.fill").foregroundStyle(PartyTheme.coral)
                    Text(option.title).font(.headline)
                    Text(option == .small ? "5 min" : option == .medium ? "10–15 min" : "20–30 min").font(.caption)
                }.frame(maxWidth: .infinity).padding(12).foregroundStyle(PartyTheme.ink)
                    .background(size == option ? PartyTheme.yellow.opacity(0.5) : .white.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(size == option ? PartyTheme.coral : PartyTheme.ink.opacity(0.1), lineWidth: size == option ? 2 : 1))
            }.buttonStyle(.plain).accessibilityAddTraits(size == option ? .isSelected : []).accessibilityIdentifier("size-\(option.rawValue)")
        }
    }

    private func canStart(_ candidatePlan: PartyPlan) -> Bool {
        store.canStartParty && !candidatePlan.items.isEmpty &&
            candidatePlan.size.minutes.contains(candidatePlan.minutes) &&
            Set(candidatePlan.items.map(\.taskID)).count == candidatePlan.items.count &&
            candidatePlan.items.allSatisfy { item in item.estimateMinutes > 0 && store.visibleTasks.contains(where: { $0.id == item.taskID }) } &&
            candidatePlan.items.reduce(0, { $0 + $1.estimateMinutes }) <= candidatePlan.minutes
    }

    private func suggestionCard(_ item: PartyItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Text("SUGGESTED FOR YOU").font(.caption2.weight(.heavy)).foregroundStyle(PartyTheme.coralText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    store.chooseNextPlanningSuggestion()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.headline.weight(.bold)).foregroundStyle(PartyTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(PartyTheme.yellow, in: Circle())
                        .overlay(Circle().stroke(PartyTheme.coral, lineWidth: 2))
                }.buttonStyle(.plain).accessibilityLabel("Choose another task").accessibilityIdentifier("chooseNext")
            }
            HStack(alignment: .top, spacing: 18) {
                PartyIcon(symbol: item.symbol)
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.title).font(.title3.bold()).accessibilityIdentifier("suggestionTitle")
                    Text("About \(item.estimateMinutes) min · \(item.scope == .full ? "Whole job" : "Small piece")").font(.subheadline)
                    if let task = store.visibleTasks.first(where: { $0.id == item.taskID }) {
                        Text(store.suggestionReason(task)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Text("First: \(item.firstAction.isEmpty ? (item.steps.first ?? "Gather what you need for this piece.") : item.firstAction)").font(.headline)
            Text("Finish line: \(item.stoppingPoint.isEmpty ? "Finish this piece, or stop when your chosen time is enough." : item.stoppingPoint)").font(.subheadline).foregroundStyle(.secondary)
            if !item.steps.isEmpty {
                DisclosureGroup("See the steps") {
                    ForEach(Array(item.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top) { Text("\(index + 1).").bold(); Text(step) }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
    }
}

struct PartyBrowseView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dismiss) private var dismiss
    let items: [PartyItem]
    let selectedID: String?
    let select: (PartyItem) -> Void
    private let priorities: [TaskPriority] = [.high, .normal, .low, .unset]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PartyHeading(eyebrow: "Your party, your choice", title: "Pick a task.", subtitle: "These pieces fit the time you chose.")
                ForEach(priorities, id: \.self) { priority in
                    let matches = items.filter { item in store.visibleTasks.first(where: { $0.id == item.taskID })?.priority == priority }
                    if !matches.isEmpty {
                        Text(priority.title).font(.title3.bold()).accessibilityIdentifier("browse-group-\(priority.rawValue)")
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, item in
                            Button { select(item) } label: {
                                HStack(spacing: 16) {
                                    PartyIcon(symbol: item.symbol, index: index)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(item.title).font(.headline)
                                        Text("About \(item.estimateMinutes) min · \(item.scope == .full ? "Whole job" : "Small piece")").font(.subheadline)
                                    }
                                    Spacer(minLength: 0)
                                    if selectedID == item.taskID { Image(systemName: "checkmark.circle.fill") }
                                }.foregroundStyle(PartyTheme.ink).partyCard()
                            }.buttonStyle(.plain).accessibilityIdentifier("browse-item-\(item.taskID)")
                        }
                    }
                }
            }.partyPage()
        }.background(PartyTheme.cream).navigationTitle("Browse tasks").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
    }
}

struct ActivePartyView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.openURL) private var openURL
    @AppStorage(PartyLocalKeys.clock) private var clock = PartyClockPresentation.countdown.rawValue
    @State private var showingTime = false
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PartyHeading(eyebrow: "Your pace is welcome", title: "Party in progress")
                GroupHomeResumeSection()
                if let party = store.active {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let elapsed = party.elapsed(at: context.date)
                        let remaining = Double(party.plan.minutes * 60) - elapsed
                        VStack(spacing: 16) {
                            if clock != PartyClockPresentation.quiet.rawValue || showingTime {
                                Text(clock == PartyClockPresentation.elapsed.rawValue ? "TIME GIVEN" : remaining > 0 ? "TIME LEFT" : "EXTRA TIME").font(.caption.weight(.heavy))
                                Text(clock == PartyClockPresentation.elapsed.rawValue ? PartyLogic.clock(elapsed) : (remaining > 0 ? "" : "+") + PartyLogic.clock(abs(remaining)))
                                    .font(.system(.largeTitle, design: .rounded, weight: .black)).monospacedDigit().accessibilityIdentifier("partyTimer")
                                Text(party.paused ? "Paused · your pause does not count" : "Time continues while you clean, including with the screen off.").font(.subheadline)
                            }
                            if clock == PartyClockPresentation.quiet.rawValue { Button(showingTime ? "Hide time" : "Show time") { showingTime.toggle() }.frame(minHeight: 44) }
                            if remaining <= 0 && !party.budgetPromptAcknowledged {
                                Text("Your chosen time is here. Finish here or keep going — either is welcome.").font(.headline)
                                Button("Finish here") { store.finish() }.buttonStyle(PartyButtonStyle()).frame(minHeight: 44).accessibilityIdentifier("finishAtBudget")
                                Button("Keep going") { store.acknowledgeBudgetPrompt() }.frame(minHeight: 44).accessibilityIdentifier("keepGoing")
                            }
                        }.padding(24).frame(maxWidth: .infinity).background(PartyTheme.yellow.opacity(0.6), in: RoundedRectangle(cornerRadius: 28))
                    }
                    if let item = party.currentItem {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("YOUR CURRENT JOB · \(item.scope == .full ? "WHOLE JOB" : "SMALL PIECE")").font(.caption.weight(.heavy))
                            HStack { PartyIcon(symbol: item.symbol); Text(item.title).font(.title2.bold()) }
                            Text("First: \(item.firstAction.isEmpty ? (item.steps.first ?? "Choose one reachable place to begin.") : item.firstAction)").font(.headline)
                            Text("Finish line: \(item.stoppingPoint.isEmpty ? "This piece is done, or you have given enough time for now." : item.stoppingPoint)")
                            DisclosureGroup("All steps") { ForEach(Array(item.steps.enumerated()), id: \.offset) { index, step in HStack(alignment: .top) { Text("\(index + 1).").bold(); Text(step) }.padding(.vertical, 4) } }
                        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
                        if party.plan.items.count > 1 {
                            Button("Skip \(item.title) for now") { store.skipCurrent() }.frame(minHeight: 44)
                            DisclosureGroup("Your remaining sequence") {
                                ForEach(Array(party.plan.items.dropFirst(party.currentIndex + 1).enumerated()), id: \.offset) { _, next in Text(next.title).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4) }
                            }
                        }
                    }
                    if store.settings.audio != "Quiet" {
                        let settings = store.settings
                        Button {
                            if let url = settings.validatedAudioURL { openURL(url) }
                            else { NotificationCenter.default.post(name: Notification.Name("CleaningPartyOpenSettings"), object: nil) }
                        } label: {
                            Label(settings.validatedAudioURL == nil ? "Set up your \(settings.audio.lowercased())" : "Play your \(settings.audio.lowercased())",
                                  systemImage: settings.audio == "Podcast" ? "waveform" : "music.note")
                                .frame(maxWidth: .infinity, minHeight: 54)
                        }
                        .buttonStyle(PartyButtonStyle())
                        .accessibilityIdentifier("activePartyAudio")
                        Text(settings.validatedAudioURL == nil ? "Add a playlist or podcast link in Settings. Your timer keeps running." : "Start playback in the app or browser that opens.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("Finish here saves your time without marking unfinished work complete.").font(.footnote).foregroundStyle(.secondary)
                }
            }.partyPage()
        }.background(PartyTheme.cream)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let party = store.active {
                    VStack(spacing: 8) {
                        if let item = party.currentItem {
                            Button(item.scope == .full ? "Whole job done ✓" : "Small piece done ✓") { store.completeCurrent() }
                                .buttonStyle(PartyButtonStyle())
                                .accessibilityLabel("Mark \(item.title) \(item.scope == .full ? "whole job" : "small piece") done")
                                .accessibilityIdentifier("completeJob")
                        }
                        HStack(spacing: 12) {
                            Button(party.paused ? "Resume" : "Pause") { store.togglePause() }
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                                .background(PartyTheme.yellow.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
                                .accessibilityIdentifier("pauseParty")
                            Button("Finish here") { store.finish() }
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(PartyTheme.ink.opacity(0.2)))
                                .accessibilityIdentifier("wrapParty")
                        }
                    }.padding(.horizontal).padding(.top, 10).padding(.bottom, 6)
                        .background(.regularMaterial)
                }
            }
    }
}

struct CelebrationView: View {
    @EnvironmentObject private var store: PartyStore
    let session: PartySession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.partyReducedMotionForTesting) private var testReduceMotion
    @AppStorage(PartyLocalKeys.reduceMotion) private var appReduceMotion = false
    @AppStorage(PartyLocalKeys.quietRewards) private var quietRewards = false
    @AppStorage(PartyLocalKeys.hidePoints) private var hidePoints = false
    private var reduceMotion: Bool { systemReduceMotion || testReduceMotion || appReduceMotion }
    @State private var appeared = false
    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                PartyIcon(symbol: quietRewards ? "heart.fill" : "party.popper.fill", index: 1).scaleEffect(appeared && !quietRewards ? 1.25 : 1).padding(24).animation(reduceMotion ? nil : .spring(duration: 0.6), value: appeared)
                PartyHeading(eyebrow: "That’s a wrap", title: quietRewards ? "Time well given." : "Look at you,\nparty star!", subtitle: "Thank you for giving your time to your home. Every little bit matters.")
                HStack {
                    VStack { Text(PartyLogic.clock(session.elapsedSeconds)).font(.largeTitle.bold()); Text("TIME GIVEN").font(.caption) }
                    if session.work.contains(where: \.completed) {
                        Spacer()
                        VStack { Text("\(session.work.filter(\.completed).count)").font(.title2.bold()); Text("PIECES DONE").font(.caption) }
                    }
                }.partyCard()
                ForEach(session.work) { work in Label("\(work.title) · \(work.completed ? "Done" : "Time given")", systemImage: work.completed ? "checkmark.circle.fill" : "heart.fill").frame(maxWidth: .infinity, alignment: .leading) }
                if !hidePoints { Text("✦ \(session.pointsEarned) party points earned!").font(.headline).foregroundStyle(PartyTheme.coralText) }
                if let award = store.lastStickerAward, award.eventID == "party-" + session.id.uuidString,
                   let sticker = CollectionCatalog.sticker(award.stickerID) {
                    VStack(spacing: 10) {
                        if !quietRewards { StickerArtwork(imageName: sticker.imageName, size: 150) }
                        Text("A new sticker: \(sticker.title)").font(.headline)
                        Text("Placed in your shared album. Yours to keep.").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).partyCard().accessibilityIdentifier("partyStickerReward")
                } else if store.rewardEvents.contains(where: { $0.id == "party-" + session.id.uuidString }) {
                    Label("A sticker envelope is saved in the Collection tab.", systemImage: "envelope.fill").font(.headline)
                }
                Button("Back to home →") { dismiss() }.buttonStyle(PartyButtonStyle())
            }.partyPage()
        }.background(PartyTheme.cream).onAppear { appeared = true }
    }
}
