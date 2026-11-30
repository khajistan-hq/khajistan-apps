import SwiftUI

/// One issue, a page at a time, full screen on the house ground, with nothing over it once the band has
/// shown where you are. Left and right turn the page in the issue's own direction (RRDirection, the
/// website's rule: in a right-to-left issue the next page lies to the left), and the page slides in
/// from that side. Down brings the controls: the band, "Page 3 of 76", how far in, and the issue's
/// pages as a strip the remote walks, Select going to the page chosen. Select or Play/Pause zooms in a
/// step at a time, 2x, 3x, 4x and 6x (the website's own ceiling), drawn from the page as stored; the
/// arrows and a swipe move the page under the screen. Menu steps back out: the zoom, then the
/// controls, then the reader. The pages around this one are fetched while it is read.
///
/// The page server decides what a viewer may read, and what it answers is what is shown: a page, a
/// sign-in for a free title, the membership gate for a paid one, the rights-held note (451), or the
/// page's absence. A page the site puts behind a content warning is held behind the same sentence.
struct ReadingReaderView: View {
    let title: RRTitle
    let issue: RRIssue
    /// Where to open: page 1, or the place this device stopped at (Continue).
    let startPage: Int

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    @State private var pages: Int
    @State private var map: [Int]?
    @State private var position = 1
    @State private var shown: UIImage?
    @State private var shownPermission: RRPagePermission?
    /// False until open() has the page map and warnings; nothing is shown before them.
    @State private var opened = false
    @State private var phase: Phase = .loading
    @State private var zoom: CGFloat = 1
    /// Set by the first zoom; the band stops saying "Select to zoom" after it.
    @AppStorage("kj.rr.zoomUsed") private var zoomUsed = false
    @State private var pan: CGSize = .zero
    @State private var screen: CGSize = CGSize(width: 1920, height: 1080)
    @State private var flags: [String: [String]] = [:]
    @State private var revealed = false
    /// The first page this viewer was refused for want of an account or the pass.
    @State private var blockedFrom: Int?
    @State private var overlayVisible = true
    @State private var showSignIn = false
    @State private var loadTask: Task<Void, Never>?
    @State private var fellBackToStart = false
    @State private var hideTask: Task<Void, Never>?
    /// The controls: the band, the page line and the strip of pages. Down brings them, Menu puts them away.
    @State private var chrome = false
    @State private var turnedForward = true
    @State private var bandShown = false
    @FocusState private var focus: ReaderFocus?

    private enum ReaderFocus: Hashable {
        case surface
        case thumb(Int)
    }

    private enum Phase: Equatable {
        case loading
        case page
        case gate(RRPageOutcome)
        case curtain([String])
    }

    private static let zoomLevels: [CGFloat] = [1, 2, 3, 4, 6]
    private var zoomed: Bool { zoom > 1 }

    init(title: RRTitle, issue: RRIssue, startPage: Int = 1) {
        self.title = title
        self.issue = issue
        self.startPage = startPage
        _pages = State(initialValue: max(issue.pages, 1))
    }

    private var store: ReadingStore { model.reading }
    private var rightToLeft: Bool { RRDirection.isRightToLeft(title, issue) }

