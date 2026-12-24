import SwiftUI

struct MetadataLookupPopover: View {
    @Environment(\.dismiss) private var dismiss
    @State private var queryText: String
    @State private var language: CatalogLanguage
    @State private var hits: [CatalogHit] = []
    @State private var selection = 0
    @State private var loaded: CatalogQuery?
    @State private var submitted: CatalogHit?
    @State private var failure: String?
    @State private var retry = 0
    @State private var page = 1
    @State private var more = false
    @State private var loadingNext = false

    private let kind: MediaKind
    private let previous: Metadata
    private let duration: Double?
    private let catalog: Catalog
    private let apply: (Metadata) -> Void

    init(query: String, showsOnly: Bool = false, previous: Metadata = Metadata(name: ""),
         duration: Double? = nil, catalog: Catalog = Catalog(), apply: @escaping (Metadata) -> Void) {
        _queryText = State(initialValue: query)
        kind = showsOnly ? .series : .movie
        _language = State(initialValue: catalog.preferences.language)
        self.previous = previous
        self.duration = duration
        self.catalog = catalog
        self.apply = apply
    }

    private var query: CatalogQuery {
        let hint = MediaTitle(queryText)
        let useHint = hint.number != nil || !hint.year.isEmpty
        return CatalogQuery(text: useHint ? hint.name : queryText, kind: kind, language: language,
                            year: hint.year, number: number)
    }

    private struct SearchID: Equatable {
        let query: CatalogQuery
        let attempt: Int
    }

    private var number: EpisodeNumber? {
        guard kind == .series else { return nil }
        let hint = MediaTitle(queryText).number
        if catalog.provider(for: kind) == .tvdb && previous.useDVDOrder {
            return hint ?? previous.episodeNumber
        }
        return hint ?? EpisodeNumber(season: previous.season, episode: previous.episode)
    }

    private var selected: CatalogHit? {
        guard loaded == query, failure == nil, submitted == nil, hits.indices.contains(selection) else { return nil }
        return hits[selection]
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Search", text: $queryText)
                    .textFieldStyle(.roundedBorder).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit(confirm)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                .accessibilityLabel(kind == .series ? "Search shows" : "Search movies")
                if catalog.provider(for: kind) == .apple {
                    Text("English · US").foregroundStyle(.secondary).frame(width: 110)
                } else {
                    Picker("Language", selection: $language) {
                        LanguageOptions()
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
            }
            .disabled(submitted != nil)

            results
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false)
                }

            HStack(spacing: 8) {
                if let number {
                    let prefix = previous.useDVDOrder && catalog.provider(for: kind) == .tvdb ? "DVD " : ""
                    Text(prefix + number.label).font(.caption).monospacedDigit()
                }
                Spacer(minLength: 0)
                if catalog.isDemo {
                    SettingsButton("Demo · Connect…") { dismiss() }
                } else if catalog.provider(for: kind) != .tmdb {
                    let source = catalog.provider(for: kind)
                    Link(source.rawValue, destination: source.website).font(.caption)
                }
                Button("OK", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
        }
        .padding(18)
        .frame(minWidth: 300, idealWidth: 480, maxWidth: .infinity, minHeight: 300, idealHeight: 460, maxHeight: .infinity)
        .presentationDragIndicator(.visible)
        .task(id: SearchID(query: query, attempt: retry)) { await search(query) }
        .task(id: loadingNext) {
            if loadingNext { await appendPage(to: query) }
        }
        .task(id: submitted?.id) {
            if let hit = submitted { await resolve(hit) }
        }
    }

