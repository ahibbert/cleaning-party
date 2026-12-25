import SwiftUI
import MessageUI

struct TaskGroupsView: View {
    @EnvironmentObject private var store: PartyStore
    @EnvironmentObject private var cloud: CloudSync
    @AppStorage("cleaningParty.groupMemberName") private var memberName = ""
    @State private var editing: GroupTemplateDraft?
    @State private var selectedParty: UUID?
    @State private var errorMessage: String?
    @State private var busy = false
    @State private var showAllHistory = false

    private var nameReady: Bool { !memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PartyHeading(eyebrow: "A little together", title: "Task groups", subtitle: "Save a collection, then start a fresh shared party whenever it suits you.")
                memberNameCard
                if !cloud.connected {
                    Label("Parties stay on this device until you connect a household in Settings.", systemImage: "iphone")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !store.groupState.activeParties.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("IN PROGRESS").font(.caption.weight(.heavy)).tracking(1.2)
                        ForEach(store.groupState.activeParties) { party in
                            NavigationLink { GroupPartyView(partyID: party.id) } label: { activePartyCard(party) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                HStack {
                    Text("YOUR GROUPS").font(.caption.weight(.heavy)).tracking(1.2)
                    Spacer()
                    Button("New group", systemImage: "plus") { editing = GroupTemplateDraft() }
                        .accessibilityIdentifier("newTaskGroup")
                }
                if store.groupState.templates.isEmpty {
                    Text("Add a group of tasks you like to do together. Each start makes a new run.").font(.subheadline).partyCard()
                }
                ForEach(store.groupState.templates) { template in
                    templateCard(template)
                }
                if !history.isEmpty {
                    Text("RECENT HISTORY").font(.caption.weight(.heavy)).tracking(1.2).padding(.top, 6)
                    ForEach(showAllHistory ? history : Array(history.prefix(8))) { party in historyCard(party) }
                    if history.count > 8 { Button(showAllHistory ? "Show recent only" : "Show all \(history.count) parties") { showAllHistory.toggle() }.frame(minHeight: 44).accessibilityIdentifier("toggleGroupHistory") }
                }
                if cloud.busy { Label("Household sync is in progress. You can retry when it finishes.", systemImage: "arrow.triangle.2.circlepath").font(.footnote).foregroundStyle(.secondary) }
                if let errorMessage { Text(errorMessage).font(.footnote).foregroundStyle(PartyTheme.coralText).accessibilityIdentifier("groupActionError") }
            }.partyPage()
        }
        .background(PartyTheme.cream)
        .navigationTitle("Task groups")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.groupMemberID) { _, _ in
            editing = nil
            selectedParty = nil
        }
        .onAppear { cloud.browsingGroups = true }
        .onDisappear { cloud.browsingGroups = false }
        .sheet(item: $editing) { draft in
            NavigationStack { GroupTemplateEditor(template: draft.template) }
        }
        .sheet(isPresented: Binding(get: { selectedParty != nil }, set: { if !$0 { selectedParty = nil } })) {
            if let id = selectedParty { NavigationStack { GroupPartyView(partyID: id) } }
        }
        .alert("Couldn’t update the group party", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "Try again when the household connection is ready.") }
    }

    private var history: [GroupParty] { store.groupState.parties.filter { !$0.isActive }.sorted { ($0.endedAt ?? $0.startedAt) > ($1.endedAt ?? $1.startedAt) } }

    private var memberNameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUR NAME FOR SHARED PARTIES").font(.caption.weight(.heavy))
            TextField("Name", text: $memberName).textContentType(.givenName).accessibilityIdentifier("groupMemberName")
            Text("Saved on this device. It appears beside tasks you complete.").font(.caption).foregroundStyle(.secondary)
        }.partyCard()
    }

    private func activePartyCard(_ party: GroupParty) -> some View {
        let done = party.effectiveCompletions.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack { Label(party.name, systemImage: "person.2.fill").font(.headline); Spacer(); Text("Join or resume ›").font(.caption.weight(.semibold)) }
            Text("Started by \(party.starter.name) · \(done) of \(party.items.count) done")
                .font(.subheadline).foregroundStyle(.secondary)
        }.foregroundStyle(PartyTheme.ink).partyCard().accessibilityIdentifier("activeGroup-\(party.id.uuidString)")
    }

    private func templateCard(_ template: TaskGroupTemplate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(template.name).font(.title3.bold())
                Spacer()
                Button("Edit") { editing = GroupTemplateDraft(template: template) }.accessibilityLabel("Edit \(template.name)")
            }
            let selected = store.availableGroupTasks(template)
            Text(selected.map(\.name).joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            if selected.count < template.taskIDs.count {
                Text("Some tasks are no longer available. Edit this group before starting.").font(.caption)
            }
            if template == TaskGroupTemplate.weekly { Text("Suggested extra weekly cleaning tasks: floor trash, floor items, and upstairs floors. Edit these proposals to suit your home.").font(.caption).foregroundStyle(.secondary) }
            if let running = store.groupState.activeParty(for: template.id) {
                NavigationLink { GroupPartyView(partyID: running.id) } label: {
                    Label("Open active party · \(running.effectiveCompletions.count) of \(running.items.count) done", systemImage: "arrow.turn.down.right")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.accessibilityIdentifier("openGroup-\(template.id.uuidString)")
            } else {
                Button { start(template) } label: {
                    Label("Start \(template.name)", systemImage: "sparkles").frame(maxWidth: .infinity, minHeight: 48)
                }.buttonStyle(PartyButtonStyle()).disabled(!nameReady || store.lifecycleMutationBlocked || cloud.busy || busy || selected.isEmpty || selected.count != template.taskIDs.count)
                    .accessibilityIdentifier("startGroup-\(template.id.uuidString)")
                Button { start(template, scope: .bite) } label: {
                    Label("Start with smaller pieces", systemImage: "scissors").frame(maxWidth: .infinity, minHeight: 44)
                }.font(.headline).disabled(!nameReady || store.lifecycleMutationBlocked || cloud.busy || busy || selected.isEmpty || selected.count != template.taskIDs.count)
                    .accessibilityIdentifier("startGroupBites-\(template.id.uuidString)")
            }
        }.partyCard()
    }

    private func historyCard(_ party: GroupParty) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink { GroupPartyView(partyID: party.id, showsHistory: true) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(party.name).font(.headline)
                    Text("\(party.effectiveCompletions.count) of \(party.items.count) tasks · \((party.endedAt ?? party.startedAt).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
            if store.groupState.activeParty(for: party.groupID) == nil {
                Button { rerun(party) } label: {
                    Label("Run it again", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.disabled(!nameReady || store.lifecycleMutationBlocked || cloud.busy || busy)
                    .accessibilityIdentifier("rerunGroup-" + party.id.uuidString)
            }
        }.foregroundStyle(PartyTheme.ink).partyCard().accessibilityIdentifier("groupHistory-" + party.id.uuidString)
    }

    private func rerun(_ party: GroupParty) {
        guard !busy, !cloud.busy, !store.lifecycleMutationBlocked, nameReady else { return }
        let startingMemberID = store.groupMemberID
        busy = true; errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let fresh = try await cloud.performGroup(.rerun(sourcePartyID: party.id), name: cleanName, store: store)
                guard store.groupMemberID == startingMemberID else { return }
                guard fresh.isActive else {
                    errorMessage = "That party has wrapped up. See history below or start a fresh party."
                    return
                }
                selectedParty = fresh.id // Opens the new run; its Invite button is the optional heads-up.
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func start(_ template: TaskGroupTemplate, scope: TaskScope = .full) {
        guard !busy, !cloud.busy, !store.lifecycleMutationBlocked, nameReady,
              store.groupState.templates.contains(where: { $0.id == template.id }) else { return }
        let startingMemberID = store.groupMemberID
        busy = true; errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let party = try await cloud.performGroup(.start(groupID: template.id), name: cleanName, store: store, scope: scope)
                guard store.groupMemberID == startingMemberID else { return }
                guard party.isActive, store.groupState.activeParty(for: template.id)?.id == party.id else {
                    errorMessage = "That party has wrapped up. See history below or start a fresh party."
                    return
                }
                selectedParty = party.id // An existing winner opens with its Join action.
            } catch { errorMessage = error.localizedDescription }
        }
    }
    private var cleanName: String { String(memberName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50)) }
}

