import Foundation

struct QuickCompletion: Codable, Identifiable, Equatable {
    let id: UUID
    let taskID: String
    let title: String
    let completedAt: Date
    let undoneCompletionID: UUID?
    var pointsEarned: Int { undoneCompletionID == nil ? 5 : 0 }
}
struct CollectionSticker: Codable, Identifiable, Equatable {
    let id: String
    let setID: String
    let title: String
    var imageName: String { "sticker-" + id }
}
struct StickerSet: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let stickers: [CollectionSticker]
}
struct ShowcaseSticker: Identifiable, Equatable {
    let id: String
    let title: String
    let threshold: Int
    var imageName: String { "sticker-" + id }
}
enum CollectionCatalog {
    static let version = 2
    static let sets: [StickerSet] = [
        ("kitchen-disco", "Kitchen Disco", "A sparkling kitchen dance floor", ["DJ kettle", "Dancing lemon", "Disco sponge", "Sparkling washing-up brush", "Headphone mug", "Plate turntable", "Party toaster", "Confetti tea towel"]),
        ("laundry-rave", "Laundry Rave", "Fresh spins and bright beats", ["DJ washing machine", "Paired party socks", "Rainbow clothes peg", "Dancefloor hamper", "Cape-wearing T-shirt", "Disco dryer", "Glitter folded towel", "Party-hat hanger"]),
        ("toybox-afterparty", "Toybox Afterparty", "Little toys, big celebrations", ["Headphone teddy", "Bubble wand", "Stacking-ring disco tower", "Toy-brick stage", "Dancing ball", "Toy dinosaur", "Star rattle", "Party picture book"]),
        ("garden-party", "Garden Party", "A joyful patch of green", ["Watering can", "Paper lantern", "Sunflower", "Party snail", "Butterfly", "Bunting flowerpot", "Rain boots", "Picnic basket"]),
        ("tavern-closing-time", "Tavern Closing Time", "A cosy reset after the adventure", ["Enchanted broom", "Pewter tankard", "Brass keyring", "Magic mop", "Feather duster", "Inn sign", "Folded apron", "Glowing candle"]),
        ("cosmic-house-party", "Cosmic House Party", "A little sparkle across the universe", ["Rocket vacuum", "Planet vinyl record", "Comet streamer", "Astronaut cup", "Moon balloon", "Stardust jar", "Satellite speaker", "Zero-G confetti box"]),
        ("bathroom-bop", "Bathroom Bop", "A splash of sparkle and a little rhythm", ["Microphone Toothbrush", "Bubbly Soap Pump", "Disco Rubber Duck", "Dancing Toothpaste", "Spotlight Mirror", "Tambourine Bath Mat", "Showerhead Sax", "Confetti Toilet Roll"]),
        ("pet-parade", "Pet Parade", "Tiny paws and big party energy", ["Parade Pup", "Confetti Food Bowl", "Squeaky Trumpet", "Pawprint Bandana", "Tennis Ball Disco Light", "Party Treat Jar", "Leash Streamer", "Spotlight Pet Bed"])
    ].map { id, title, subtitle, names in
        StickerSet(id: id, title: title, subtitle: subtitle, stickers: names.enumerated().map { CollectionSticker(id: String(format: "%@-%02d", id, $0.offset + 1), setID: id, title: $0.element) })
    }
    static let showcases = [(250, "Prismatic disco ball"), (500, "Holographic festival poster"), (1000, "Neon magic jukebox"), (2000, "Galactic confetti crown")].map { ShowcaseSticker(id: "showcase-\($0.0)", title: $0.1, threshold: $0.0) }
    static var stickers: [CollectionSticker] { sets.flatMap(\.stickers) }
    static func sticker(_ id: String) -> CollectionSticker? { stickers.first { $0.id == id } }
}
struct CollectionPreferences: Codable, Equatable {
    var selectedSetID = "kitchen-disco"
    var favouriteStickerIDs: [String] = []
    var soundEnabled = false
    var hapticsEnabled = true
}
struct RewardEvent: Codable, Identifiable, Equatable {
    let id: String // party-UUID or quick-UUID: source identity, never a timestamp
    let earnedAt: Date
    let preferredSetID: String
    var originInstallationID: String? = nil
    var sourceKind: String { id.hasPrefix("quick-") ? "quick" : "party" }
    var sourceID: String { String(id.dropFirst(sourceKind.count + 1)) }
}
struct StickerAward: Codable, Identifiable, Equatable {
    let id: String // reward event ID; recovery IDs are reservation based
    let stickerID: String
    let reservationID: String
    let installationID: String
    let awardedAt: Date
    let recovered: Bool
    var eventID: String { id }
}
struct ShowcaseUnlock: Codable, Identifiable, Equatable {
    let id: String // deterministic showcase milestone
    let unlockedAt: Date
}
struct StickerReservation: Codable, Equatable {
    let id: String
    let stickerID: String
    let installationID: String
    var consumedBy: String?
    var recovered: Bool = false
}
/// Entire household allocation state lives in one CAS-protected record. A slot is
/// permanently owned after consumption/recovery. Releasing replaces its reservation ID.
struct CollectionLedger: Codable, Equatable {
    static let recordName = "household-collection-ledger"
    var bootstrapInstallationID: String? = nil
    var eventOwners: [String: String] = [:]
    var reservations: [String: StickerReservation] = [:] // sticker ID -> reservation
    mutating func allocate(installationID: String, selectedSetID: String) {
        for set in CollectionCatalog.sets {
            guard set.stickers.contains(where: { reservations[$0.id]?.consumedBy == nil && reservations[$0.id]?.recovered != true }) else { continue }
            let target = set.id == selectedSetID ? 2 : 1
            let current = set.stickers.filter { sticker in
                guard let value = reservations[sticker.id] else { return false }
                return value.installationID == installationID && value.consumedBy == nil && !value.recovered
            }.count
            for sticker in set.stickers.filter({ reservations[$0.id] == nil }).shuffled().prefix(max(0, target - current)) {
                reservations[sticker.id] = StickerReservation(id: UUID().uuidString, stickerID: sticker.id, installationID: installationID)
            }
        }
    }
    func available(installationID: String, excluding surrendered: Set<String> = []) -> [StickerReservation] {
        reservations.values.filter { $0.installationID == installationID && $0.consumedBy == nil && !$0.recovered && !surrendered.contains($0.id) }.sorted { $0.stickerID < $1.stickerID }
    }
    @discardableResult mutating func claim(eventID: String, origin: String) -> Bool {
        if let owner = eventOwners[eventID] { return owner == origin }
        eventOwners[eventID] = origin; return true
    }
    @discardableResult mutating func consume(_ award: StickerAward, origin: String) -> Bool {
        guard eventOwners[award.id] == origin, var slot = reservations[award.stickerID], slot.id == award.reservationID,
              slot.installationID == origin, award.installationID == origin, !slot.recovered else { return false }
        if let event = slot.consumedBy { return event == award.id }
        guard !reservations.values.contains(where: { $0.consumedBy == award.id }) else { return false }
        slot.consumedBy = award.id; reservations[award.stickerID] = slot
        return true
    }
    /// An old release cannot release a replacement reservation, or a consumed slot.
    @discardableResult mutating func release(reservationID: String, origin: String) -> Bool {
        guard let slot = reservations.values.first(where: { $0.id == reservationID }) else { return true }
        guard slot.installationID == origin, slot.consumedBy == nil, !slot.recovered else { return false }
        reservations.removeValue(forKey: slot.stickerID); return true
    }
    mutating func recover(installationID: String, now: Date) -> [StickerAward] {
        var awards: [StickerAward] = []
        for key in reservations.keys.sorted() {
            guard var slot = reservations[key], slot.installationID == installationID, slot.consumedBy == nil, !slot.recovered else { continue }
            let event = "recovery-" + slot.id
            slot.recovered = true; slot.consumedBy = event; reservations[key] = slot
            awards.append(StickerAward(id: event, stickerID: slot.stickerID, reservationID: slot.id, installationID: installationID, awardedAt: now, recovered: true))
        }
        return awards
    }
}
struct CollectionState: Codable, Equatable {
    var catalogueVersion: Int? = CollectionCatalog.version
    var quickCompletions: [QuickCompletion] = []
    var rewardEvents: [RewardEvent] = []
    var stickerAwards: [StickerAward] = []
    var showcaseUnlocks: [ShowcaseUnlock] = []
    var preferences = CollectionPreferences()
    var ledger = CollectionLedger()
    var installationID: String = ""
    var surrenderedReservationIDs: Set<String> = []
    var quarantinedReservationIDs: Set<String> = []
    var pendingTrialPromotion = false
    var reservationsPaused = false
    var cloudHousehold: String? = nil
    var pendingRecoveryInstallationIDs: Set<String> = []
    var effectiveQuickCompletions: [QuickCompletion] {
        let undone = Set(quickCompletions.compactMap(\.undoneCompletionID))
        return quickCompletions.filter { $0.undoneCompletionID == nil && !undone.contains($0.id) }
    }
    var bankedRewards: [RewardEvent] { rewardEvents.filter { event in !stickerAwards.contains { $0.id == event.id } } }
    var spendable: [StickerReservation] { ledger.available(installationID: installationID, excluding: surrenderedReservationIDs.union(quarantinedReservationIDs)) }
    mutating func unlock(points: Int, now: Date) {
        for milestone in CollectionCatalog.showcases where points >= milestone.threshold && !showcaseUnlocks.contains(where: { $0.id == milestone.id }) {
            showcaseUnlocks.append(ShowcaseUnlock(id: milestone.id, unlockedAt: now))
        }
    }
    mutating func reconcileSources(sessions: [PartySession], now: Date) {
        for session in sessions where session.correctedTimingID == nil && (session.elapsedSeconds > 0 || session.work.contains(where: \.completed)) {
            let id = "party-" + session.id.uuidString
            if !rewardEvents.contains(where: { $0.id == id }) { rewardEvents.append(RewardEvent(id: id, earnedAt: session.endedAt, preferredSetID: preferences.selectedSetID)) }
        }
        for completion in quickCompletions where completion.undoneCompletionID == nil {
            let id = "quick-" + completion.id.uuidString
            if !rewardEvents.contains(where: { $0.id == id }) { rewardEvents.append(RewardEvent(id: id, earnedAt: completion.completedAt, preferredSetID: preferences.selectedSetID)) }
        }
        unlock(points: sessions.reduce(0) { $0 + $1.pointsEarned } + quickCompletions.reduce(0) { $0 + $1.pointsEarned }, now: now)
    }
    @discardableResult mutating func redeem(eventID: String, setID: String, now: Date) -> StickerAward? {
        guard rewardEvents.contains(where: { $0.id == eventID && ($0.originInstallationID == installationID || ledger.eventOwners[$0.id] == installationID) }), !stickerAwards.contains(where: { $0.id == eventID }),
              let reservation = spendable.filter({ CollectionCatalog.sticker($0.stickerID)?.setID == setID }).randomElement() else { return nil }
        let award = StickerAward(id: eventID, stickerID: reservation.stickerID, reservationID: reservation.id, installationID: installationID, awardedAt: now, recovered: false)
        guard ledger.consume(award, origin: installationID) else { return nil }
        stickerAwards.append(award); return award
    }
    mutating func quarantinePools() {
        quarantinedReservationIDs.formUnion(ledger.available(installationID: installationID).map(\.id))
    }
}