    var body: some View {
        ZStack {
            // The page runs to the screen's edges; everything that is read stays inside the safe area,
            // where a control's plate cannot run off the glass.
            GeometryReader { geometry in
                ZStack {
                    palette.ground
                    if let shown, shownPermission?.permits(generation: model.auth.accessGeneration) == true,
                       phase == .page || phase == .loading {
                        Image(uiImage: shown)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(zoom)
                            .offset(pan)
                            .animation(.easeOut(duration: 0.22), value: zoom)
                            .animation(.easeOut(duration: 0.18), value: pan)
                            .id(position)
                            .transition(pageTurn)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear { screen = geometry.size }
                .onChange(of: geometry.size) { screen = geometry.size }
            }
            .ignoresSafeArea()
            if phase == .loading && shown == nil {
                Kicker("Loading\u{2026}")
            }
            content
            overlay
            if usesSurface {
                // The focus target: it draws nothing and holds focus so the remote's presses land.
                Button {
                    select()
                } label: {
                    Color.clear
                }
                .buttonStyle(SurfaceButtonStyle())
                .focused($focus, equals: .surface)
                .accessibilityIdentifier("rrReaderSurface")
                // Spoken: "Page 3 of 76". The UI tests read the machine form, in debug builds.
                .accessibilityLabel(pages > 0 ? "Page \(position) of \(pages)" : "Loading")
                .accessibilityHint("Swipe left or right to turn the page. Swipe down for the pages. Select zooms in.")
                #if DEBUG
                .accessibilityValue(stateValue)
                #endif
            }
        }
        .foregroundStyle(palette.ink)
        .onMoveCommand { direction in
            // On the strip the focus engine walks the pages; the reader leaves it alone.
            if case .thumb = focus { return }
            if zoomed {
                panBy(direction)
                return
            }
            switch direction {
            case .left: turn(towardsLeft: true)
            case .right: turn(towardsLeft: false)
            case .down: showChrome()
            default: break
            }
        }
        .onPlayPauseCommand { select() }
        .onChange(of: focus) { _, now in
            // Up off the strip lands on the page: the controls go with it.
            if chrome, now == .surface { hideChrome() }
        }
        .onExitCommand {
            if zoomed {
                setZoom(Self.zoomLevels.last { $0 < zoom } ?? 1)
            } else if chrome {
                hideChrome()
            } else {
                loadTask?.cancel()
                hideTask?.cancel()
                dismiss()
            }
        }
        // The band says where you are when the issue opens and over a refusal; turning a page leaves
        // the page alone, as a book does.
        .onChange(of: phase) { _, now in
            // A kept zoom belongs to a page: a refusal or curtain in its place shows unzoomed, so
            // the arrows turn pages and Select works again.
            if now != .page && now != .loading { zoom = 1; pan = .zero; wake() }
            else if now == .page && !bandShown { bandShown = true; wake() }
        }
        .task { await open() }
        .onChange(of: model.auth.accessGeneration) { _, _ in
            loadTask?.cancel()
            shown = nil; shownPermission = nil; blockedFrom = nil
            // Before open() finishes it shows the start page itself, with the map and warnings.
            if opened { show(position) }
        }
        .task(id: shownPermission?.clockUntil) {
            guard let deadline = shownPermission?.clockUntil else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            show(position, keepView: true)
        }
        .onChange(of: scenePhase) { _, now in
            if now == .active, shownPermission != nil,
               shownPermission?.permits(generation: model.auth.accessGeneration) != true { show(position, keepView: true) }
        }
        .onDisappear {
            loadTask?.cancel()
            hideTask?.cancel()
        }
        // Each page actually shown is this device's place in the title, for Continue. Kept as it is
        // read, not on leaving: the screen under the reader redraws before this one disappears.
        .onChange(of: phase == .page ? position : 0) { _, shown in
            if shown > 0 { ReadingPlaces.record(title: title.slug, name: title.name, issue: issue, page: shown) }
        }
        .fullScreenCover(isPresented: $showSignIn) {
            SignInView(onSignedIn: { retryAfterSignIn() })
        }
    }

    // MARK: - What stands on the page

    /// Gates that carry their own buttons take focus themselves; every other state has the surface.
    private var usesSurface: Bool {
        switch phase {
        case .loading, .page: return true
        case .curtain: return false
        case .gate(let outcome):
            switch outcome {
            case .signIn, .members, .unavailable: return false
            default: return true
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading, .page:
            EmptyView()
        case .curtain(let found):
            curtain(found)
        case .gate(let outcome):
            gate(outcome)
        }
    }

    private func panel<Stack: View>(@ViewBuilder _ body: () -> Stack) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            body()
        }
        .kjBody()
        .frame(maxWidth: 1200, alignment: .leading)
        .padding(.horizontal, KJLayout.inset)
        .padding(.top, 150)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.ground)
    }