private struct GroupTemplateDraft: Identifiable {
    let id = UUID()
    var template: TaskGroupTemplate
    init(template: TaskGroupTemplate = TaskGroupTemplate(id: UUID(), name: "", taskIDs: [], updatedAt: Date())) { self.template = template }
}

private struct GroupTemplateEditor: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dismiss) private var dismiss
    let template: TaskGroupTemplate
    @State private var name: String
    @State private var taskIDs: [String]
    @State private var error: String?
    @State private var saving = false
    @State private var deleting = false
    private var missing: [String] { taskIDs.filter { id in !store.groupChoices.contains(where: { $0.id == id }) } }
    private var selected: Set<String> { Set(taskIDs) }
    init(template: TaskGroupTemplate) { self.template = template; _name = State(initialValue: template.name); _taskIDs = State(initialValue: template.taskIDs) }

    var body: some View {
        Form {
            Section("Name your group") { TextField("Group name", text: $name).accessibilityIdentifier("groupName") }
            if !missing.isEmpty {
                Section("No longer available") {
                    ForEach(missing, id: \.self) { id in
                        let title = store.tasks.first { $0.id == id }?.name ?? SeedTasks.all.first { $0.id == id }?.name ?? "Removed task"
                        Button("Remove " + title) { taskIDs.removeAll { $0 == id } }
                    }
                }
            }
            Section("Tasks in this group") {
                ForEach(store.groupChoices) { task in
                    Button {
                        if selected.contains(task.id) { taskIDs.removeAll { $0 == task.id } }
                        else { taskIDs.append(task.id) }
                    } label: {
                        HStack { Text(task.name).foregroundStyle(PartyTheme.ink); Spacer(); Image(systemName: selected.contains(task.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(selected.contains(task.id) ? PartyTheme.coralText : Color.secondary) }
                    }.buttonStyle(.plain).accessibilityIdentifier("groupTask-\(task.id)")
                }
            }
            if !template.name.isEmpty {
                Section {
                    Button("Remove group", role: .destructive) { deleting = true }
                        .confirmationDialog("Remove this group? Your tasks, active parties and history will stay.", isPresented: $deleting, titleVisibility: .visible) {
                            Button("Remove group", role: .destructive) {
                                if store.removeGroup(id: template.id) { dismiss() } else { error = "This group has changed. Reopen it to try again." }
                            }
                        }
                }
            }
            if let error { Section { Text(error).foregroundStyle(PartyTheme.coralText) } }
            Section { Text("Tasks remain available on their own. Each party keeps the task snapshot it started with.").font(.footnote) }
        }
        .scrollContentBackground(.hidden).background(PartyTheme.cream)
        .navigationTitle(template.name.isEmpty ? "New group" : "Edit group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saving = true
                    let existingID = template.name.isEmpty ? nil : template.id
                    let ok = store.saveGroup(id: existingID, name: name.trimmingCharacters(in: .whitespacesAndNewlines), taskIDs: taskIDs)
                    saving = false
                    if ok { dismiss() } else { error = store.notice ?? "Check the group name and tasks, then try again." }
                }.disabled(saving || store.lifecycleMutationBlocked || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || taskIDs.isEmpty || !missing.isEmpty || taskIDs.count > 30)
                    .accessibilityIdentifier("saveGroup")
            }
        }
    }
}

