import SwiftUI

struct PartyWelcomeView: View {
    @EnvironmentObject private var store: PartyStore
    @EnvironmentObject private var cloud: CloudSync
    @AppStorage(PartyLocalKeys.size) private var savedSize = PartySize.small.rawValue
    @AppStorage(PartyLocalKeys.minutes) private var savedMinutes = 5
    @AppStorage(PartyLocalKeys.effort) private var lightEffort = false
    @AppStorage(PartyLocalKeys.clock) private var savedClock = PartyClockPresentation.countdown.rawValue
    @AppStorage(PartyLocalKeys.quietRewards) private var savedQuietRewards = false

    private enum Step: Int { case welcome, tasks, pace, ready }
    @State private var step: Step = .welcome
    @State private var starterIntervals: [String: Int] = [:]
    @State private var showStarterTasks = true
    @State private var showExtras = false
    @State private var showHousehold = false
    @State private var preferences = PartySettings()
    @State private var minutes = 5
    @State private var clock = PartyClockPresentation.countdown.rawValue
    @State private var quietRewards = false
    @State private var message: String?

    let onFinish: () -> Void

    private var canEditStarterTasks: Bool { !cloud.connected && store.canCustomizeStarterTasks }
    private var partySize: PartySize { PartySize.allCases.first { $0.minutes.contains(minutes) } ?? .small }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        heading.id("welcome-heading")
                        if let message {
                            Label(message, systemImage: "info.circle").font(.subheadline).partyCard()
                        }
                        switch step {
                        case .welcome: welcome
                        case .tasks: tasks
                        case .pace: pace
                        case .ready: ready
                        }
                    }
                    .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
                .background(PartyTheme.cream)
                .onChange(of: step) { _, _ in scroll.scrollTo("welcome-heading", anchor: .top) }
                .onChange(of: message) { _, value in
                    if value != nil { scroll.scrollTo("welcome-heading", anchor: .top) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if step == .tasks || step == .pace {
                    VStack(spacing: 0) {
                        if step == .tasks {
                            Button("Continue") { step = .pace }
                                .buttonStyle(PartyButtonStyle()).disabled(canEditStarterTasks && starterIntervals.isEmpty)
                                .accessibilityIdentifier("welcome-task-continue")
                        } else {
                            Button("Save my setup", action: saveSetup)
                                .buttonStyle(PartyButtonStyle()).accessibilityIdentifier("welcome-save")
                        }
                    }.frame(maxWidth: 512).padding(.horizontal, 24).padding(.vertical, 10)
                        .frame(maxWidth: .infinity).background(PartyTheme.cream)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step == .tasks || step == .pace {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.left") {
                            message = nil
                            step = step == .pace ? .tasks : .welcome
                        }
                    }
                }
            }
            .sheet(isPresented: $showHousehold) {
                NavigationStack {
                    Form { HouseholdSharingView() }
                        .scrollContentBackground(.hidden).background(PartyTheme.cream)
                        .navigationTitle("Your household").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showHousehold = false }.disabled(cloud.busy)
                            }
                        }
                }.interactiveDismissDisabled(cloud.busy)
            }
        }
        .tint(PartyTheme.coral).foregroundStyle(PartyTheme.ink)
        .environment(\.colorScheme, .light)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var heading: some View {
        switch step {
        case .welcome:
            ZStack {
                RoundedRectangle(cornerRadius: 30).fill(PartyTheme.lilac)
                HStack(spacing: 0) {
                    StickerArtwork(imageName: "sticker-laundry-rave-01", size: 72).rotationEffect(.degrees(-12))
                    StickerArtwork(imageName: "sticker-cosmic-house-party-02", size: 120)
                    StickerArtwork(imageName: "sticker-kitchen-disco-01", size: 72).rotationEffect(.degrees(12))
                }.frame(maxWidth: .infinity)
            }.frame(height: 136).accessibilityHidden(true)
            PartyHeading(eyebrow: "Cleaning Party", title: "A little time. A little magic.",
                         subtitle: "Start with one useful thing. Keep the time you give and collect a little joy along the way.")
        case .tasks:
            PartyHeading(eyebrow: "Step 1 of 3", title: "Make a little list.",
                         subtitle: "Start with the chores that help your home feel easier to live in.")
        case .pace:
            PartyHeading(eyebrow: "Step 2 of 3", title: "Set your own pace.",
                         subtitle: "Choose what feels doable on an ordinary day. You can change it any time.")
        case .ready:
            PartyHeading(eyebrow: "Step 3 of 3", title: "You’re ready to party.",
                         subtitle: "Try your first suggestion whenever you feel ready.")
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            if cloud.pendingInvitation != nil {
                Button("Open household invitation", systemImage: "person.2.fill") { showHousehold = true }
                    .buttonStyle(PartyButtonStyle())
            }
            if cloud.pendingInvitation == nil {
                Button("Set up my first party", action: begin)
                    .buttonStyle(PartyButtonStyle()).accessibilityIdentifier("welcome-setup")
            } else {
                Button("Set up my first party", action: begin)
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("welcome-setup")
            }
            Button("Quick start") { _ = store.quickStartFirstParty(); onFinish() }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("start-local")
            Link("Privacy policy", destination: PartyPublicLinks.privacy).font(.footnote).frame(minHeight: 44)
        }
    }

    private var tasks: some View {
        VStack(alignment: .leading, spacing: 16) {
            if canEditStarterTasks {
                DisclosureGroup("Choose chores and timing", isExpanded: $showStarterTasks) {
                    ForEach(SeedTasks.all) { task in starterRow(task) }
                }.font(.headline).partyCard()
                Text("\(starterIntervals.count) starter tasks selected. Add and edit chores any time in Tasks.")
                    .font(.subheadline)
            } else {
                Label("Your current task list is ready to use.", systemImage: "checklist").partyCard()
            }
        }
    }

    private func starterRow(_ task: HouseholdTask) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { starterIntervals[task.id] != nil }, set: { included in
                starterIntervals[task.id] = included ? (task.frequencyDays ?? 0) : nil
            })) {
                Label { Text(task.name) } icon: { PartyIcon(symbol: task.symbol, size: 36) }
            }.frame(minHeight: 44).accessibilityIdentifier("welcome-task-\(task.id)")
            if let interval = starterIntervals[task.id] {
                let choices = Set([0, 1, 2, 3, 7, 14, 30, 90, interval]).sorted()
                Menu {
                    Picker("Suggested rhythm for \(task.name)", selection: Binding(get: { starterIntervals[task.id] ?? 0 }, set: { starterIntervals[task.id] = $0 })) {
                        ForEach(choices, id: \.self) { Text(intervalTitle($0)).tag($0) }
                    }
                } label: {
                    Label(intervalTitle(interval), systemImage: "chevron.up.chevron.down")
                        .font(.subheadline).frame(minHeight: 44)
                }.accessibilityLabel("Suggested rhythm for \(task.name)").accessibilityValue(intervalTitle(interval))
            }
        }.padding(.top, 8)
    }

    private func intervalTitle(_ days: Int) -> String {
        switch days {
        case 0: "Whenever useful"
        case 1: "Every day"
        case 7: "Weekly"
        default: "Every \(days) days"
        }
    }

    private var pace: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    ForEach(PartySize.allCases.flatMap(\.minutes), id: \.self) { option in
                        Button { minutes = option } label: {
                            if option == minutes { Label("\(option) min", systemImage: "checkmark") }
                            else { Text("\(option) min") }
                        }
                    }
                } label: {
                    preferenceLabel("Default party length", value: "\(minutes) min")
                }.accessibilityLabel("Default party length").accessibilityValue("\(minutes) min")
                    .accessibilityIdentifier("welcome-duration")
                Menu {
                    ForEach(PartyClockPresentation.allCases, id: \.rawValue) { option in
                        Button { clock = option.rawValue } label: {
                            if option.rawValue == clock { Label(option.title, systemImage: "checkmark") }
                            else { Text(option.title) }
                        }
                    }
                } label: {
                    preferenceLabel("Timer display", value: (PartyClockPresentation(rawValue: clock) ?? .countdown).title)
                }
                Toggle("Quiet rewards", isOn: $quietRewards).frame(minHeight: 44).accessibilityIdentifier("welcome-quiet")
                Text("Quiet rewards still save your stickers and points.").font(.footnote)
            }.partyCard()
            DisclosureGroup("Music and reminders", isExpanded: $showExtras) {
                VStack(alignment: .leading, spacing: 12) {
                    PartyAudioControls(draft: $preferences)
                    Divider()
                    PartyReminderControls(draft: $preferences)
                }.padding(.vertical, 12)
            }.partyCard()
        }
    }

    private func preferenceLabel(_ title: String, value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(PartyTheme.ink)
                Text(value).font(.subheadline)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
        }.frame(minHeight: 44).contentShape(Rectangle())
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let item = store.candidates(size: partySize, minutes: minutes, effort: lightEffort ? .lightPhysical : nil).first {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { PartyIcon(symbol: item.symbol); firstTask(item) }
                    VStack(alignment: .leading, spacing: 12) { PartyIcon(symbol: item.symbol); firstTask(item) }
                }.partyCard()
            }
            Button("Go to Home", action: onFinish)
                .buttonStyle(PartyButtonStyle()).accessibilityIdentifier("welcome-finish")
            Button(cloud.pendingInvitation != nil ? "Open household invitation" : "Set up household sharing", systemImage: "person.2.fill") {
                showHousehold = true
            }.font(.headline).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("welcome-sharing")
            Text(cloud.connected ? "Your household is connected." : "Sharing is optional and uses iCloud. You can also set it up later in Settings.")
                .font(.footnote).frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func firstTask(_ item: PartyItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FIRST SUGGESTION").font(.caption.bold()).tracking(1)
            Text(item.title).font(.title3.bold())
            Text("About \(item.estimateMinutes) min").font(.subheadline)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func begin() {
        if step == .welcome {
            starterIntervals = Dictionary(uniqueKeysWithValues: SeedTasks.all.map { ($0.id, $0.frequencyDays ?? 0) })
            preferences = store.settings
            minutes = PartySize.allCases.contains { $0.minutes.contains(savedMinutes) } ? savedMinutes : 5
            clock = savedClock
            quietRewards = savedQuietRewards
        }
        step = .tasks
    }

    private func saveSetup() {
        guard preferences.hasValidAudioURL else {
            message = "Enter a full link starting with http or https, or leave the link empty."
            showExtras = true
            return
        }
        let reminderSettingsChanged = preferences != store.settings && (preferences.remindersEnabled || store.settings.remindersEnabled)
        let intervals = canEditStarterTasks ? starterIntervals : nil
        guard store.applyWelcomeSetup(starterIntervals: intervals, preferences: preferences) else {
            message = store.notice ?? "Your household is paused. You can continue later or finish recovering the connection in Settings."
            return
        }
        store.setPartySize(partySize)
        store.setPartyMinutes(minutes)
        store.setLightEffortOnly(lightEffort)
        UserDefaults.standard.set(true, forKey: PartyLocalKeys.setupCompleted)
        savedSize = partySize.rawValue
        savedMinutes = minutes
        savedClock = clock
        savedQuietRewards = quietRewards
        message = nil
        step = .ready
        if reminderSettingsChanged {
            let settings = store.settings
            Task {
                do {
                    let scheduled = try await ReminderService.schedule(settings: settings, lastActivity: store.meaningfulActivityAt)
                    if !scheduled {
                        message = "To receive reminders, allow Cleaning Party notifications in device Settings."
                    }
                } catch {
                    message = "Setup is saved. You can retry scheduling your reminder in Settings."
                }
            }
        }
    }
}
