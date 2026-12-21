import SwiftUI
import UIKit

/// RECEIVER, the website's /open-frequencies on a phone: live television, radio and public cameras
/// by region on the map, and Khajistan Transmission's channels. The Khajistan Radio mixes are
/// not a section here (owner, 2026-10-06): they play on Transmission's Music channel. Everything is read from the public files the
/// website reads (Core/Receiver.swift, Services/ReceiverStore.swift).
struct ReceiverView: View {
    enum Part: String, CaseIterable, Identifiable {
        case live, cameras, transmission
        var id: String { rawValue }
        var title: String {
            switch self {
            case .live: return "Live"
            case .cameras: return "Cameras"
            case .transmission: return "Transmission"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @State private var part: Part = UserDefaults.standard.string(forKey: "kjpart").flatMap(Part.init(rawValue:)) ?? .live
    @State private var fullScreen = false
    /// Which full-screen view is up, fixed when it opens: read live from the tuner, turning the
    /// receiver off mid-dismissal swapped in an empty live view for a frame.
    @State private var fullScreenTransmission = false
    @AppStorage(ReceiverTuner.keepsPlayingKey) private var keepsPlaying = true
    @AppStorage(ReceiverTuner.playsInBackgroundKey) private var playsInBackground = true
    private static let sectionAnchor = "receiverSection"
    /// The set's width beside the page on a phone on its side.
    private static let sideSetWidth: CGFloat = 320
    @Environment(\.verticalSizeClass) private var verticalClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private static let setAnchor = "receiverSet"

    /// On, upright, at a standard text size: the set stays above the page. At the accessibility
    /// sizes the set and its words left the page a 110 pt window on an iPhone SE, and none on an
    /// iPad on its side (both share one size class, so iPad portrait cannot be told apart); there
    /// it stays in the page, where it sits when off, and comes into view when tuned.
    private var docked: Bool {
        model.tuner.source != nil && verticalClass != .compact && !typeSize.isAccessibilitySize
    }

    var body: some View {
        Group {
            if model.tuner.source != nil && verticalClass == .compact {
                // A phone on its side is too short for the set above the page: the screen was
                // squeezed to a sliver and a station's name broke mid-word. The set stands beside
                // the page instead, its screen at full 16:9.
                HStack(alignment: .top, spacing: 20) {
                    ScrollView { device.padding(.vertical, 8) }
                        .frame(width: Self.sideSetWidth)
                        .scrollBounceBehavior(.basedOnSize)
                    page
                }
                .padding(.leading, KJLayout.inset)
            } else {
                VStack(spacing: 0) {
                    // On, the set stays above the page while the reader browses; off, it is the
                    // top of the page and scrolls away with it.
                    if docked {
                        device
                            .padding(.horizontal, KJLayout.inset)
                            .kjColumn(KJLayout.wideWidth)
                            .padding(.vertical, 8)
                            // Its own height first: shared with the page, the 16:9 screen shrank
                            // as the words under it grew with the text size, and a station's name
                            // broke mid-word. The page scrolls in what is left.
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    page
                }
            }
        }
        .task(id: model.tab) {
            guard model.tab == .receiver else { return }
            await model.tuner.receiverOpened(isActive: { model.tab == .receiver })
        }
        .onChange(of: model.tab) { old, tab in
            guard old == .receiver, tab != .receiver else { return }
            model.tuner.receiverClosed()
            if !keepsPlaying { model.tuner.turnOffOnLeaving() }
        }
        .fullScreenCover(isPresented: $fullScreen) {
            Group {
                if fullScreenTransmission { TransmissionPlayerView() } else { ReceiverPlayerView() }
            }
            .blocksMacNavigation(model)
            .environment(model)
        }
    }

    private var device: some View {
        ReceiverDevice(part: $part, fullScreen: Binding(get: { fullScreen }, set: { open in
            if open {
                if case .transmission = model.tuner.source { fullScreenTransmission = true } else { fullScreenTransmission = false }
            }
            fullScreen = open
        }))
    }

    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LargeTitle(title: "Receiver", line: "Live TV, radio and street cameras from the Middle World. Pick a place on the map, then a channel.")
                    figures
                    if let note = model.receiver.signInNote {
                        Text(note).kjSmall(faint: true)
                            .accessibilityIdentifier("receiverSignInNote")
                    }
                    // Off, or on in the page (accessibility sizes on a phone): one place, one set.
                    if model.tuner.source == nil || (verticalClass != .compact && !docked) {
                        device.id(Self.setAnchor)
                    }
                    // A fixed mark above the section: an id on the section itself moved with the
                    // swap, and the scroll overshot the new section's first line.
                    Color.clear.frame(height: 0).id(Self.sectionAnchor)
                    // A dial change (ReceiverStore.dialID) reloads the lists, so none keeps the other
                    // dial's channels. Live keeps the region it is on and reloads it in place.
                    switch part {
                    case .live: LiveSection()
                    case .cameras: CamerasSection().id(model.receiver.dialID)
                    case .transmission: TransmissionSection()
                    }
                    // The settings come after the channels, so the first thing under the set is
                    // always something to play.
                    HouseRule()
                    SurfSettings()
                    HouseSwitch(title: "Keep playing on other pages",
                                detail: keepsPlaying ? "A small player stays at the bottom while you read or browse"
                                                     : "The channel turns off when you leave the Receiver",
                                isOn: $keepsPlaying)
                        .accessibilityIdentifier("receiverKeepsPlaying")
                    HouseSwitch(title: "Play with the app closed",
                                detail: playsInBackground ? "Keeps playing on the home screen and with the phone locked"
                                                          : "Pauses when you leave the app",
                                isOn: $playsInBackground)
                        .accessibilityIdentifier("receiverPlaysInBackground")
                }
                .padding(.horizontal, KJLayout.inset)
                .kjColumn(KJLayout.wideWidth)
                .padding(.vertical, 16)
            }
            .accessibilityIdentifier("receiverCatalogue")
            // The map's dial runs alongside the page's scroll (RegionMapView), so a swipe that
            // starts on the map scrolls; while the dial turns, the page holds still.
            .scrollDisabled(model.mapScrubbing)
            // A visit's share of channel stills: twelve while the Receiver is on screen.
            .onAppear { model.stills.beginVisit() }
            .onDisappear { model.stills.endVisit() }
            .scrollDismissesKeyboard(.interactively)
            // Again on a password change, which empties the index: the figures come back from the new dial.
            .task(id: model.receiver.dialID) {
                await model.receiver.loadIndex()
                await model.playIfOpening()
            }
            // With a channel on, the docked set and the switches fill the screen above the
            // section, so a tab that changed only what is below them looked dead (owner,
            // 2026-10-28: "every button needs to be immediately responsive"). The section comes
            // up under the set. Off, the set's bar sits right above the section already.
            .onChange(of: part) {
                guard model.tuner.source != nil else { return }
                // In the page, the set's own bar was tapped: keep the set in view, section under it.
                let target = docked ? Self.sectionAnchor : Self.setAnchor
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) }
            }
            // A channel tuned from the list far down the page: bring the set (screen, Pause,
            // Power) into view, as the pinned set is at standard sizes.
            .onChange(of: model.tuner.source == nil) { _, isOff in
                guard !isOff, !docked, verticalClass != .compact else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.setAnchor, anchor: .top) }
            }
        }
    }

    /// The four figures of the receiver index, laid out before they arrive so nothing moves.
    private var figures: some View {
        let totals = model.receiver.index?.totals
        func value(_ n: Int?) -> String { n.map { $0.formatted() } ?? "\u{2014}" }
        let items = [("Live now", value(totals?.live)), ("Television", value(totals?.byMedium["tv"])),
                     ("Radio", value(totals?.byMedium["radio"])), ("Cameras", value(totals?.byMedium["camera"]))]
        func figure(_ i: Int) -> some View {
            Figure(label: items[i].0, value: items[i].1).accessibilityIdentifier("figure-\(items[i].0)")
        }
        // One row while the four fit; two rows of two at large type; one column when even two do
        // not fit, so a label never breaks inside a word ("TELE- / VI- / SION").
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<items.count, id: \.self) { figure($0).fixedSize() }
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow { figure(0).fixedSize(); figure(1).fixedSize() }
                GridRow { figure(2).fixedSize(); figure(3).fixedSize() }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<items.count, id: \.self) { figure($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Live

/// The map and the region on it: tap a region (or its name in the strip) and its television,
/// radio and cameras are listed under it. A channel plays in the docked screen, whose next and
/// previous move through the list it came from.
private struct LiveSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @AppStorage("kj.extendedAtlas") private var extended = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalClass
    @State private var composed: ComposedMap?
    @State private var mapError: String?
    @State private var selected = UserDefaults.standard.string(forKey: "kjregion") ?? "indus"
    @State private var medium = "tv"
    @State private var channels: [Channel] = []
    @State private var cameraChannels: [Channel] = []
    @State private var loadedRegion: String?
    /// The dial the region's list was read from (ReceiverStore.dialID).
    @State private var loadedDial: Int?
    @State private var camerasLoaded = false
    @State private var loading = false
    @State private var listError: String?
    @State private var filter = ""
    /// The hiss of a dial between stations, while a finger slides across the map.
    @State private var hiss = StaticNoise()

    private var index: ReceiverIndex? { model.receiver.index }

    /// iPad: the map beside a 400 pt list. At accessibility text sizes that column breaks the
    /// region's name mid-word, so the list goes under the map as on a phone. A large iPhone on
    /// its side is regular width too, but its page shares the screen with the set.
    private var sideBySide: Bool {
        sizeClass == .regular && verticalClass != .compact && !typeSize.isAccessibilitySize
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if sideBySide {
                    // iPad: the map beside the region's channels, so the list starts at the top of the
                    // page instead of under a full-width map (design review, 2026-10-07).
                    HStack(alignment: .top, spacing: 40) {
                        atlas.frame(maxWidth: .infinity, alignment: .leading)
                        regionBlock.frame(width: 400, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        atlas
                        regionBlock.id(Self.regionAnchor)
                    }
                }
            }
            // A region tapped on a phone: its name and its channels come up whole under the set.
            .onChange(of: taps) {
                guard !sideBySide else { return }
                withAnimation(.kj) { proxy.scrollTo(Self.regionAnchor, anchor: .top) }
            }
        }
        // The dial is in both keys: a password change, or a refresh that finds the dial changed,
        // redraws the map's counts and reloads the region in place.
        .task(id: [extended ? "wide" : "core", "\(model.receiver.dialID)"]) { await loadMap() }
        .task(id: [selected, "\(model.receiver.dialID)"]) { await loadRegion() }
        // The map marks the region of what is playing, so the green place is what you hear.
        .onChange(of: model.tuner.channel?.id, initial: true) {
            guard let ids = model.tuner.channel?.regionIds, !ids.contains(selected) else { return }
            let known = Set(regions.map(\.id))
            if let region = ids.first(where: known.contains) ?? (known.isEmpty ? ids.first : nil) { selected = region }
        }
    }

    private static let regionAnchor = "liveRegionBlock"
    /// Counts taps on the map and the strip, so a tap scrolls and a channel following does not.
    @State private var taps = 0

    // MARK: Map and strip

    private var atlas: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The map first: the page says "pick a place on the map". The switch under it changes
            // what the map holds.
            map
            HouseSwitch(title: "Beyond the atlas", detail: "More places, from the Balkans to Indonesia", isOn: $extended)
                .accessibilityIdentifier("beyondTheAtlas")
            strip
        }
    }

    private var map: some View {
        ZStack {
            if let composed {
                RegionMapView(map: composed, highlighted: selected, onTap: choose) { passing in
                    hiss.set(passing == nil ? 0 : StaticNoise.tuningLevel)
                    model.mapScrubbing = passing != nil
                }
            } else if let message = mapError ?? model.receiver.indexError {
                problem(message) { Task { await model.receiver.loadIndex(); await loadMap() } }
            } else {
                // The core map's own shape holds the space while it loads.
                Color.clear.aspectRatio(10.0 / 7.0, contentMode: .fit)
                    .overlay { TuningLoader("Loading the receiver\u{2026}") }
            }
        }
        // The strip under the map is the accessible way to choose; the map is one element.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Region map. Choose a region from the list under it.")
        .accessibilityIdentifier("receiverMap")
    }

    /// Every region that opens channels, west to east as it sits on the map.
    private var regions: [MapRegion] {
        (composed?.regions ?? []).filter(\.opensChannels)
            .sorted { ($0.centroid.x, $0.centroid.y) < ($1.centroid.x, $1.centroid.y) }
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(regions) { region in
                        Button {
                            choose(region.id)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(region.label)
                                if let live = region.live { Text(live.formatted()).monospacedDigit().opacity(0.7) }
                            }
                        }
                        .buttonStyle(ChipStyle(on: region.id == selected))
                        .padding(.trailing, 8)
                        .id(region.id)
                        .accessibilityIdentifier("region-\(region.id)")
                        .accessibilityLabel(region.live.map { "\(region.label), \($0) live" } ?? region.label)
                    }
                }
            }
            // Unclipped, chips run to the screen's edge; beside the list they would run over it.
            .scrollClipDisabled(!sideBySide)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Regions")
            .onChange(of: selected) { _, id in withAnimation(.kj) { reader.scrollTo(id, anchor: .center) } }
            .onChange(of: composed?.regions.count) { reader.scrollTo(selected, anchor: .center) }
        }
        // At least 44, never exactly: chips grow with the text, and a fixed height with clipping
        // off drew them over the region's list.
        .frame(minHeight: 44)
    }

    /// Chooses a region and tunes it, from the map or the strip: the map is a dial (Radio Garden's
    /// lesson). The region on the set moves to its next channel; another region starts on one of
    /// its channels of the Surf medium, drawn at random as Surf draws.
    private func choose(_ id: String) {
        // Off at accessibility sizes, a tap that turns the set on is followed by ReceiverView
        // bringing the set into view; scrolling to the list first moved the page down and back
        // up. The list scroll waits, and runs only if no channel came on (a region with cameras
        // only, or a list that did not load).
        let turningOn = model.tuner.source == nil && typeSize.isAccessibilitySize && verticalClass != .compact
        if !turningOn { taps += 1 }
        Task {
            await model.tuner.selectRegion(id, allowSelection: { model.tab == .receiver })
            if turningOn && model.tuner.source == nil { taps += 1 }
        }
        guard id != selected else { return }
        selected = id
    }

    // MARK: The region

    private var regionLabel: String {
        index?.regions.first { $0.id == selected }?.label
            ?? composed?.regions.first { $0.id == selected }?.label ?? selected
    }

    private var hasCameras: Bool { index?.cameraURL(regionId: selected) != nil }

    private var media: [String] {
        var found: [String] = []
        if channels.contains(where: { $0.mediaType == "tv" }) { found.append("tv") }
        if channels.contains(where: { $0.mediaType == "radio" }) { found.append("radio") }
        if hasCameras { found.append("camera") }
        return found
    }

    private var shown: [Channel] {
        let list = medium == "camera" ? cameraChannels : channels.filter { $0.mediaType == medium }
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return list }
        return list.filter { "\($0.name) \($0.place) \($0.broadcaster ?? "")".localizedCaseInsensitiveContains(needle) }
    }

    private var regionBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HouseRule()
            VStack(alignment: .leading, spacing: 2) {
                // At accessibility sizes the native name takes its own line: beside it, the
                // English name had half the width and broke mid-word ("JAZI- / RAT AL-").
                let nameLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                nameLayout {
                    // A single word wider than the screen (PASHTUNISTAN on an SE) shrinks
                    // rather than breaking mid-word.
                    Text(regionLabel).kjDisplay(KJType.headline, tracking: -0.04).lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                    // Native script is never letter-spaced: tracking breaks the joins.
                    if let native = model.receiver.nativeName(for: selected) {
                        Text(native).font(.system(KJType.title, weight: .bold)).foregroundStyle(palette.faint).lineLimit(1)
                    }
                }
                // Until the region's channels arrive, the index's count; then the switch below
                // counts what can actually be played, and the two never stand side by side.
                if loadedRegion != selected, let line = index?.mediumLine(regionId: selected), !line.isEmpty {
                    Text(line).kjSmall(faint: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("regionTitle")
            if loadedRegion == selected && media.count > 1 { mediumSwitch }
            if channels.count + cameraChannels.count > 10 {
                SearchField(prompt: "Name, place or language", text: $filter, id: "channelFilter")
            }
            list
        }
    }

    private var mediumSwitch: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(media, id: \.self) { kind in
                    Button {
                        medium = kind
                        if kind == "camera" && !camerasLoaded { Task { await loadCameras() } }
                    } label: {
                        Text(switchTitle(kind))
                    }
                    .buttonStyle(ChipStyle(on: medium == kind))
                    .padding(.trailing, 8)
                    .accessibilityIdentifier("medium-\(kind)")
                }
            }
        }
        .scrollClipDisabled()
    }

    private func switchTitle(_ kind: String) -> String {
        let title = ReceiverRules.mediumLabel(kind)
        let count = kind == "camera"
            ? (camerasLoaded ? cameraChannels.count : index?.regionCounts[selected]?.byMedium["camera"])
            : channels.filter { $0.mediaType == kind }.count
        return count.map { "\(title) \($0)" } ?? title
    }

    @ViewBuilder
    private var list: some View {
        if let listError {
            problem(listError) { Task { await loadRegion(force: true) } }
        } else if loading || loadedRegion != selected {
            TuningLoader("Loading\u{2026}").frame(maxWidth: .infinity, minHeight: 120)
        } else if shown.isEmpty {
            Text(filter.isEmpty ? "No \(ReceiverRules.mediumLabel(medium).lowercased()) here right now." : "Nothing here matches.")
                .kjBody()
                .padding(.vertical, 12)
        } else {
            let list = shown
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list) { channel in
                    Button {
                        model.tuner.play(channel, in: list)
                    } label: {
                        ChannelRow(channel: channel)
                    }
                    .buttonStyle(HouseButtonStyle(padding: EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0)))
                    .accessibilityIdentifier("channel-\(channel.id)")
                    if channel.id != list.last?.id { HouseRule() }
                }
            }
        }
    }

    private func problem(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).kjBody()
            Button(action: retry) { Text("Try again").kjKicker() }
                .buttonStyle(HouseButtonStyle(solid: true))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Loading

    private func loadMap() async {
        await model.receiver.loadIndex()
        guard let index = model.receiver.index else { return }
        let wanted = extended
        do {
            let shapes = try await model.receiver.mapShapes(extended: wanted)
            let map = await Task.detached(priority: .userInitiated) {
                RegionMapRules.compose(core: shapes.core, extended: shapes.extended, index: index, showExtensions: wanted)
            }.value
            if Task.isCancelled { return }
            mapError = map == nil ? "The receiver sent a map that could not be read." : nil
            composed = map
        } catch {
            if Task.isCancelled { return }
            if composed == nil { mapError = error.localizedDescription }
        }
    }

    /// The region's television and radio shard, and its camera shard when it opens on cameras.
    private func loadRegion(force: Bool = false) async {
        let dial = model.receiver.dialID
        guard force || loadedRegion != selected || loadedDial != dial else {
            // Back on the region already on screen: a load for another region may have left the loader up.
            loading = false
            return
        }
        let region = selected
        // The loader goes up before the index is read: after a password change the list on
        // screen is the other dial's, and must not be tapped while the new one is read.
        loading = true
        listError = nil
        await model.receiver.loadIndex()
        // Another region, or the other dial, since this load began: the newer load owns the screen.
        guard !Task.isCancelled, region == selected, dial == model.receiver.dialID else { return }
        // From here the lists stop being the old region's. Forget which region they were, so a
        // return to it while this load runs reads it again instead of keeping this one's list.
        loadedRegion = nil
        filter = ""
        camerasLoaded = false
        cameraChannels = []
        do {
            let list = try await model.receiver.channels(regionId: region, cameras: false)
            guard !Task.isCancelled, region == selected, dial == model.receiver.dialID else { return }
            channels = list
            if list.contains(where: { $0.mediaType == medium }) && medium != "camera" {
                // Stay on the medium the reader was on.
            } else if list.contains(where: { $0.mediaType == "tv" }) {
                medium = "tv"
            } else if list.contains(where: { $0.mediaType == "radio" }) {
                medium = "radio"
            } else {
                medium = hasCameras ? "camera" : "tv"
            }
            if medium == "camera" {
                await loadCameras()
                // The camera download can outlast a region change: only the region on screen may claim the list.
                guard !Task.isCancelled, region == selected, dial == model.receiver.dialID else { return }
            }
            loadedRegion = region
            loadedDial = dial
            // The list arrives below the strip, out of VoiceOver's way: say that it did.
            UIAccessibility.post(notification: .announcement, argument: "\(regionLabel): \(medium == "camera" ? cameraChannels.count : list.count) channels")
        } catch {
            // A dial change cancels the region download under way; the run it started shows its own.
            if Task.isCancelled || region != selected || dial != model.receiver.dialID { return }
            listError = error.localizedDescription
        }
        if region == selected, dial == model.receiver.dialID { loading = false }
    }

    private func loadCameras() async {
        guard !camerasLoaded else { return }
        let region = selected
        do {
            let list = try await model.receiver.channels(regionId: region, cameras: true)
            guard region == selected else { return }
            cameraChannels = list
            camerasLoaded = true
        } catch {
            // A request for a region the reader has left must not replace this region's list.
            if Task.isCancelled || region != selected { return }
            listError = error.localizedDescription
        }
    }
}