/// Cloud-independent dependency planner. The ledger occupies one record in every
/// transaction; a source, its reward event and pending award form one indivisible unit.
struct CollectionSyncUnit: Identifiable, Equatable {
    let id: String
    var eventID: String? = nil
    var awardID: String? = nil
    let recordNames: Set<String>
}
struct CollectionSyncBatch: Equatable {
    let unitIDs: Set<String>
    let recordNames: Set<String>
    let hasMore: Bool
}
enum CollectionBatchPlanner {
    static func canPromoteTrial(remoteRecordTypes: [String]) -> Bool {
        // Zone-wide shares are metadata, but any household data/ledger is a claim.
        remoteRecordTypes.allSatisfy { $0 == "cloudkit.share" }
    }
    static func units(sessions: [PartySession], state: CollectionState, known: Set<String>, ledger: CollectionLedger) -> [CollectionSyncUnit] {
        var units: [CollectionSyncUnit] = [], groupedSources: Set<String> = []
        let localAwards = state.stickerAwards.filter { !$0.recovered && $0.installationID == state.installationID && !state.quarantinedReservationIDs.contains($0.reservationID) }
        let awards = Dictionary(localAwards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The catalogue bounds ordinary awards. Bootstrap commits occupied trial slots'
        // dependencies before banked backlog units, preserving their exact identity.
        let events = state.rewardEvents.sorted { left, right in
            if (awards[left.id] != nil) != (awards[right.id] != nil) { return awards[left.id] != nil }
            return left.id < right.id
        }
        for event in events {
            let source = (event.sourceKind == "quick" ? "quick-" : "session-") + event.sourceID
            groupedSources.insert(source)
            let reward = "reward-" + event.id
            var names = Set([source, reward].filter { !known.contains($0) })
            let award = awards[event.id]
            if let award, !known.contains("award-" + award.id) {
                // Include existing dependencies too, under the same atomic CAS.
                names.formUnion([source, reward, "award-" + award.id])
            }
            let needsConsume = award.map { ledger.reservations[$0.stickerID]?.consumedBy != $0.id } ?? false
            if !names.isEmpty || ledger.eventOwners[event.id] == nil || needsConsume {
                units.append(CollectionSyncUnit(id: "event:" + event.id, eventID: event.id, awardID: award?.id, recordNames: names))
            }
        }
        let sources = sessions.map { "session-" + $0.id.uuidString } + state.quickCompletions.map { "quick-" + $0.id.uuidString }
        for source in sources.sorted() where !known.contains(source) && !groupedSources.contains(source) {
            units.append(CollectionSyncUnit(id: source, recordNames: [source]))
        }
        for award in state.stickerAwards.filter(\.recovered).sorted(by: { $0.id < $1.id }) where !known.contains("award-" + award.id) {
            units.append(CollectionSyncUnit(id: "recovered:" + award.id, awardID: award.id, recordNames: ["award-" + award.id]))
        }
        for unlock in state.showcaseUnlocks.sorted(by: { $0.id < $1.id }) where !known.contains("showcase-" + unlock.id) {
            units.append(CollectionSyncUnit(id: "showcase:" + unlock.id, recordNames: ["showcase-" + unlock.id]))
        }
        return units
    }
    static func next(_ units: [CollectionSyncUnit], maximumRecords: Int = 350) -> CollectionSyncBatch {
        var ids: Set<String> = [], names: Set<String> = []
        for unit in units {
            let combined = names.union(unit.recordNames)
            guard combined.count + 1 <= maximumRecords else { break }
            names = combined; ids.insert(unit.id)
        }
        return CollectionSyncBatch(unitIDs: ids, recordNames: names, hasMore: ids.count < units.count)
    }
}
