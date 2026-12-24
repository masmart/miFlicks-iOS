import SwiftUI

struct MetadataInspector: View {
    @Bindable var item: QueueItem
    @Environment(\.catalog) private var catalog
    @State private var resetPresented = false
    @State private var search: Lookup?
    @State private var galleryFromMenu = false

    private enum Lookup: String {
        case name = "Name"
        case show = "Show"
        case artwork = "Artwork"
    }

    private let labelWidth: CGFloat = 138

    var body: some View {
        VStack(spacing: 0) {
            InspectorScroll {
                InspectorSection("General", expanded: true) {
                    basicFields
                    classification
                }
                InspectorSection("Cast & Crew", expanded: true) {
                    ForEach(PeopleField.allCases) { field in
                        row(field.rawValue, top: true) {
                            PeopleEditor(role: field.rawValue, names: Binding(
                                get: { item.metadata.people[field] ?? [] },
                                set: { item.metadata.people[field] = $0 }
                            ))
                        }
                    }
                }
                InspectorSection("Sorting", expanded: false) { sorting }
                InspectorSection("Advanced", expanded: true) { advanced }
            }
            InspectorFooter {
                IconButton("arrow.clockwise", "Reset metadata") { resetPresented = true }
                    .confirmationDialog("Restore metadata for this video?", isPresented: $resetPresented) {
                        Button("Restore Original Metadata", role: .destructive) {
                            item.replaceMetadata(with: item.original.metadata)
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                Spacer()
                if let source = item.metadata.source, source != .tmdb {
                    Link("Data from " + source.rawValue, destination: item.metadata.storeLink ?? source.website)
                        .font(.subheadline)
                } else if catalog.provider(for: .movie) == .apple {
                    SettingsButton("Apple TV · Settings…")
                } else if catalog.isDemo {
                    SettingsButton("Connect metadata services…")
                }
                Spacer()
                InspectorMenu(label: "Metadata actions") {
                    metadataActions
                    Divider()
                    Button("Choose Artwork…") { galleryFromMenu = true }
                    Button("Remove Artwork") { item.metadata.artwork = .none }
                        .disabled(item.metadata.artwork == .none)
                    Divider()
                    Button("Reset Metadata…") { resetPresented = true }
                }
                .popover(isPresented: $galleryFromMenu, arrowEdge: .trailing) {
                    artworkPicker
                }
            }
        }
    }

    @ViewBuilder private var metadataActions: some View {
        Button("Load Metadata from Filename") { item.applyMetadata(from: .filename, mode: .load) }
        Button("Merge Metadata from Filename") { item.applyMetadata(from: .filename, mode: .merge) }
        Divider()
        Group {
            Button("Load Metadata from File") { item.applyMetadata(from: .file, mode: .load) }
            Button("Merge Metadata from File") { item.applyMetadata(from: .file, mode: .merge) }
        }
        .disabled(item.embeddedMetadata == nil)
        Divider()
        Button("Execute Rules for Metadata Change") { item.executeMetadataRules() }
        if item.previousMetadata != nil {
            Button("Undo Last Metadata Change") { item.undoMetadataChange() }
        }
    }

    private var artworkPicker: some View {
        let images: [Metadata.Artwork]
        if item.metadata.source != nil {
            images = item.metadata.images
        } else {
            images = catalog.isDemo || !item.original.isFile ? Metadata.Artwork.samples : []
        }
        return ArtworkPopover(selection: $item.metadata.artwork, images: images,
                              appleTitle: item.metadata.source == .apple)
    }

    @ViewBuilder private var basicFields: some View {
        if item.original.isFile && !catalog.isDemo && !catalog.preferences.automatic {
            SettingsButton("Enable automatic lookup in Settings…")
        }
        if item.identifying {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking up title…").font(.subheadline)
            }
        }
        if let warning = item.fileWarning {
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        }
        if let message = item.lookupMessage {
            Label(message, systemImage: "info.circle")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        searchRow(.name, value: $item.metadata.name)
        searchRow(.show, value: $item.metadata.show)
        pick("Video Kind", Binding(get: { item.metadata.kind }, set: { item.metadata.changeKind(to: $0) }), ["Movie", "TV Show", "Music Video", "Home Video", "Short Film"])
        text("Season Number", $item.metadata.season)
        text("Episode Number", $item.metadata.episode)
        text("Tagline", $item.metadata.tagline)
        multiline("Description", $item.metadata.synopsis)
        multiline("Season Description", $item.metadata.seasonSynopsis)
    }

    @ViewBuilder private var classification: some View {
        text("Release Date", $item.metadata.releaseDate)
        row("Album Rating") { Stars(label: "Album Rating", value: $item.metadata.albumRating) }
        row("Rating") { Stars(label: "Rating", value: $item.metadata.rating) }
        pick("Genre", $item.metadata.genre, ["", "Action", "Adventure", "Animation", "Comedy", "Crime",
                                             "Documentary", "Drama", "Family", "Fantasy", "Horror", "Romance", "Sci-Fi", "Thriller"])
        pick("Content Rating", $item.metadata.contentRating, ["None", "G", "PG", "PG-13", "R", "NC-17", "TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA"])
        pick("Advisory Rating", $item.metadata.advisory, ["None", "Clean", "Explicit"])
        pick("Definition", $item.metadata.definition, ["", "SD", "HD 720p", "HD 1080p", "4K"])
        row("Artwork", top: true) {
            HStack(alignment: .top, spacing: 4) {
                Button { search = .artwork } label: {
                    ArtworkView(artwork: item.metadata.artwork)
                        .frame(width: 142, height: 80).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change artwork")
                Spacer(minLength: 0)
                lookupButton(.artwork)
            }
        }
        multiline("Comment", $item.metadata.comment)
    }

    @ViewBuilder private var sorting: some View {
        ForEach(Metadata.sortText, id: \.self) { key in
            text(key, dictionary(\.sorting, key))
        }
        numberFields(Metadata.sortNumbers)
        Check(label: "Use DVD Order", value: $item.metadata.useDVDOrder)
        numberFields(Metadata.dvdNumbers)
    }

    private func numberFields(_ keys: [String]) -> some View {
        ForEach(keys, id: \.self) { key in
            text(key, Binding(
                get: { item.metadata.sorting[key] ?? "" },
                set: { input in
                    let digits = input.compactMap { $0.wholeNumberValue }.filter { (0...9).contains($0) }
                    item.metadata.sorting[key] = digits.map { String($0) }.joined()
                }
            ))
        }
    }

    private var genrePicker: some View {
        let selection = dictionary(\.advanced, "Genre ID")
        return row("Genre ID") {
            Picker("Genre ID", selection: selection) {
                Text("Unset").tag("")
                if !selection.wrappedValue.isEmpty && !MovieGenre.all.contains(where: { $0.id == selection.wrappedValue }) {
                    Text(selection.wrappedValue).tag(selection.wrappedValue)
                }
                Divider()
                ForEach(MovieGenre.all) { genre in Text(genre.name).tag(genre.id) }
            }
            .labelsHidden().pickerStyle(.menu)
            .frame(maxWidth: .infinity, minHeight: Layout.control, alignment: .leading)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder private var advanced: some View {
        ForEach(["Artist ID", "Composer ID", "Content ID", "Episode ID"], id: \.self) { key in
            text(key, dictionary(\.advanced, key))
        }
        genrePicker
        pick("Genre Type", dictionary(\.advanced, "Genre Type"), ["", "Movie", "TV Show", "Music"])
        text("iTunes Account", dictionary(\.advanced, "iTunes Account"))
        pick("iTunes Country", dictionary(\.advanced, "iTunes Country"), ["", "United States", "Canada", "United Kingdom", "France", "Germany", "Japan"])
        ForEach(["Playlist ID", "Purchase Date", "Creation Date", "First Air Date", "Copyright"], id: \.self) { key in
            text(key, dictionary(\.advanced, key))
        }
        text("Encoding Tool", Binding(
            get: { item.metadata.advanced["Encoding Tool"] ?? AppleMovieTags.encoder },
            set: { item.metadata.advanced["Encoding Tool"] = $0 }
        ))
        text("XID", dictionary(\.advanced, "XID"))
        multiline("Tags", dictionary(\.advanced, "Tags"))
    }

    private func dictionary(_ path: WritableKeyPath<Metadata, [String: String]>, _ key: String) -> Binding<String> {
        Binding(get: { item.metadata[keyPath: path][key] ?? "" },
                set: { item.metadata[keyPath: path][key] = $0 })
    }

    private func row<V: View>(_ label: String, top: Bool = false,
                              @ViewBuilder _ content: @escaping () -> V) -> some View {
        FormRow(label: label, labelWidth: labelWidth, top: top, content: content)
    }

    private func text(_ label: String, _ value: Binding<String>) -> some View {
        row(label) { EntryField(label: label, value: value) }
    }

    private func multiline(_ label: String, _ value: Binding<String>) -> some View {
        row(label, top: true) { MultiField(label: label, value: value) }
    }

    private func pick(_ label: String, _ value: Binding<String>, _ options: [String]) -> some View {
        row(label) { Choice(label: label, value: value, options: options) }
    }

    private func searchRow(_ lookup: Lookup, value: Binding<String>) -> some View {
        row(lookup.rawValue) {
            HStack(spacing: 3) {
                EntryField(label: lookup.rawValue, value: value)
                lookupButton(lookup)
            }
        }
    }

    private func lookupButton(_ target: Lookup) -> some View {
        let presented = Binding(
            get: { search == target },
            set: { visible in
                if visible { search = target }
                else if search == target { search = nil }
            }
        )
        return IconButton("magnifyingglass.circle.fill", "Find " + target.rawValue, width: 36, size: 20) {
            search = target
        }
        .popover(isPresented: presented, attachmentAnchor: .point(.leading), arrowEdge: .trailing) {
            if target == .artwork {
                artworkPicker
            } else {
                let isSeries = target == .show || item.metadata.kind == "TV Show"
                let query = isSeries ? (item.metadata.show.nonempty ?? item.metadata.name) : item.metadata.name
                MetadataLookupPopover(query: query, showsOnly: isSeries,
                                      previous: item.metadata, duration: item.original.seconds,
                                      catalog: catalog) { metadata in
                    item.applyMatch(metadata)
                }
                .id(catalog.revision)
            }
        }
    }
}

private struct Stars: View {
    let label: String
    @Binding var value: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { score in
                Button { value = score == value ? 0 : score } label: {
                    Image(systemName: score <= value ? "star.fill" : "circle.fill")
                        .font(.system(size: score <= value ? 17 : 4))
                        .frame(width: 30, height: Layout.control).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(label) \(score) of 5")
            }
        }
        .foregroundStyle(.secondary)
    }
}

private struct PeopleEditor: View {
    let role: String
    @Binding var names: [String]
    @State private var draft = ""
    @State private var editor = false

    var body: some View {
        Button {
            draft = names.joined(separator: "\n")
            editor = true
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(names.prefix(5).enumerated()), id: \.offset) { _, name in
                    Text(name).lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.accentColor.opacity(0.23), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .background(FieldSurface()).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(names.isEmpty ? "Edit \(role)" : names.joined(separator: ", "))
        .accessibilityLabel("Edit " + role)
        .popover(isPresented: $editor) {
            VStack(alignment: .leading, spacing: 8) {
                Text(role).font(.headline)
                Text("One name per line").font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $draft).frame(minHeight: 160).font(.body)
                    .scrollContentBackground(.hidden).background(FieldSurface())
                HStack {
                    Spacer()
                    Button("Cancel") { editor = false }.keyboardShortcut(.cancelAction)
                    Button("Done") {
                        names = draft.components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        editor = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(18).frame(idealWidth: 320, maxWidth: .infinity)
        }
    }
}