/// One channel: its name, the place as a kicker, the broadcaster when it is someone else.
struct ChannelRow: View {
    let channel: Channel
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    /// The channel on the set: it carries the speaker mark, so the list shows where the dial is.
    private var isOn: Bool {
        if case .live(let on) = model.tuner.source { return on.id == channel.id }
        return false
    }

    /// A live guide's row, as YouTube TV sets one: the medium's mark on a plate, the name, where
    /// it is from, and LIVE in the accent on the channel playing now.
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            picture
                .frame(width: 64, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).font(.system(.body, weight: .semibold)).lineLimit(2)
                let line = [channel.place, channel.broadcaster.flatMap { $0.isEmpty || $0 == channel.name ? nil : $0 }]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
                if !line.isEmpty { Text(line).kjSmall(faint: true).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if isOn {
                Text("LIVE").font(.system(size: 11, weight: .heavy)).tracking(0.8)
                    .foregroundStyle(palette.onBand)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(palette.band, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(still != nil ? "live picture" : "")
        // Only rows on screen are asked for a still, one at a time (Services/LiveStillsStore.swift).
        .onAppear { if channel.mediaType != "radio" { model.stills.appeared(channel) } }
        .onDisappear { model.stills.disappeared(channel.id) }
    }

    private var still: UIImage? {
        channel.mediaType == "radio" ? nil : model.stills.image(for: channel.id)
    }

    /// A television or camera channel: the still this device took of its live picture, until then
    /// the medium's mark on a plate. A radio station: its sound line.
    @ViewBuilder
    private var picture: some View {
        if channel.mediaType == "radio" {
            SoundLine(seed: channel.id, lineWidth: 2, period: 3)
        } else if let still {
            Image(uiImage: still)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .transition(.opacity)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isOn ? palette.band : palette.lift)
                .overlay {
                    Image(systemName: isOn ? "speaker.wave.2.fill" : Self.symbol(channel.mediaType))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isOn ? palette.onBand : palette.ink)
                }
        }
    }