struct GroupPartyView: View {
    @EnvironmentObject private var store: PartyStore
    @EnvironmentObject private var cloud: CloudSync
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cleaningParty.groupMemberName") private var memberName = ""
    let partyID: UUID
    var showsHistory = false
    @State private var busy = false
    @State private var showEndConfirmation = false
    @State private var showInvite = false
    @State private var showCelebration = false
    @State private var rerunPartyID: UUID?
    @State private var actionError: String?

    @State private var openingMemberID: String?
    private var party: GroupParty? {
        guard openingMemberID == nil || openingMemberID == store.groupMemberID else { return nil }
        return store.groupState.parties.first(where: { $0.id == partyID })
    }
    private var isMember: Bool { party?.members.contains(where: { $0.id == store.groupMemberID }) ?? false }
    private var cleanName: String { String(memberName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50)) }
    private var actionName: String { cleanName.isEmpty ? (party?.members.first(where: { $0.id == store.groupMemberID })?.name ?? "") : cleanName }

    var body: some View {
        Group {
            if let party {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PartyHeading(eyebrow: party.isActive ? "A shared little rhythm" : "Saved in your history", title: party.name, subtitle: party.isActive ? "One checklist for everyone in this party." : "This party’s task snapshot and progress are kept here.")
                        HStack { Label("Started by \(party.starter.name)", systemImage: "person.fill"); Spacer(); Text("\(party.effectiveCompletions.count) / \(party.items.count) done") }.font(.subheadline).partyCard()
                        if party.isActive && !isMember {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("YOUR NAME FOR THIS PARTY").font(.caption.weight(.heavy))
                                TextField("Name", text: $memberName).textContentType(.givenName).accessibilityIdentifier("groupMemberName")
                            }.partyCard()
                            Button { perform(.join(partyID: party.id)) } label: { Label("Join this party", systemImage: "person.badge.plus").frame(maxWidth: .infinity, minHeight: 50) }
                                .buttonStyle(PartyButtonStyle()).disabled(busy || cloud.busy || store.lifecycleMutationBlocked || cleanName.isEmpty)
                                .accessibilityIdentifier("joinGroupParty")
                        }
                        if party.isActive && party.starter.id == store.groupMemberID && cloud.connected && MFMessageComposeViewController.canSendText() {
                            Button { showInvite = true } label: { Label("Invite privately in Messages", systemImage: "message").frame(maxWidth: .infinity, minHeight: 46) }
                                .disabled(!cloud.connected || !MFMessageComposeViewController.canSendText()).accessibilityIdentifier("inviteGroupParty")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("THE CHECKLIST").font(.caption.weight(.heavy)).tracking(1.2)
                            ForEach(party.items) { item in checklistRow(item, party: party) }
                        }
                        if !party.isActive {
                            DoneTogetherCard(party: party)
                            if store.groupState.activeParty(for: party.groupID) == nil {
                                if actionName.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("YOUR NAME FOR SHARED PARTIES").font(.caption.weight(.heavy))
                                        TextField("Name", text: $memberName).textContentType(.givenName).accessibilityIdentifier("groupMemberName")
                                    }.partyCard()
                                }
                                Button { rerun() } label: { Label("Run it again", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 48) }
                                    .buttonStyle(PartyButtonStyle()).disabled(busy || cloud.busy || store.lifecycleMutationBlocked || actionName.isEmpty)
                                    .accessibilityIdentifier("rerunGroupParty")
                            }
                        }
                        if party.isActive && isMember {
                            Button("End this party early", role: .destructive) { showEndConfirmation = true }
                                .frame(maxWidth: .infinity, minHeight: 44).disabled(busy || cloud.busy || store.lifecycleMutationBlocked).accessibilityIdentifier("endGroupParty")
                        }
                        if let actionError { Text(actionError).font(.footnote).foregroundStyle(PartyTheme.coralText).accessibilityIdentifier("groupPartyError") }
                    }.partyPage()
                }.background(PartyTheme.cream)
                    .navigationTitle(party.isActive ? "Group party" : "Party history")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.accessibilityIdentifier("closeGroupParty") } }
                    .confirmationDialog("End this party? Progress so far will stay in history.", isPresented: $showEndConfirmation, titleVisibility: .visible) {
                        Button("End party", role: .destructive) { perform(.end(partyID: party.id)) }
                        Button("Keep going", role: .cancel) { }
                    }
                    .sheet(isPresented: $showCelebration) { GroupPartyCelebration(party: party) }
                    .sheet(isPresented: Binding(get: { rerunPartyID != nil }, set: { if !$0 { rerunPartyID = nil } })) {
                        if let id = rerunPartyID { NavigationStack { GroupPartyView(partyID: id) } }
                    }
                    .sheet(isPresented: $showInvite) { MessageComposer(message: "\(party.starter.name) started \(party.name) — join us in Cleaning Party!") }
            } else {
                ContentUnavailableView("Party no longer available", systemImage: "person.2.slash", description: Text("The household changed. Return to Task groups and refresh the current list."))
                    .navigationTitle("Task groups")
            }
        }
        .overlay { if busy { ProgressView("Syncing shared party…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .onChange(of: party?.isComplete) { wasComplete, isComplete in
            guard wasComplete == false, isComplete == true, party?.endedAt != nil, isMember, !showsHistory else { return }
            showCelebration = true
        }
        .onAppear { if openingMemberID == nil { openingMemberID = store.groupMemberID } }
        .onChange(of: store.groupMemberID) { _, _ in actionError = "The household changed. Return to Task groups to open its current party." }
        .alert("Couldn’t update the party", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "Try again when the household connection is ready.") }
    }

    @ViewBuilder private func checklistRow(_ item: PartyItem, party: GroupParty) -> some View {
        let check = party.effectiveCompletions[item.taskID]
        let pause = party.currentPause(for: item.taskID)
        let pauseMemberName = pause.flatMap { p in party.members.first(where: { $0.id == p.memberID })?.name }
        let canAct = party.isActive && isMember && check == nil
        let canUntick = (check.map { $0.member.id == store.groupMemberID } ?? false) && (party.isActive || party.isComplete)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: check == nil ? "circle" : "checkmark.circle.fill").font(.title3).foregroundStyle(check == nil ? PartyTheme.coral : PartyTheme.mint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.headline).foregroundStyle(PartyTheme.ink)
                if let check { Text("Done by \(check.member.name) · \(check.completedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
                else if let pause {
                    Text("Paused here — step \(pause.stepIndex + 1) of \(max(1, item.steps.count)), by \(pauseMemberName ?? "a member")").font(.caption).foregroundStyle(.secondary)
                } else if !item.firstAction.isEmpty {
                    Text("First: \(item.firstAction)").font(.subheadline).foregroundStyle(.secondary)
                }
                if !item.steps.isEmpty {
                    DisclosureGroup("Steps") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.steps.enumerated()), id: \.offset) { index, step in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(index + 1). \(step)").font(.subheadline).foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    if party.isActive && isMember && check == nil && pause == nil {
                                        Button("Pause here") { perform(.pauseHere(partyID: party.id, taskID: item.taskID, stepIndex: index)) }
                                            .font(.caption).disabled(busy || cloud.busy || store.lifecycleMutationBlocked)
                                            .accessibilityIdentifier("pauseGroupTask-\(item.taskID)-\(index)")
                                    }
                                }
                            }
                        }.padding(.top, 4)
                    }.font(.subheadline)
                }
                if party.isActive && isMember && check == nil && pause != nil {
                    Button("Resume") { perform(.resumeItem(partyID: party.id, taskID: item.taskID)) }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                        .disabled(busy || cloud.busy || store.lifecycleMutationBlocked)
                        .accessibilityIdentifier("resumeGroupTask-\(item.taskID)")
                }
                if canUntick {
                    Button("Undo my tick") { perform(.uncomplete(partyID: party.id, taskID: item.taskID)) }
                        .font(.subheadline).frame(minHeight: 44)
                        .disabled(busy || cloud.busy || store.lifecycleMutationBlocked)
                        .accessibilityIdentifier("uncompleteGroupTask-\(item.taskID)")
                }
            }
            Spacer(minLength: 0)
            if canAct {
                Button("Done") { complete(item, party: party) }.buttonStyle(.borderedProminent).tint(PartyTheme.coralText).accessibilityLabel("Complete \(item.title)").disabled(busy || cloud.busy || store.lifecycleMutationBlocked).accessibilityIdentifier("completeGroupTask-\(item.taskID)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(item.title), \(check.map { "done by \($0.member.name)" } ?? "not complete")")
    }

    private func complete(_ item: PartyItem, party original: GroupParty) {
        guard !busy, !cloud.busy, store.groupState.activeParty(for: original.groupID)?.id == original.id,
              store.groupState.activeParty(for: original.groupID)?.completions[item.taskID] == nil else { return }
        perform(.complete(partyID: original.id, taskID: item.taskID))
    }

    private func rerun() {
        guard !busy, !cloud.busy, !store.lifecycleMutationBlocked, let old = party, !old.isActive, !actionName.isEmpty else { return }
        let actingMemberID = store.groupMemberID
        busy = true; actionError = nil
        Task {
            defer { busy = false }
            do {
                let fresh = try await cloud.performGroup(.rerun(sourcePartyID: old.id), name: actionName, store: store)
                guard store.groupMemberID == actingMemberID else { return }
                if fresh.id != old.id, fresh.isActive { rerunPartyID = fresh.id }
            } catch { actionError = error.localizedDescription }
        }
    }

    private func perform(_ action: GroupAction) {
        guard !busy, !cloud.busy, !store.lifecycleMutationBlocked, let old = party else { return }
        let actingMemberID = store.groupMemberID
        busy = true; actionError = nil
        Task {
            defer { busy = false }
            do {
                _ = try await cloud.performGroup(action, name: actionName, store: store)
                guard store.groupMemberID == actingMemberID,
                      store.groupState.parties.contains(where: { $0.id == partyID && $0.id == old.id }) else { return }
            } catch { actionError = error.localizedDescription }
        }
    }
}

