import UIKit
import CloudKit

extension Notification.Name { static let cleaningPartyInvitation = Notification.Name("CleaningPartyInvitation") }

final class PartyAppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var pendingMetadata: CKShare.Metadata?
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