    static func symbol(_ mediaType: String) -> String {
        switch mediaType.lowercased() {
        case "radio": return "radio"
        case "camera": return "video"
        default: return "tv"
        }
    }
}


// MARK: - Shuffle

/// What the receiver's Surf key finds: a live channel at random, of this medium, kept on the device
/// (owner, 2026-10-07). Where it looks follows the Beyond the atlas switch under it.
private struct SurfSettings: View {
    @AppStorage(ShuffleMedium.key) private var mediumRaw = ShuffleMedium.all.rawValue
    private var medium: ShuffleMedium { .stored(mediumRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Surf").font(.system(.subheadline, weight: .bold))
                Text("A live \(medium == .tv ? "television " : medium == .radio ? "radio " : "")channel at random").kjSmall(faint: true)
            }
            chips(ShuffleMedium.allCases.map { ($0.rawValue, $0.label) }, current: mediumRaw, id: "shuffle-medium") { mediumRaw = $0 }
        }
    }

    private func chips(_ items: [(String, String)], current: String, id: String, set: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { item in
                    Button { set(item.0) } label: { Text(item.1) }
                        .buttonStyle(ChipStyle(on: item.0 == current))
                        .padding(.trailing, 8)
                        .accessibilityIdentifier("\(id)-\(item.0)")
                }
            }
        }
        .scrollClipDisabled()
    }
}

