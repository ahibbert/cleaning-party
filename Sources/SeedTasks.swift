import Foundation

enum SeedTasks {
    private struct Seed: Decodable {
        var id: String; var name: String; var priority: TaskPriority; var frequencyDays: Int?
        var estimateMinutes: Int; var biteEstimateMinutes: Int; var smallTitle: String
        var smallSteps: [String]; var steps: [String]
        var firstAction: String; var stoppingPoint: String; var biteFirstAction: String; var biteStoppingPoint: String; var effort: TaskEffort; var tags: [String]
    }
    /// Offered explicitly; never inserted into an established household.
    static var basketReview: HouseholdTask {
        HouseholdTask(id: "basket-review", name: "Review the decision basket", estimateMinutes: 10, biteEstimateMinutes: 2, smallTitle: "Choose one category and a useful home", steps: ["Choose one category from the basket.", "Notice where those items are used.", "Try one convenient home using what you already have.", "Leave other categories for another time."], smallSteps: ["Choose one category.", "Try one convenient home for those items."], firstAction: "Choose one category from the basket.", stoppingPoint: "One category has a more convenient home.", biteFirstAction: "Pick one item category.", biteStoppingPoint: "Try one home; leave the rest.", effort: .decisionMaking)
    }
    static let all: [HouseholdTask] = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "StarterTasks", withExtension: "json"), let data = try? Data(contentsOf: url), let seeds = try? JSONDecoder().decode([Seed].self, from: data) else { return [] }
        let symbols = ["table.furniture.fill", "sofa.fill", "fork.knife", "refrigerator.fill", "basket.fill", "sparkles", "teddybear.fill", "trash.fill", "shoeprints.fill", "sprinkler.and.droplets.fill", "house.fill", "sun.max.fill", "washer.fill"]
        return seeds.enumerated().map { index, seed in
            HouseholdTask(id: seed.id, name: seed.name, priority: seed.priority, frequencyDays: seed.frequencyDays, estimateMinutes: seed.estimateMinutes, biteEstimateMinutes: seed.biteEstimateMinutes, smallTitle: seed.smallTitle, steps: seed.steps, smallSteps: seed.smallSteps, symbol: symbols[index % symbols.count], updatedAt: Date(timeIntervalSince1970: 0), firstAction: seed.firstAction, stoppingPoint: seed.stoppingPoint, biteFirstAction: seed.biteFirstAction, biteStoppingPoint: seed.biteStoppingPoint, effort: seed.effort, tags: seed.tags)
        }
    }()
}
