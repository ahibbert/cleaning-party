import UIKit
import CloudKit
import UserNotifications

extension Notification.Name { static let cleaningPartyInvitation = Notification.Name("CleaningPartyInvitation") }
extension Notification.Name { static let cleaningPartyStartSmallestThing = Notification.Name("CleaningPartyStartSmallestThing") }
extension Notification.Name { static let cleaningPartyReminderReschedule = Notification.Name("CleaningPartyReminderReschedule") }

final class PartyAppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var pendingMetadata: CKShare.Metadata?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        ReminderService.registerCategory()
        return true
    }
    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        Self.deliver(cloudKitShareMetadata)
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let metadata = options.cloudKitShareMetadata { Self.deliver(metadata) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = PartySceneDelegate.self
        return configuration
    }
    @MainActor static func deliver(_ metadata: CKShare.Metadata) {
        pendingMetadata = metadata
        NotificationCenter.default.post(name: .cleaningPartyInvitation, object: metadata)
    }
}

final class PartySceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        PartyAppDelegate.deliver(cloudKitShareMetadata)
    }
}

extension PartyAppDelegate: UNUserNotificationCenterDelegate {
    /// Reminder actions: defer in the moment, in plain language. Snooze and
    /// pause only move this phone's next nudge; "One small thing" hands off
    /// to the root view, which owns the store.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        switch response.actionIdentifier {
        case ReminderService.snoozeDayAction:
            ReminderService.setPause(until: Date().addingTimeInterval(86400))
            NotificationCenter.default.post(name: .cleaningPartyReminderReschedule, object: nil)
        case ReminderService.pauseWeekAction:
            ReminderService.setPause(until: Date().addingTimeInterval(7 * 86400))
            NotificationCenter.default.post(name: .cleaningPartyReminderReschedule, object: nil)
        case ReminderService.smallThingAction:
            NotificationCenter.default.post(name: .cleaningPartyStartSmallestThing, object: nil)
        default:
            break
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
