import Combine
import SwiftUI

/// One title: its issues as covers, each the real first page, with the figures the website states for
/// the run (rrShowIssuesGrid). A rights-held title shows its covers and opens nothing, and says why.
/// Menu goes back to the shelf.
struct ReadingTitleView: View {
    let title: RRTitle

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var reading: RRIssue?
    /// The reader opened by the one action, at the place this device stopped, or page 1.
    @State private var continuing: ReadingPlaces.Opening?
    @FocusState private var actionFocused: Bool
    /// The places as last drawn: a page read in either reader redraws the one action.
    @State private var places = ReadingPlaces.all
    @State private var showProvenance = false
    @State private var saveNote: String?

    private var store: ReadingStore { model.reading }
    private var held: Bool { store.isRights(title) }
    private let columns = [GridItem(.adaptive(minimum: ReadingMetrics.coverWidth + 20), spacing: 24, alignment: .top)]

    var body: some View {
        ZStack {
            palette.ground.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    if held { rightsBanner }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                        ForEach(title.issues, id: \.key) { issue in
                            issueCard(issue)
                        }
                    }
                    // The cards' plate padding is pulled back so the covers sit on the page margin.
                    .padding(.leading, -10)
                    // A section, so Down from the action row (right of the large cover) lands here:
                    // the first issue sits below and to the left of it, out of the press's line.
                    .focusSection()
                }
                .kjBody()
                .padding(KJLayout.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(palette.ink)
        .onExitCommand { dismiss() }
        .kjFullScreenCover(item: $reading) { issue in
            ReadingReaderView(title: title, issue: issue)
        }
        .kjFullScreenCover(item: $continuing) { place in
            ReadingReaderView(title: title, issue: place.issue, startPage: place.page)
        }
        .defaultFocus($actionFocused, true)
        .onAppear {
            store.want(title)
            OpenedLately.record(.reading, ref: title.slug, title: title.name)
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            let now = ReadingPlaces.all
            if now != places { places = now }
        }
    }

    /// Apple Books' one action: Continue where this device stopped, else Read from the start.
    /// A rights-held title has none; its covers say why.
    private var opening: ReadingPlaces.Opening? {
        guard !held, let first = title.issues.first else { return nil }
        if let place = places[title.slug],
           let found = ReadingPlaces.openings([title.slug: place], in: [title]).first { return found }
        return ReadingPlaces.Opening(title: title, issue: first, page: 1)
    }

    // MARK: - Header

    /// The cover large at left and the title beside it, as Apple Books opens a book's page.
    private var header: some View {
        HStack(alignment: .top, spacing: 60) {
            RRCover(state: store.card(for: title))
                .frame(width: 360, height: 490)
            titleBlock
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Kicker(RRWords.heading)
            Text(title.name)
                .kjDisplay(KJType.headline, tracking: -0.055)
                .accessibilityAddTraits(.isHeader)
            if !title.native.isEmpty {
                Text(title.native).kjName()
            }
            Text(summary)
                .kjBody()
                .accessibilityIdentifier("rrTitleSummary")
            let lines = store.provenanceLines(for: title)
            HStack(spacing: 12) {
                if let opening {
                    Button { continuing = opening } label: {
                        Label(opening.page > 1 || opening.issue.index > 0 ? "Continue \u{00B7} " + opening.line : "Read",
                              systemImage: "book").kjKicker()
                    }
                    .buttonStyle(HouseButtonStyle(solid: true))
                    .focused($actionFocused)
                    .accessibilityIdentifier("rrRead")
                }
                saveButton
                if !lines.isEmpty {
                    Button {
                        showProvenance.toggle()
                    } label: {
                        Text("Provenance").kjKicker()
                    }
                    .buttonStyle(HouseButtonStyle())
                    .accessibilityIdentifier("rrProvenance")
                }
            }
            .padding(.leading, -26)
            .focusSection()
            if let saveNote {
                Text(saveNote).kjSmall(faint: true).accessibilityIdentifier("rrSaveNote")
            }
            if !lines.isEmpty {
                if showProvenance {
                    ForEach(lines, id: \.self) { line in
                        Text(line).kjSmall(faint: true)
                    }
                }
            }
        }
    }

    /// Save, as the website's Save control: on the account, so the title is on the dashboard and on
    /// every device signed in to it.
    private var saveButton: some View {
        let saved = model.saves.isSaved(title)
        return Button {
            guard model.saves.canSave else {
                saveNote = "Sign in under Account to save titles."
                return
            }
            Task {
                await model.saves.load()
                saveNote = await model.saves.toggle(title) ? nil : "That did not save. Try again."
            }
        } label: {
            Text(saved ? "Saved" : "Save").kjKicker()
        }
        .buttonStyle(HouseButtonStyle())
        .accessibilityIdentifier("rrSave")
        .accessibilityValue(saved ? "On" : "Off")
        .task { await model.saves.load() }
    }

    /// "Mashriq · 12 issues · 1,480 pages": the byline, then the run's own figures, totalled from the issues drawn below.
    private var summary: String {
        let depth = RRWords.depth(issues: title.issues.count, pages: title.pageTotal, held: held)
        return title.byline.isEmpty ? depth : title.byline + " \u{00B7} " + depth
    }

    private var rightsBanner: some View {
        HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 12) {
                Kicker(RRWords.rightsHeading)
                Text(RRWords.rightsBody(issueCount: title.issues.count, khajistanScanned: store.isKhajistanScanned(title)))
                    .kjBody()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("rrRightsNote")
            }
            .frame(maxWidth: 1000, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) {
                Text(RRWords.researchersAsk)
                    .kjSmall(faint: true)
                    .frame(width: 280, alignment: .leading)
            }
        }
    }

    // MARK: - Issues

    private func issueCard(_ issue: RRIssue) -> some View {
        let state = store.issueCard(title, issue)
        let label = VStack(alignment: .leading, spacing: 10) {
            RRCover(state: state)
                .frame(width: ReadingMetrics.coverWidth, height: ReadingMetrics.coverHeight)
            Text(issue.label)
                .kjName(24)
                .lineLimit(2)
                .frame(height: 64, alignment: .topLeading)
            Text("\(issue.pages) pages").kjSmall(faint: true)
        }
        .frame(width: ReadingMetrics.coverWidth, alignment: .leading)
        return Button {
            // A rights-held issue is not opened: the website's card is inert, and the page server answers 451.
            if !held { reading = issue }
        } label: {
            label
        }
        .buttonStyle(HouseButtonStyle(padding: EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)))
        .onAppear { store.want(title, issue: issue) }
        .accessibilityIdentifier("rr-issue-\(issue.index)")
        .accessibilityLabel(held ? "\(issue.label), cover only, pages held pending rights clearance" : "Open \(issue.label), \(issue.pages) pages")
    }
}
