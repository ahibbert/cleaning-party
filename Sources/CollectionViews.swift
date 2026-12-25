import SwiftUI
import UIKit
import ImageIO
import AudioToolbox
import UniformTypeIdentifiers

enum StickerImages {
    static let cache = NSCache<NSString, UIImage>()
    static func load(_ name: String, pixels: Int) -> UIImage? {
        let key = "\(name)-\(pixels)" as NSString
        if let existing = cache.object(forKey: key) { return existing }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Stickers"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let result = UIImage(cgImage: image)
        cache.setObject(result, forKey: key, cost: image.bytesPerRow * image.height)
        return result
    }

    static func watchThumbnail(_ name: String) -> Data? {
        for pixels in [128, 96, 72, 56] {
            if let data = load(name, pixels: pixels)?.pngData(),
               data.count <= WatchCompanionMessageKey.maximumStickerArtworkBytes {
                return data
            }
        }
        return nil
    }
}

struct StickerArtwork: View {
    let imageName: String
    var size: CGFloat = 120
    var body: some View {
        Group {
            if let image = StickerImages.load(imageName, pixels: size > 160 ? 640 : 320) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "gift.fill").resizable().scaledToFit().padding(size * 0.22).foregroundStyle(PartyTheme.coral)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct CollectionView: View {
    @AppStorage(PartyLocalKeys.quietRewards) private var quietRewards = false
    @AppStorage(PartyLocalKeys.hidePoints) private var hidePoints = false
    @State private var quietAcknowledgement: String?
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedSet: String?
    @State private var revealing: StickerAward?
    @State private var alternateReward: RewardEvent?
    @State private var showAlternatives = false
    @State private var draggingFavourite: String?
    private var selected: StickerSet { CollectionCatalog.sets.first { $0.id == (selectedSet ?? store.collectionPreferences.selectedSetID) } ?? CollectionCatalog.sets[0] }
    private var owned: Set<String> { Set(store.stickerAwards.map(\.stickerID)) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PartyHeading(eyebrow: "A little joy, collected", title: "Your party\nscrapbook.", subtitle: "A shared collection of little efforts. Every sticker stays yours.")
                collectionSelector
                if !hidePoints { pointsCard }
                envelopes
                if let quietAcknowledgement { Label(quietAcknowledgement, systemImage: "checkmark.circle.fill").font(.subheadline).accessibilityIdentifier("quietStickerAcknowledgement") }
                favourites
                Text("YOUR ALBUMS").font(.caption.weight(.heavy)).tracking(1.5)
                ForEach(CollectionCatalog.sets) { set in
                    Button { selectedSet = set.id } label: {
                        collectionCardLayout {
                            StickerArtwork(imageName: set.stickers[0].imageName, size: 68)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(set.title).font(.headline)
                                Text("\(set.stickers.filter { owned.contains($0.id) }.count) of 8 collected").font(.subheadline)
                                if store.collectionPreferences.selectedSetID == set.id { Text("Collecting with your next party").font(.caption.weight(.semibold)).foregroundStyle(PartyTheme.coralText) }
                            }
                            if !dynamicTypeSize.isAccessibilitySize {
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                            }
                        }.foregroundStyle(PartyTheme.ink).partyCard()
                    }.buttonStyle(.plain).accessibilityIdentifier("album-\(set.id)")
                }
                showcase
                keepsakes
                NavigationLink("Your party history →") { PartyHistoryView() }.font(.headline)
            }.partyPage()
        }.background(PartyTheme.cream).navigationTitle("Collection").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: Binding(get: { selectedSet != nil }, set: { if !$0 { selectedSet = nil } })) { NavigationStack { albumPage } }
            .sheet(item: $revealing) { award in NavigationStack { StickerRevealView(award: award) } }
            .confirmationDialog("Choose another downloaded set", isPresented: $showAlternatives, titleVisibility: .visible) {
                ForEach(CollectionCatalog.sets.filter { store.availableCollectionSetIDs.contains($0.id) }) { set in
                    Button(set.title) { if let event = alternateReward { redeem(event, setID: set.id) } }
                }
                Button("Keep my envelope", role: .cancel) { alternateReward = nil }
            } message: { Text("Your chosen set has no sticker reserved on this device. Choose another downloaded set, or keep the envelope for later. Supplies held by another device stay reserved there.") }
    }
    private var collectionCardLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
    }
    private var collectionSelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Collect for your next party").font(.headline)
            Picker("Collect for your next party", selection: Binding(get: { store.collectionPreferences.selectedSetID }, set: { store.selectCollection($0) })) {
                ForEach(CollectionCatalog.sets) { set in Text(set.title).tag(set.id) }
            }.pickerStyle(.menu).accessibilityIdentifier("partyCollectionSet")
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
    }
    private var pointsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(store.points) PARTY POINTS").font(.title2.bold())
            if let next = CollectionCatalog.showcases.first(where: { milestone in !store.showcaseUnlocks.contains { $0.id == milestone.id } }) {
                Text("A special surprise at \(next.threshold) points").font(.headline)
                ProgressView(value: min(Double(store.points), Double(next.threshold)), total: Double(next.threshold)).tint(PartyTheme.coral)
                    .accessibilityLabel("Next showcase milestone").accessibilityValue("\(store.points) of \(next.threshold) points")
            } else { Text("Your showcase is full of sparkle. Your points keep growing.").font(.subheadline) }
        }.frame(maxWidth: .infinity, alignment: .leading).partyCard()
    }
    @ViewBuilder private var envelopes: some View {
        if let event = store.bankedRewards.first {
            VStack(alignment: .leading, spacing: 12) {
                Label("A little surprise is waiting", systemImage: "envelope.fill").font(.title3.bold())
                Text(owned.count >= CollectionCatalog.stickers.count ? "Your albums are complete! This envelope is saved for future sets." : "A surprise from \(CollectionCatalog.sets.first { $0.id == event.preferredSetID }?.title ?? "your chosen set"), whenever you feel like it.").font(.subheadline)
                Button("Open a surprise ✦") { redeem(event, setID: event.preferredSetID) }
                    .buttonStyle(PartyButtonStyle()).disabled(owned.count >= CollectionCatalog.stickers.count).accessibilityIdentifier("openEnvelope")
                if store.availableCollectionSetIDs.isEmpty && owned.count < CollectionCatalog.stickers.count {
                    Text(store.otherReservedInstallationIDs.isEmpty
                        ? "No downloaded sticker is ready on this device. Your envelope is safe; sync from Settings to refresh availability."
                        : "Offline supplies are reserved on another device. They stay there until returned; your envelope is safe.")
                        .font(.caption).foregroundStyle(PartyTheme.ink)
                }
            }.partyCard()
        }
    }
    private func redeem(_ event: RewardEvent, setID: String) {
        if store.redeemReward(eventID: event.id, setID: setID) {
            if quietRewards { quietAcknowledgement = "Sticker saved in your shared album." } else { revealing = store.lastStickerAward }
            alternateReward = nil
        }
        else if !store.availableCollectionSetIDs.isEmpty { alternateReward = event; showAlternatives = true }
    }
    @ViewBuilder private var favourites: some View {
        if !store.collectionPreferences.favouriteStickerIDs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("YOUR FAVOURITES").font(.caption.weight(.heavy)).tracking(1.5)
                Text("Drag to arrange your little collection.").font(.caption).foregroundStyle(.secondary)
                Text(store.collectionPreferences.favouriteStickerIDs.count == 6 ? "6 of 6 favourites · remove one to make room." : "\(store.collectionPreferences.favouriteStickerIDs.count) of 6 favourites · just for this device.").font(.caption).foregroundStyle(PartyTheme.ink)
                LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 96))], spacing: 10) {
                    ForEach(store.collectionPreferences.favouriteStickerIDs, id: \.self) { id in
                        VStack {
                            StickerArtwork(imageName: "sticker-" + id, size: 90)
                            Text(CollectionCatalog.sticker(id)?.title ?? "Showcase sticker").font(.caption).multilineTextAlignment(.center)
                        }.padding(8).background(PartyTheme.mint.opacity(0.3), in: RoundedRectangle(cornerRadius: 18))
                            .onDrag { draggingFavourite = id; return NSItemProvider(object: id as NSString) }
                            .onDrop(of: [UTType.text], delegate: FavouriteStickerDrop(target: id, store: store, dragging: $draggingFavourite))
                            .accessibilityElement(children: .combine)
                            .accessibilityAction(named: "Move earlier") { moveFavourite(id, by: -1) }
                            .accessibilityAction(named: "Move later") { moveFavourite(id, by: 1) }
                            .accessibilityAction(named: "Remove favourite") { store.toggleFavourite(stickerID: id) }
                    }
                }
            }.partyCard()
        }
    }
    private func moveFavourite(_ id: String, by offset: Int) {
        var ids = store.collectionPreferences.favouriteStickerIDs
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset); store.setFavouriteOrder(ids)
    }
    private var albumPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PartyHeading(eyebrow: "Your shared album", title: selected.title, subtitle: selected.subtitle)
                Text("\(selected.stickers.filter { owned.contains($0.id) }.count) of 8 collected").font(.headline)
                Button(store.collectionPreferences.selectedSetID == selected.id ? "Collecting this set" : "Collect this set next") { store.selectCollection(selected.id) }
                    .buttonStyle(PartyButtonStyle()).accessibilityIdentifier("chooseAlbumSet")
                LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 138))], spacing: 16) {
                    ForEach(selected.stickers) { sticker in
                        VStack(spacing: 10) {
                            if owned.contains(sticker.id) {
                                StickerArtwork(imageName: sticker.imageName)
                                Text(sticker.title).font(.headline).multilineTextAlignment(.center)
                                Button { store.toggleFavourite(stickerID: sticker.id) } label: {
                                    Label(store.collectionPreferences.favouriteStickerIDs.contains(sticker.id) ? "Favourite" : "Add favourite", systemImage: store.collectionPreferences.favouriteStickerIDs.contains(sticker.id) ? "heart.fill" : "heart")
                                }.font(.caption).frame(minHeight: 44).disabled(!store.collectionPreferences.favouriteStickerIDs.contains(sticker.id) && store.collectionPreferences.favouriteStickerIDs.count >= 6).accessibilityIdentifier("favourite-\(sticker.id)")
                            } else {
                                Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(PartyTheme.lilac).frame(height: 120)
                                Text("A surprise to discover").font(.subheadline).multilineTextAlignment(.center)
                            }
                        }.frame(maxWidth: .infinity, minHeight: 188).partyCard()
                    }
                }
            }.partyPage()
        }.background(PartyTheme.cream).navigationTitle(selected.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { selectedSet = nil } } }
    }
    private var showcase: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("THE HOUSEHOLD SHOWCASE").font(.caption.weight(.heavy)).tracking(1.5)
            ForEach(CollectionCatalog.showcases) { item in
                collectionCardLayout {
                    if store.showcaseUnlocks.contains(where: { $0.id == item.id }) {
                        StickerArtwork(imageName: item.imageName, size: 100)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.title).font(.headline)
                            Text("Yours · \(item.threshold) points").font(.caption)
                            Button { store.toggleFavourite(stickerID: item.id) } label: { Label("Favourite", systemImage: store.collectionPreferences.favouriteStickerIDs.contains(item.id) ? "heart.fill" : "heart") }.font(.caption).frame(minHeight: 44)
                        }
                    } else {
                        Image(systemName: "gift.fill").font(.largeTitle).foregroundStyle(PartyTheme.coral).frame(width: 100, height: 100).opacity(0.5)
                        Text("A special surprise at \(item.threshold) points").font(.headline).foregroundStyle(PartyTheme.ink)
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                }.partyCard()
            }
        }
    }
    private var keepsakes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("STARTER KEEPSAKES").font(.caption.weight(.heavy)).tracking(1.5)
            ForEach(Array([("Disco ball pin", "sparkles", 10), ("Golden vinyl sticker", "opticaldisc.fill", 25), ("Party crew pass", "ticket.fill", 50), ("Confetti crown patch", "crown.fill", 100)].enumerated()), id: \.offset) { index, item in
                (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())) { PartyIcon(symbol: item.1, index: index).opacity(store.points >= item.2 ? 1 : 0.5); VStack(alignment: .leading) { Text(item.0).font(.headline).foregroundStyle(PartyTheme.ink); Text(store.points >= item.2 ? "Yours!" : "\(item.2) points").font(.caption).foregroundStyle(PartyTheme.ink) }; if !dynamicTypeSize.isAccessibilitySize { Spacer() } }.partyCard()
            }
        }
    }
}

