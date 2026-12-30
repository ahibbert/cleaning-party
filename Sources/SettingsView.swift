import SwiftUI
import UIKit
import UserNotifications

struct PartySettingsView: View {
    @EnvironmentObject private var store: PartyStore
    @EnvironmentObject private var cloud: CloudSync
    @State private var draft = PartySettings()
    @State private var reminderNotice: String?
    @State private var audioNotice: String?
    @State private var notificationsDenied = false
    @State private var loadedDraft = false
    @FocusState private var audioURLFocused: Bool
    var body: some View {
        Form {
            Section { PartyHeading(eyebrow: "Make yourself at home", title: "Your party,\nyour way.") }.listRowBackground(Color.clear)
            if cloud.hasDamagedConnection || cloud.pendingLifecycleAction != nil { HouseholdSharingView() }
            PersonalPartyPreferencesSection()
            Section {
                PartyAudioControls(draft: $draft, audioURLFocused: $audioURLFocused)
                if let audioNotice { Text(audioNotice).font(.footnote).foregroundStyle(PartyTheme.coralText) }
            } header: { Text("Party audio") } footer: { Text("Your audio choices save as you change them. A valid http or https link opens in its app or browser.") }.disabled(store.lifecycleMutationBlocked)
            Section {
                PartyReminderControls(draft: $draft)
                if notificationsDenied && draft.remindersEnabled {
                    Link("Allow notifications in Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                        .accessibilityIdentifier("notificationsSettingsLink")
                }
            } header: { Text("Optional reminders") } footer: { Text("A local notification after a quiet spell. Completing a party schedules the next nudge. No partner activity notifications.") }.disabled(store.lifecycleMutationBlocked)
            if let reminderNotice { Section { Text(reminderNotice).font(.footnote) } }
            CollectionPreferencesSection().disabled(store.lifecycleMutationBlocked)
            WrapUpStyleSection().disabled(store.lifecycleMutationBlocked)
            if !cloud.hasDamagedConnection && cloud.pendingLifecycleAction == nil { HouseholdSharingView() }
            HouseholdDataSection()
            PartyHelpSection()
        }.scrollContentBackground(.hidden).background(PartyTheme.cream).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .onAppear { if !loadedDraft { draft = store.settings; loadedDraft = true } }
            .task {
                notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
            }
            .onChange(of: draft.audio) { _, value in persistAudio(value) }
            .onChange(of: audioURLFocused) { _, focused in if !focused { persistAudioURL(showValidation: true) } }
            .onChange(of: draft.remindersEnabled) { _, _ in persistReminderSettings() }
            .onChange(of: draft.reminderDays) { _, _ in persistReminderSettings() }
            .onChange(of: draft.reminderHour) { _, _ in persistReminderSettings() }
            .onChange(of: draft.reminderMinute) { _, _ in persistReminderSettings() }
            .onDisappear { persistAudioURL() }
    }

    private func persistAudio(_ audio: String) {
        guard loadedDraft, !store.lifecycleMutationBlocked else { return }
        var settings = store.settings
        guard settings.audio != audio else { return }
        settings.audio = audio
        store.updateSettings(settings)
        if store.notice != nil { audioNotice = store.notice }
    }

    private func persistAudioURL(showValidation: Bool = false) {
        guard loadedDraft, !store.lifecycleMutationBlocked else { return }
        guard draft.audioURL.isEmpty || draft.validatedAudioURL != nil else {
            if showValidation { audioNotice = "Use a complete http or https link, or leave the link empty. Your last valid link is kept." }
            return
        }
        var settings = store.settings
        guard settings.audioURL != draft.audioURL else { return }
        settings.audioURL = draft.audioURL
        store.updateSettings(settings)
        if store.notice != nil { audioNotice = store.notice }
        else { audioNotice = nil }
    }

    private func persistReminderSettings() {
        guard loadedDraft, !store.lifecycleMutationBlocked else { return }
        var settings = store.settings
        settings.remindersEnabled = draft.remindersEnabled
        settings.reminderDays = draft.reminderDays
        settings.reminderHour = draft.reminderHour
        settings.reminderMinute = draft.reminderMinute
        guard settings.remindersEnabled != store.settings.remindersEnabled || settings.reminderDays != store.settings.reminderDays || settings.reminderHour != store.settings.reminderHour || settings.reminderMinute != store.settings.reminderMinute else { return }
        store.updateSettings(settings)
        guard store.notice == nil else { reminderNotice = store.notice; return }
        scheduleReminderSettings(settings)
    }

    private func scheduleReminderSettings(_ settings: PartySettings) {
        let activity = store.meaningfulActivityAt
        Task { @MainActor in
            do {
                let granted = try await ReminderService.schedule(settings: settings, lastActivity: activity, pausedUntil: ReminderService.storedPause())
                guard store.settings.remindersEnabled == settings.remindersEnabled,
                      store.settings.reminderDays == settings.reminderDays,
                      store.settings.reminderHour == settings.reminderHour,
                      store.settings.reminderMinute == settings.reminderMinute else { return }
                reminderNotice = granted ? nil : "Preferences saved. Allow notifications in device Settings to receive reminders."
            } catch {
                guard store.settings.remindersEnabled == settings.remindersEnabled,
                      store.settings.reminderDays == settings.reminderDays,
                      store.settings.reminderHour == settings.reminderHour,
                      store.settings.reminderMinute == settings.reminderMinute else { return }
                reminderNotice = "Preferences saved, but the reminder could not be scheduled: \(error.localizedDescription)"
            }
        }
    }
}

struct PartyAudioControls: View {
    @Binding var draft: PartySettings
    var audioURLFocused: FocusState<Bool>.Binding? = nil
    @FocusState private var ownFocus: Bool
    private var linkFocus: FocusState<Bool>.Binding { audioURLFocused ?? $ownFocus }

    init(draft: Binding<PartySettings>, audioURLFocused: FocusState<Bool>.Binding? = nil) {
        _draft = draft
        self.audioURLFocused = audioURLFocused
    }

    var body: some View {
        Picker("Set the mood", selection: $draft.audio) { ForEach(["Music", "Podcast", "Quiet"], id: \.self) { Text($0) } }
        if draft.audio != "Quiet" {
            TextField("Playlist or podcast link", text: $draft.audioURL)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused(linkFocus).submitLabel(.done).onSubmit { linkFocus.wrappedValue = false }
        }
    }
}

struct PartyReminderControls: View {
    @Binding var draft: PartySettings

    var body: some View {
        Toggle("A gentle reminder", isOn: $draft.remindersEnabled)
        if draft.remindersEnabled {
            Stepper("After \(draft.reminderDays) quiet days", value: $draft.reminderDays, in: 1...365)
            DatePicker("At", selection: Binding(get: {
                Calendar.current.date(from: DateComponents(hour: draft.reminderHour, minute: draft.reminderMinute)) ?? Date()
            }, set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft.reminderHour = parts.hour ?? 19
                draft.reminderMinute = parts.minute ?? 0
            }), displayedComponents: .hourAndMinute)
        }
    }
}
