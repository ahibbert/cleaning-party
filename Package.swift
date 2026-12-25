// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CleaningPartyCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CleaningParty", targets: ["CleaningParty"])],
    targets: [
        .target(name: "CleaningParty", path: ".", exclude: ["WatchApp", "WatchWidget", "Resources/Assets.xcassets"], sources: ["Sources/Models.swift", "Sources/SupportModels.swift", "Sources/CollectionsModels.swift", "Sources/PartyPlanningState.swift", "Sources/PartyStore.swift", "Sources/TaskGroups.swift", "Sources/CloudSync.swift", "Sources/ReminderService.swift", "Sources/SeedTasks.swift", "Sources/WidgetBridge.swift", "Shared/WidgetSnapshot.swift", "Shared/WatchCompanionContract.swift"], resources: [.copy("Resources/StarterTasks.json")]),
        .testTarget(name: "CleaningPartyTests", dependencies: ["CleaningParty"], path: "Tests")
    ]
)
