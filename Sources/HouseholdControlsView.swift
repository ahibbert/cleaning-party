import SwiftUI

enum PartyPublicLinks {
    static let home = URL(string: "https://cleaning-party-marketing.yh6hvh5jr7.workers.dev")!
    static let privacy = home.appending(path: "privacy")
    static let support = home.appending(path: "support")
}

struct HouseholdDataSection: View {
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var store: PartyStore
    @State private var action: String?
    @State private var confirmation = false
    @State private var exportURL: URL?
    @State private var recoveryExportURL: URL?
    @State private var message: String?
    @State private var backups: [URL] = []
    @State private var backupToDelete: URL?
    var body: some View {
        Section {
            if store.savedHouseholdUnreadable {
                if store.unreadableSnapshotRecoveryAvailable {
                    Text("Your saved household could not be read, so a normal household export is unavailable. You can save a recovery file containing the original bytes. The file may be unreadable; retain it for recovery.")
                        .font(.footnote)
                    Button("Prepare unreadable household recovery file") {
                        do {
                            let folder = FileManager.default.temporaryDirectory.appending(path: "CleaningPartyExports", directoryHint: .isDirectory)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            let file = folder.appending(path: "Cleaning-Party-RECOVERY-UNREADABLE-" + UUID().uuidString + ".json")
                            try store.unreadableSnapshotRecoveryData().write(to: file, options: .atomic)
                            recoveryExportURL = file
                            message = "This recovery file contains the original saved bytes and may be unreadable. Keep it for recovery; your on-device household file was not changed."
                        } catch { message = "The recovery file could not be prepared: " + error.localizedDescription }
                    }.accessibilityIdentifier("export-household-recovery")
                    if let recoveryExportURL { ShareLink("Save or share recovery file", item: recoveryExportURL) }
                } else {
                    Text("Your saved household could not be read, so a normal household export is unavailable. The file could not be opened to copy its original bytes. Keep this device unchanged while you seek recovery.")
                        .font(.footnote)
                }
            } else {
                Button("Prepare a copy of my household") {
                    do {
                        let folder = FileManager.default.temporaryDirectory.appending(path: "CleaningPartyExports", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let file = folder.appending(path: "Cleaning-Party-" + UUID().uuidString + ".json")
                        try store.portableExportData().write(to: file, options: .atomic)
                        exportURL = file; message = "Your copy contains tasks, history and earned collection identities. It contains no account credentials or spendable sticker reservations."
                    } catch { message = "The copy could not be prepared: " + error.localizedDescription }
                }.accessibilityIdentifier("export-household")
                if let exportURL { ShareLink("Save or share household copy", item: exportURL) }
            }
            if let message { Text(message).font(.footnote) }
            if cloud.connected {
                Button("Disconnect this device") { choose("disconnect") }
                if cloud.isMember { Button("Leave shared household", role: .destructive) { choose("leave") } }
                if cloud.canInvite {
                    Button("Stop sharing my household") { choose("stopSharing") }
                    Button("Delete owned cloud household", role: .destructive) { choose("delete") }
                }
            } else if cloud.pendingLifecycleAction == nil {
                Button("Clear this local list and start fresh", role: .destructive) { choose("resetLocal") }
            }
            if store.active != nil { Text("Wrap up your party before most household changes. Recovering a damaged connection offers a separate backup and reset.").font(.caption) }
            NavigationLink("Retained local backups (\(backups.count))") {
                List {
                    Text("A copy is kept before joining, leaving or clearing a list. These backups stay on this device and are not uploaded as a new household. Exports you saved elsewhere are separate.").font(.footnote)
                    ForEach(backups, id: \.self) { file in
                        VStack(alignment: .leading) {
                            Text(backupDate(file), style: .date)
                            Text(backupDate(file), style: .time).font(.caption)
                            Button("Delete this local backup", role: .destructive) { backupToDelete = file }
                        }
                    }
                }.navigationTitle("Local backups")
            }
        } header: { Text("Your data and household") }
        footer: { Text("Export before deleting. Disconnect works locally while offline; leaving or cloud deletion needs a connection. Other people's downloaded copies and your exported files may remain. No separate Cleaning Party account is created.") }
        .onAppear { backups = cloud.retainedBackups() }
        .alert("Change this household?", isPresented: $confirmation) {
            Button(actionTitle, role: action == "stopSharing" ? nil : .destructive) {
                guard let action else { return }
                Task { await cloud.beginLifecycle(action); backups = cloud.retainedBackups() }
            }
            Button("Cancel", role: .cancel) { action = nil }
        } message: { Text(actionMessage) }
        .alert("Delete this local backup?", isPresented: Binding(get: { backupToDelete != nil }, set: { if !$0 { backupToDelete = nil } })) {
            Button("Delete backup", role: .destructive) {
                guard let file = backupToDelete else { return }
                do { try cloud.deleteRetainedBackup(file); backups = cloud.retainedBackups() }
                catch { message = error.localizedDescription }
                backupToDelete = nil
            }
            Button("Keep backup", role: .cancel) { backupToDelete = nil }
        } message: { Text("This removes only the selected backup on this device.") }
    }
    private func choose(_ value: String) { action = value; confirmation = true }
    private func backupDate(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
    private var actionTitle: String { switch action { case "leave": "Leave household"; case "delete": "Delete cloud household"; case "stopSharing": "Stop sharing"; case "resetLocal": "Clear local list"; default: "Disconnect device" } }
    private var actionMessage: String {
        switch action {
        case "delete": "This deletes your owned Cleaning Party cloud household, including tasks, history and collections, and removes members' access. A local backup is retained. Export a copy first if wanted. Other devices may retain downloaded copies."
        case "leave": "This removes your access to this shared household and starts a fresh local list. The owner's household is kept. A local backup is retained."
        case "stopSharing": "This removes other members' cloud access and keeps your private household. Their downloaded copies may remain."
        case "resetLocal": "This clears this device's current list, history and collection and starts fresh. A local backup is retained."
        default: "This fences sync and starts a fresh local list. Cloud membership is unchanged. A local backup is retained; offline success is local only."
        }
    }
}

struct WrapUpStyleSection: View {
    @EnvironmentObject private var store: PartyStore
    var body: some View {
        Section {
            Picker("Wrap-ups celebrate…", selection: Binding(
                get: { store.settings.wrapUpStyleMode },
                set: { style in
                    var settings = store.settings
                    settings.wrapUpStyle = style.rawValue
                    store.updateSettings(settings)
                })) {
                ForEach(WrapUpStyle.allCases, id: \.rawValue) { Text($0.title).tag($0) }
            }
            Text("This choice applies to the whole household. Sound and reminder choices stay on each device. Names and tasks follow the order they happened — never a ranking.").font(.caption)
        } header: { Text("Done together") }
    }
}

struct PartyHelpSection: View {
    var body: some View {
        Section("Help and privacy") {
            NavigationLink("Getting comfortable with Cleaning Party") { PartyHelpView() }
            Link("Privacy policy", destination: PartyPublicLinks.privacy)
            Link("Support", destination: PartyPublicLinks.support)
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))").font(.caption)
        }
    }
}
struct PartyHelpView: View {
    var body: some View {
        List {
            Section("A helpful start") { Text("Choose a party size, try the suggested first action or choose another. Make it smaller offers a piece of a job. A piece counts as a real contribution without completing its whole parent task.") }
            Section("Time at your pace") { Text("Pause when you take a break. Cleaning continues to count while the app is in the background or you open your music. Finish here records the active time you gave; a timer never marks unfinished work complete.") }
            Section("Useful estimates") { Text("Measured averages are pooled across this household. Full jobs and small pieces have separate samples. A task tick records Completed · not timed and never changes the average. You can exclude an interrupted sample from estimates without removing its completion or rewards. Automatic estimates use at least three eligible samples; your planning override is local to this device.") }
            Section("Rewards without pressure") { Text("Time given or a completed task earns an envelope. Multiple jobs in one party earn one ordinary envelope. Points accumulate and are never spent. Points thank the work you did, never how long it took. Quiet rewards, sound, haptics and motion are your choices, and you can hide points entirely in Your pace and senses. There are no streaks or deadlines for collections.") }
            Section("Your home, your baseline") { Text("Guest reset is your editable plan, not a guarantee or a cleanliness standard. Choose a useful place to stop. Starter methods and frequencies are suggestions; match products and methods to your surfaces. Built with ADHD and low-energy days in mind; this is a household tool, not medical advice or treatment. These are gentle rhythms, not deadlines. A suggestion appears when the time has passed — nothing is ever overdue here.") }
            Section("Sharing and privacy") { Text("Local use needs no sign-in. Shared households use Apple's iCloud and require iCloud access. Tasks, timing history and earned collections are visible to household members. Personal reminder, timer and audio settings stay on this device. Use Settings to export, disconnect, leave or delete an owned household.") }
            Link("Privacy policy", destination: PartyPublicLinks.privacy)
            Link("Contact support", destination: PartyPublicLinks.support)
        }.navigationTitle("A little help")
    }
}