    @ViewBuilder private var results: some View {
        if submitted != nil || loaded != query {
            ProgressView(submitted == nil ? "Searching…" : "Loading details…").controlSize(.small)
        } else if let failure {
            VStack(spacing: 12) {
                Text(failure).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    if hits.isEmpty {
                        Button("Retry") { retry += 1 }
                    } else {
                        Button("Back to Results") { self.failure = nil }
                    }
                    SettingsButton("Settings…") { dismiss() }
                }
            }
            .padding(.horizontal, 16)
        } else if hits.isEmpty {
            Text(query.trimmed.isEmpty ? "Type a title to search" : "No matches")
                .foregroundStyle(.secondary)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                            resultRow(hit, at: index).id(hit.id)
                        }
                        if more {
                            if loadingNext {
                                ProgressView().frame(height: 40)
                            } else {
                                Button("More Results") { loadingNext = true }
                                    .buttonStyle(.borderless).frame(height: 40)
                            }
                        }
                    }
                    .padding(10)
                }
                .onChange(of: selection) { _, index in
                    if hits.indices.contains(index) { proxy.scrollTo(hits[index].id) }
                }
            }
        }
    }

    private func resultRow(_ hit: CatalogHit, at index: Int) -> some View {
        let highlighted = selection == index
        let score = hit.matchScore(for: query, duration: duration)
        return Button { selection = index } label: {
            HStack(spacing: 10) {
                Text(hit.label).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let length = hit.runtimeLabel {
                    Text(length).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel("Running time \(length)")
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.10)).frame(width: 44)
                    Capsule().fill(Color.blue).frame(width: 44 * CGFloat(score))
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
            .frame(minHeight: 42)
            .overlay(alignment: .bottom) {
                if index + 1 < hits.count && !highlighted && index + 1 != selection { Divider() }
            }
            .padding(.horizontal, 10)
            .background(.primary.opacity(highlighted ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            selection = index
            confirm()
        })
        .help(hit.overview.nonempty ?? hit.label)
        .accessibilityValue("\(Int((score * 100).rounded())) percent match")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        selection = max(0, min(selection + offset, hits.count - 1))
        return .handled
    }

    private func confirm() {
        guard let hit = selected else { return }
        loadingNext = false
        submitted = hit
    }

    @MainActor private func search(_ request: CatalogQuery) async {
        loaded = nil
        more = false
        loadingNext = false
        page = 1
        failure = nil
        selection = 0
        hits = []
        do {
            if !catalog.isDemo && !request.trimmed.isEmpty {
                try await Task.sleep(for: .milliseconds(catalog.provider(for: request.kind) == .apple ? 650 : 325))
            }
            let matches = try await catalog.searchPage(request, number: 1, duration: duration)
            try Task.checkCancellation()
            guard request == query else { return }
            hits = matches.hits
            more = matches.hasMore
        } catch {
            guard !Task.isCancelled, request == query else { return }
            failure = error.localizedDescription
        }
        loaded = request
    }

    @MainActor private func appendPage(to request: CatalogQuery) async {
        let next = page + 1
        do {
            let response = try await catalog.searchPage(request, number: next, duration: duration)
            try Task.checkCancellation()
            guard request == query, loaded == request else { return }
            let seen = Set(hits.map(\.id))
            let additions = response.hits.filter { !seen.contains($0.id) }
            // Merge the new page into the order without moving the highlight to another title.
            let current = hits.indices.contains(selection) ? hits[selection].id : nil
            hits = CatalogHit.ranked(hits + additions, for: request, duration: duration)
            selection = hits.firstIndex { $0.id == current } ?? 0
            page = next
            more = !additions.isEmpty && response.hasMore
        } catch {
            guard !Task.isCancelled, request == query else { return }
            failure = error.localizedDescription
        }
        loadingNext = false
    }

    @MainActor private func resolve(_ hit: CatalogHit) async {
        do {
            let appleSeasonOnly = hit.source == .apple && previous.episode.isEmpty
            if kind == .series && number == nil && !appleSeasonOnly &&
                (!previous.season.isEmpty || !previous.episode.isEmpty ||
                 (hit.source == .tvdb && previous.useDVDOrder && previous.hasDVDFields)) {
                throw CatalogError.invalidNumber
            }
            let metadata = try await catalog.resolve(hit, language: language, number: number, previous: previous)
            try Task.checkCancellation()
            guard hit.id == submitted?.id else { return }
            apply(metadata)
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
            submitted = nil
        }
    }
}

struct ArtworkPopover: View {
    @Binding var selection: Metadata.Artwork
    var images: [Metadata.Artwork] = Metadata.Artwork.samples
    var appleTitle = false
    @Environment(\.dismiss) private var dismiss
    @State private var loading: Set<Metadata.Artwork> = [.portrait, .track]

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(images) { artwork in
                    if loading.contains(artwork) {
                        ProgressView()
                            .frame(height: 110)
                            .accessibilityLabel("Loading " + artwork.rawValue)
                    } else {
                        tile(artwork)
                    }
                }
            }
            .padding(16)
        }
        .frame(minWidth: 300, idealWidth: 520, maxWidth: .infinity, minHeight: 300, idealHeight: 480, maxHeight: .infinity)
        .presentationDragIndicator(.visible)
        .overlay {
            if images.isEmpty {
                VStack(spacing: 10) {
                    Text(appleTitle ? "Connect TMDB and search again for artwork." : "No images available for this title.")
                        .foregroundStyle(.secondary).font(.body)
                    if appleTitle { SettingsButton("Settings…") { dismiss() } }
                }
            }
        }
        .scrollIndicators(.hidden)
        .task {
            guard images.contains(.portrait) else { return }
            // The offline demo resolves both pending thumbnails locally.
            for artwork in [Metadata.Artwork.portrait, .track] {
                do { try await Task.sleep(for: .milliseconds(600)) }
                catch { return }
                loading.remove(artwork)
            }
        }
    }

    private func tile(_ artwork: Metadata.Artwork) -> some View {
        Button {
            selection = artwork
            dismiss()
        } label: {
            ArtworkView(artwork: artwork)
                .frame(maxWidth: .infinity).frame(height: 110).clipped()
                .overlay {
                    if artwork == selection {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel("Artwork \((images.firstIndex(of: artwork) ?? 0) + 1), \(artwork.rawValue)")
        .accessibilityAddTraits(selection == artwork ? .isSelected : [])
    }
}