    /// The website's curtain (rrSensitiveGate): what the page shows, in plain words, and the page on request.
    private func curtain(_ found: [String]) -> some View {
        panel {
            Text(RRSensitive.sentence(found)).kjName(44).accessibilityIdentifier("rrCurtain")
            Button {
                revealed = true
                show(position)
            } label: {
                Text("Show the page").kjKicker()
            }
            .buttonStyle(HouseButtonStyle())
            .padding(.leading, -26)
            .accessibilityIdentifier("rrReveal")
        }
    }

    @ViewBuilder
    private func gate(_ outcome: RRPageOutcome) -> some View {
        switch outcome {
        case .signIn:
            let words = RRWords.accountGate(titleName: title.name, issueLabel: issue.label, pages: pages)
            panel {
                Text(words.heading).kjName(44).accessibilityIdentifier("rrGateTitle")
                Text(words.text).accessibilityIdentifier("rrGateText")
                Button {
                    showSignIn = true
                } label: {
                    Text(RRWords.signInDoor).kjKicker()
                }
                .buttonStyle(HouseButtonStyle())
                .padding(.leading, -26)
                .accessibilityIdentifier("rrGateSignIn")
                backToPreview
            }
        case .members:
            let words = RRWords.membersGate(titleName: title.name, issueLabel: issue.label, pages: pages)
            panel {
                Text(words.heading).kjName(44).accessibilityIdentifier("rrGateTitle")
                Text(words.text).accessibilityIdentifier("rrGateText")
                HStack(alignment: .top, spacing: 60) {
                    VStack(alignment: .leading, spacing: 14) {
                        if !model.auth.isSignedIn {
                            Button {
                                showSignIn = true
                            } label: {
                                Text("Already a member? Sign in").kjKicker()
                            }
                            .buttonStyle(HouseButtonStyle())
                            .padding(.leading, -26)
                            .accessibilityIdentifier("rrGateSignIn")
                        }
                        backToPreview
                    }
                }
            }
        case .closed:
            panel {
                Text(RRWords.residencyHeading).kjName(44)
                Text(RRWords.residencyText)
            }
        case .rights:
            panel {
                Text(RRWords.rightsHeading).kjName(44)
                Text(RRWords.rightsBody(issueCount: title.issues.count, khajistanScanned: store.isKhajistanScanned(title)))
            }
        case .missing:
            panel {
                Text(RRWords.missingPage(position)).kjName(44).accessibilityIdentifier("rrMissing")
            }
        case .unavailable:
            panel {
                Text("This page could not load.").kjName(44)
                Button {
                    show(position)
                } label: {
                    Text("Try again").kjKicker()
                }
                .buttonStyle(HouseButtonStyle())
                .padding(.leading, -26)
                .accessibilityIdentifier("rrTryAgain")
            }
        case .page:
            EmptyView()
        }
    }

    private var backToPreview: some View {
        Button {
            show(max(1, (blockedFrom ?? 2) - 1))
        } label: {
            Text("\u{2190} Back to free preview").kjKicker()
        }
        .buttonStyle(HouseButtonStyle())
        .padding(.leading, -26)
        .accessibilityIdentifier("rrBackToPreview")
    }

    /// Where the reader stands, for the UI test that turns pages: "3/76|page", with "|zoom" while zoomed.
    private var stateValue: String {
        let name: String
        switch phase {
        case .loading: name = "loading"
        case .page: name = "page"
        case .gate: name = "gate"
        case .curtain: name = "curtain"
        }
        return "\(position)/\(pages)|\(name)" + (rightToLeft ? "|rtl" : "|ltr") + (chrome ? "|chrome" : "") + (zoomed ? "|zoom" : "")
    }

    // MARK: - The band