private struct GroupPartyCelebration: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage(PartyLocalKeys.reduceMotion) private var appReduceMotion = false
    @AppStorage(PartyLocalKeys.quietRewards) private var quietRewards = false
    let party: GroupParty
    @State private var appeared = false
    private var reduced: Bool { systemReduceMotion || appReduceMotion }
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                PartyIcon(symbol: quietRewards ? "heart.fill" : "party.popper.fill", index: 1).scaleEffect(appeared && !quietRewards ? 1.2 : 1).animation(reduced ? nil : .spring(duration: 0.5), value: appeared).padding(20)
                PartyHeading(eyebrow: "That’s a wrap", title: quietRewards ? "Time well given." : "Look at you,\nparty stars!", subtitle: "You made a little space for home, together.")
                DoneTogetherCard(party: party)
                Button("Back to the party") { dismiss() }.buttonStyle(PartyButtonStyle())
            }.partyPage()
        }.background(PartyTheme.cream).onAppear { appeared = true }
    }
}

struct DoneTogetherCard: View {
    let party: GroupParty
    @EnvironmentObject private var store: PartyStore
    var body: some View {
        let summary = party.summary(style: store.settings.wrapUpStyleMode)
        VStack(alignment: .leading, spacing: 10) {
            Label(summary.isComplete ? "Done together" : "Wrapped up together", systemImage: "person.2.fill").font(.headline)
            switch summary.style {
            case .attributed:
                Text(headline(summary)).font(.subheadline).foregroundStyle(.secondary)
                ForEach(summary.tallies) { tally in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(tally.member.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(tally.count) \(tally.count == 1 ? "task" : "tasks")").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text(tally.entries.map(\.title).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .namesNoTotals:
                Text(summary.memberNamesSentence).font(.subheadline).foregroundStyle(.secondary)
                if !summary.orderedTaskTitles.isEmpty {
                    Text(summary.orderedTaskTitles.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            case .collectiveOnly:
                Text("We cleaned together.").font(.subheadline).foregroundStyle(.secondary)
                if !summary.orderedTaskTitles.isEmpty {
                    Text(summary.orderedTaskTitles.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            ShareLink("Share the wrap-up", item: summary.shareText).font(.subheadline.weight(.semibold))
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(PartyTheme.ink).partyCard()
    }
    private func headline(_ summary: GroupPartySummary) -> String {
        var text = "\(summary.completedTasks) of \(summary.totalTasks) tasks done"
        if let elapsed = summary.elapsedText { text += " · \(elapsed)" }
        return text
    }
}

private struct MessageComposer: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let message: String
    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let composer = MFMessageComposeViewController()
        composer.body = message
        composer.messageComposeDelegate = context.coordinator
        return composer
    }
    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) { }
    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }
    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) { dismiss() }
    }
}

struct GroupHomeResumeSection: View {
    @EnvironmentObject private var store: PartyStore
    var body: some View {
        if !store.groupState.activeParties.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("GROUP PARTIES IN PROGRESS").font(.caption.weight(.heavy)).tracking(1.2)
                ForEach(store.groupState.activeParties) { party in
                    NavigationLink { GroupPartyView(partyID: party.id) } label: {
                        Label("\(party.name) · \(party.effectiveCompletions.count) of \(party.items.count) done", systemImage: "person.2.fill")
                            .font(.headline).foregroundStyle(PartyTheme.ink).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).partyCard()
                    }.buttonStyle(.plain).accessibilityIdentifier("homeGroup-\(party.id.uuidString)")
                }
            }
        }
    }
}