// MARK: - Cameras

/// Every public camera the receiver carries, by region, the main atlas first (owner, 2026-10-07:
/// "make cctv show up in the reciever"). A camera plays in the docked screen; next and previous
/// move through its region's cameras.
private struct CamerasSection: View {
    @Environment(AppModel.self) private var model
    @State private var lists: [String: [Channel]] = [:]
    @State private var failed: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let index = model.receiver.index {
                let regions = CameraRegions.ordered(index)
                Text("\(CameraRegions.total(index).formatted()) cameras in \(regions.count) regions").kjSmall(faint: true)
                    .accessibilityIdentifier("camerasTotal")
                ForEach(regions) { region in
                    VStack(alignment: .leading, spacing: 8) {
                        HouseRule()
                        Text(region.label).kjDisplay(KJType.headline, tracking: -0.04).lineLimit(2)
                            .accessibilityAddTraits(.isHeader)
                        if let list = lists[region.id], list.isEmpty {
                            Text("No cameras here right now.").kjSmall(faint: true)
                        } else if let list = lists[region.id] {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(list) { channel in
                                    Button { model.tuner.play(channel, in: list) } label: {
                                        ChannelRow(channel: channel)
                                    }
                                    .buttonStyle(HouseButtonStyle(padding: EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0)))
                                    .accessibilityIdentifier("camera-\(channel.id)")
                                }
                            }
                        } else if failed.contains(region.id) {
                            Text("These cameras did not load.").kjSmall(faint: true)
                            Button { failed.remove(region.id); Task { await load(region.id) } } label: { Text("Try again").kjKicker() }
                                .buttonStyle(HouseButtonStyle(solid: true))
                        } else {
                            TuningLoader("Loading\u{2026}").frame(maxWidth: .infinity, minHeight: 60)
                        }
                    }
                    .task { await load(region.id) }
                }
            } else if let message = model.receiver.indexError {
                Text(message).kjBody()
                Button { Task { await model.receiver.loadIndex() } } label: { Text("Try again").kjKicker() }
                    .buttonStyle(HouseButtonStyle(solid: true))
            } else {
                TuningLoader("Loading the receiver\u{2026}").frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private func load(_ region: String) async {
        guard lists[region] == nil else { return }
        do {
            lists[region] = try await model.receiver.channels(regionId: region, cameras: true)
        } catch {
            failed.insert(region)
        }
    }
}
