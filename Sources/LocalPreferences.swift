import SwiftUI

// Device-only choices. These keys never enter the shared household snapshot.
enum PartyClockPresentation: String, CaseIterable {
    case countdown, elapsed, quiet
    var title: String { switch self { case .countdown: "Time remaining"; case .elapsed: "Time given"; case .quiet: "Quiet clock" } }
}
struct PersonalPartyPreferencesSection: View {
    @AppStorage(PartyLocalKeys.clock) private var clock = PartyClockPresentation.countdown.rawValue
    @AppStorage(PartyLocalKeys.quietRewards) private var quietRewards = false
    @AppStorage(PartyLocalKeys.hidePoints) private var hidePoints = false
    @AppStorage(PartyLocalKeys.reduceMotion) private var reduceMotion = false
    @AppStorage(PartyLocalKeys.reminderSound) private var reminderSound = false
    var body: some View {
        Section {
            Picker("Timer display", selection: $clock) { ForEach(PartyClockPresentation.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
            Toggle("Quiet reward acknowledgement", isOn: $quietRewards)
            Toggle("Hide party points", isOn: $hidePoints)
            Toggle("Reduce motion in the app", isOn: $reduceMotion)
            Toggle("Reminder sound", isOn: $reminderSound)
            Text("These choices save automatically on this device. Quiet rewards still save every earned sticker and point. Hiding points keeps them counting quietly underneath. System Reduce Motion is always respected.").font(.caption)
        } header: { Text("Your pace and senses") }
    }
}