    private var overlay: some View {
        VStack(spacing: 0) {
            // Select zooms, and nothing said so: the cue rides the band until the first zoom.
            StatusBand(leading: bandLeading, trailing: chrome ? [] : (phase == .page && !zoomed && !zoomUsed ? ["Select to zoom"] : []) + [pageLabel])
                .opacity(overlayVisible || chrome ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: overlayVisible || chrome)
                .allowsHitTesting(false)
            Spacer(minLength: 0)
            if chrome {
                strip.transition(.opacity)
            }
        }
    }

    /// The page line, how far into the issue, and the issue's pages, laid out the way they run.
    private var strip: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(pageWords).kjBody().monospacedDigit()
                .padding(.horizontal, KJLayout.inset)
                .accessibilityIdentifier("rrReaderPageLabel")
            GeometryReader { geometry in
                let fraction = pages > 1 ? CGFloat(position - 1) / CGFloat(pages - 1) : 1
                ZStack(alignment: rightToLeft ? .trailing : .leading) {
                    Rectangle().fill(palette.faint)
                    Rectangle().fill(palette.accent).frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 4)
            .padding(.horizontal, KJLayout.inset)
            .accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 30) {
                        ForEach(1...pages, id: \.self) { page in
                            Button {
                                hideChrome()
                                show(page)
                            } label: {
                                VStack(spacing: 10) {
                                    StripThumb(issue: issue, stored: RRPageMap.stored(page, map: map),
                                               curtained: !revealed && flags[store.endpoint(issue, page: RRPageMap.stored(page, map: map))] != nil)
                                        .frame(width: 150, height: 206)
                                        .kjCardArt()
                                    Text("\(page)").kjSmall().monospacedDigit()
                                        .foregroundStyle(page == position ? palette.accent : palette.ink)
                                }
                            }
                            .buttonStyle(HouseCardStyle())
                            .focused($focus, equals: .thumb(page))
                            .id(page)
                            .accessibilityLabel("Page \(page)")
                            .accessibilityAddTraits(page == position ? .isSelected : [])
                            .accessibilityIdentifier("rrThumb-\(page)")
                        }
                    }
                    .padding(.horizontal, KJLayout.inset)
                    .padding(.vertical, 34)
                }
                .onAppear { proxy.scrollTo(position, anchor: .center) }
            }
            .frame(height: 320)
            // A right-to-left issue's pages run from the right, as its pages do.
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .accessibilityIdentifier("rrStrip")
        }
        .padding(.top, 26)
        .background(palette.ground, ignoresSafeAreaEdges: [.horizontal, .bottom])
    }

    /// "Page 3 of 76".
    private var pageWords: String { "Page \(position) of \(pages)" }

    /// The new page slides in from the side the issue turns towards; Reduce Motion cuts.
    private var pageTurn: AnyTransition {
        guard !UIAccessibility.isReduceMotionEnabled else { return .identity }
        let fromRight = turnedForward != rightToLeft
        return .asymmetric(insertion: .move(edge: fromRight ? .trailing : .leading),
                           removal: .move(edge: fromRight ? .leading : .trailing))
    }

    /// Down: the controls, with the remote on the page being read in the strip.
    private func showChrome() {
        guard !zoomed, phase == .page || phase == .loading, pages > 1 else { return }
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { chrome = true }
        let near = (1...pages).sorted { abs($0 - position) < abs($1 - position) }.prefix(60)
        let stored = near.map { RRPageMap.stored($0, map: map) }
        let issue = issue
        let at = position
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            focus = .thumb(at)
            await store.signThumbnails(issue, stored: stored)
        }
    }

    private func hideChrome() {
        withAnimation(.easeOut(duration: 0.25)) { chrome = false }
        overlayVisible = false
        focus = .surface
    }

    /// The page on the left is the next one in a right-to-left issue and the one before in a
    /// left-to-right one, so the arrow pressed is the side the page comes from.
    private func turn(towardsLeft: Bool) {
        let forward = towardsLeft == rightToLeft
        turnedForward = forward
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: 0.3)) {
            step(by: forward ? 1 : -1)
        }
    }

    private var bandLeading: [String] {
        var items = ["Khajistan Reading Room", title.name]
        if title.issues.count > 1, !issue.label.isEmpty { items.append(issue.label) }
        return items
    }

    /// "p. 3 / 76", or the website's "Preview — 2 of 76 pages" at a gate.
    private var pageLabel: String {
        if let blocked = blockedFrom, position >= blocked {
            return "Preview \u{2014} \(max(blocked - 1, 0)) of \(pages) pages"
        }
        return (zoomed ? "\(Int(zoom))\u{00D7} \u{00B7} " : "") + pageWords
    }

    // MARK: - Opening and turning

    private func open() async {
        async let numbers = store.pageMap(issue)
        async let own = store.warnings(for: issue.slug)
        async let card = title.slug == issue.slug ? [:] : store.warnings(for: title.slug)
        let resolved = await numbers
        pages = max(resolved.pages, 1)
        map = resolved.map
        flags = await own.merging(await card) { first, _ in first }
        opened = true
        show(startPage)
    }

    /// keepView: the same page asked again (its permission renewed), so zoom and pan stay.
    private func show(_ target: Int, keepView: Bool = false) {
        loadTask?.cancel()
        shownPermission = nil
        position = min(max(1, target), pages)
        if !keepView {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                zoom = 1
                pan = .zero
            }
        }
        let at = position
        let stored = RRPageMap.stored(at, map: map)
        if let warned = flags[store.endpoint(issue, page: stored)], !revealed {
            shown = nil
            phase = .curtain(warned)
            return
        }
        // A page already allowed and in memory is on screen in the same frame; any other turn
        // clears the old page, so a number is never shown over the page before it.
        if let held = store.heldPage(issue, stored: stored) {
            shown = held
            shownPermission = store.pagePermission(issue, stored: stored)
            phase = .page
            prefetchAround(at)
            return
        }
        shown = nil
        phase = .loading
        let generation = model.auth.accessGeneration
        loadTask = Task {
            let result = await store.page(issue, stored: stored)
            guard !Task.isCancelled, position == at, generation == model.auth.accessGeneration else { return }
            switch result {
            case .image(let image):
                shown = image
                shownPermission = store.pagePermission(issue, stored: stored)
                phase = .page
                if let blocked = blockedFrom, at >= blocked { blockedFrom = nil }
                prefetchAround(at)
            case .outcome(let outcome):
                // A place this account can no longer read past (signed out, membership lapsed)
                // starts again at page 1, so the gate is met where the preview really ends rather
                // than walked back to it a page at a time.
                if at == startPage, startPage > 1, !fellBackToStart,
                   outcome == .members || outcome == .signIn || outcome == .closed {
                    fellBackToStart = true
                    show(1)
                    return
                }
                shown = nil
                phase = .gate(outcome)
                if outcome == .members || outcome == .signIn || outcome == .closed {
                    blockedFrom = min(blockedFrom ?? at, at)
                }
            }
        }
    }

    /// The server is asked about the next sixteen pages in one call, and the two pages ahead and
    /// the one behind are fetched while this one is read; not past a gate, not behind a curtain.
    private func prefetchAround(_ at: Int) {
        let ahead = Array((at + 1)...min(at + 16, max(at + 1, pages))).filter { $0 <= pages }
        let storedAhead = ahead.map { RRPageMap.stored($0, map: map) }
        let near = [at + 1, at + 2, at - 1].filter { p in
            p >= 1 && p <= pages && (blockedFrom.map { p < $0 } ?? true)
                && (flags[store.endpoint(issue, page: RRPageMap.stored(p, map: map))] == nil || revealed)
        }
        Task {
            await store.signAhead(issue, stored: storedAhead)
            for p in near { await store.prefetch(issue, stored: RRPageMap.stored(p, map: map)) }
        }
    }

    private func step(by delta: Int) {
        let target = position + delta
        guard target >= 1, target <= pages else { return }
        // A page past the gate is not asked for: the website walks a viewer to the gate and no further.
        if delta > 0, let blocked = blockedFrom, position >= blocked { return }
        show(target)
    }

    private func retryAfterSignIn() {
        blockedFrom = nil
        show(position)
    }

    // MARK: - Zoom

    /// Select zooms in a step; past the last step it returns to the whole page.
    private func select() {
        wake()
        guard phase == .page else { return }
        setZoom(Self.zoomLevels.first { $0 > zoom } ?? 1)
    }

    /// Changes the zoom about the middle of the screen: the point there stays there.
    private func setZoom(_ next: CGFloat) {
        let ratio = next / zoom
        zoom = next
        if next > 1 { zoomUsed = true }
        let limit = panLimit
        pan = CGSize(width: min(max(pan.width * ratio, -limit.width), limit.width),
                     height: min(max(pan.height * ratio, -limit.height), limit.height))
    }

    /// The remote moves the page under the screen by a third of the screen: right shows what lies
    /// to the right, and the page stops at its edge.
    private func panBy(_ direction: MoveCommandDirection) {
        // While a renewed page reloads there is nothing to pan over; the kept pan waits for it.
        guard shown != nil else { return }
        var next = pan
        let stepX = screen.width / 3, stepY = screen.height / 3
        switch direction {
        case .left: next.width += stepX
        case .right: next.width -= stepX
        case .up: next.height += stepY
        case .down: next.height -= stepY
        @unknown default: return
        }
        let limit = panLimit
        pan = CGSize(width: min(max(next.width, -limit.width), limit.width),
                     height: min(max(next.height, -limit.height), limit.height))
    }

    /// How far the zoomed page may move: half of what its fitted size, zoomed, leaves outside the screen.
    private var panLimit: CGSize {
        guard let image = shown, image.size.width > 0, image.size.height > 0 else { return .zero }
        let fit = min(screen.width / image.size.width, screen.height / image.size.height)
        let width = image.size.width * fit * zoom
        let height = image.size.height * fit * zoom
        return CGSize(width: max(0, (width - screen.width) / 2), height: max(0, (height - screen.height) / 2))
    }

    // MARK: - The band's hours

    /// Shows the band. Once a page is showing it hides again after 2.6 seconds without a press; at a gate
    /// or a curtain it stays, because that is what there is to read.
    private func wake() {
        overlayVisible = true
        hideTask?.cancel()
        guard phase == .page else { return }
        guard OverlayTiming.hidesItself else { return }
        hideTask = Task {
            try? await Task.sleep(for: OverlayTiming.idle)
            if !Task.isCancelled { overlayVisible = false }
        }
    }
}

/// A page at the small size in the strip, if the page server allows it to this viewer; the lift
/// plate holds its place until then, and stays for a page it refuses.
private struct StripThumb: View {
    let issue: RRIssue
    let stored: Int
    /// A page behind its content warning, not yet shown: the plate only. The warning is the
    /// reader's own, so the server hands the small picture over regardless.
    var curtained = false
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @State private var image: UIImage?
    @State private var permission: RRPagePermission?

    var body: some View {
        ZStack {
            if let image, !curtained, permission?.permits(generation: model.auth.accessGeneration) == true {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                palette.lift
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(issue.key)|\(stored)|\(curtained)|\(model.auth.accessGeneration)") {
            image = nil; permission = nil
            guard !curtained else { return }
            let generation = model.auth.accessGeneration
            while !Task.isCancelled, generation == model.auth.accessGeneration {
                guard let found = await model.reading.thumbnail(issue, stored: stored),
                      !Task.isCancelled, generation == model.auth.accessGeneration,
                      let allowed = model.reading.pagePermission(issue, stored: stored, thumbnail: true) else { return }
                permission = allowed; image = found
                do { try await Task.sleep(until: allowed.clockUntil, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                image = nil; permission = nil
            }
        }
    }
}