private struct FavouriteStickerDrop: DropDelegate {
    let target: String
    let store: PartyStore
    @Binding var dragging: String?
    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        var ids = store.collectionPreferences.favouriteStickerIDs
        guard let from = ids.firstIndex(of: dragging), let to = ids.firstIndex(of: target) else { return }
        ids.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        store.setFavouriteOrder(ids)
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

struct StickerRevealView: View {
    @EnvironmentObject private var store: PartyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.partyReducedMotionForTesting) private var testReduceMotion
    @AppStorage(PartyLocalKeys.reduceMotion) private var appReduceMotion = false
    private var reduceMotion: Bool { systemReduceMotion || testReduceMotion || appReduceMotion }
    let award: StickerAward
    @State private var appeared = false
    private var title: String { CollectionCatalog.sticker(award.stickerID)?.title ?? "A recovered household sticker" }
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PartyHeading(eyebrow: "A little effort, a little sparkle", title: "Look what\nyou collected!")
                StickerArtwork(imageName: "sticker-" + award.stickerID, size: 250)
                    .scaleEffect(appeared ? 1 : 0.8).rotationEffect(.degrees(appeared ? 0 : -8))
                    .animation(reduceMotion ? nil : .spring(duration: 0.45), value: appeared)
                Text(title).font(.title2.bold()).multilineTextAlignment(.center).accessibilityIdentifier("revealedStickerTitle")
                Text("Placed in your household album. Yours to keep.").font(.subheadline).foregroundStyle(.secondary)
                Button("Lovely! →") { dismiss() }.buttonStyle(PartyButtonStyle()).accessibilityIdentifier("closeStickerReveal")
            }.partyPage()
        }.background(PartyTheme.cream).onAppear {
            guard !appeared else { return }; appeared = true
            if store.collectionPreferences.hapticsEnabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            if store.collectionPreferences.soundEnabled { AudioServicesPlaySystemSound(1104) }
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Skip reveal") { dismiss() } } }
    }
}

struct CollectionPreferencesSection: View {
    @EnvironmentObject private var store: PartyStore
    @EnvironmentObject private var cloud: CloudSync
    @State private var recovering: String?
    @State private var recoveryConfirmation = false
    @State private var collectionNotice: String?
    var body: some View {
        Section {
            Picker("Your current set", selection: Binding(get: { store.collectionPreferences.selectedSetID }, set: { store.selectCollection($0) })) {
                ForEach(CollectionCatalog.sets) { set in Text(set.title).tag(set.id) }
            }
            Toggle("Reveal sound", isOn: Binding(get: { store.collectionPreferences.soundEnabled }, set: { value in var prefs = store.collectionPreferences; prefs.soundEnabled = value; store.updateCollectionPreferences(prefs) }))
            Toggle("Gentle reveal haptics", isOn: Binding(get: { store.collectionPreferences.hapticsEnabled }, set: { value in var prefs = store.collectionPreferences; prefs.hapticsEnabled = value; store.updateCollectionPreferences(prefs) }))
            Text("These choices save automatically on this device. Collected stickers belong to the household.").font(.caption)
        } header: { Text("Your collection") }
        Section {
            Button("Return unused stickers") {
                if store.returnUnusedReservations() { collectionNotice = "Unused surprises will return to the household when this device next syncs. Your collected stickers stay in their albums." }
            }.accessibilityIdentifier("returnUnusedStickers")
            Text("Each phone saves a few distinct surprises for offline parties. Returning unused ones makes them available to your other devices.").font(.caption)
            if cloud.connected {
                ForEach(Array(store.otherReservedInstallationIDs.enumerated()), id: \.element) { index, id in
                    Button("Recover stickers from other device \(index + 1)") { recovering = id; recoveryConfirmation = true }
                }
                if !store.otherReservedInstallationIDs.isEmpty { Text("Use recovery when a device is unavailable. Its reserved stickers become recovered household items, with no work or points added.").font(.caption) }
            }
            if let collectionNotice { Text(collectionNotice).font(.caption) }
        } header: { Text("Downloaded surprises") }
            .confirmationDialog("Recover this device’s stickers?", isPresented: $recoveryConfirmation, titleVisibility: .visible) {
                Button("Recover household stickers") {
                    guard let recovering else { return }
                    Task { await cloud.recoverInstallation(recovering); collectionNotice = cloud.status }
                }
                Button("Cancel", role: .cancel) { recovering = nil }
            } message: { Text("Recovered stickers keep their identities. If the old device reconnects, it will reconcile the same items. An offline contribution that never synced can only be recovered from that device’s saved data.") }
    }
}
