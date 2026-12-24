import SwiftUI

struct TracksInspector: View {
    @Bindable var item: QueueItem

    var body: some View {
        ScrollViewReader { reader in
            InspectorScroll {
                InspectorSection("General") {
                    Check(label: "Optimize for Web Streaming", value: $item.fastStart)
                    Check(label: "Large File Size Support", value: $item.largeFile)
                }
                if item.original.isFile && item.tracks.isEmpty {
                    Text(item.fileWarning ?? "No embedded audio or subtitles found.")
                        .foregroundStyle(.secondary).font(.subheadline)
                }
                InspectorSection(item.original.video?.name ?? "Video Track") {
                    Readout(label: "Input", value: item.original.stream)
                    Readout(label: "Output", value: item.plannedStream)
                    if item.showsAVCOptions, let video = item.original.video {
                        let avc = item.output.avc(for: video)
                        FormRow(label: "H.264 Profile") {
                            Choice(label: "H.264 Profile", value: Binding(
                                get: { avc.profile },
                                set: { item.output.selectAVC(profile: $0, level: avc.level, for: video) }
                            ), options: OutputOptions.profiles)
                        }
                        FormRow(label: "H.264 Level") {
                            Choice(label: "H.264 Level", value: Binding(
                                get: { avc.level },
                                set: { item.output.selectAVC(profile: avc.profile, level: $0, for: video) }
                            ), options: OutputOptions.levels)
                        }
                    }
                }
                ForEach($item.tracks) { $track in
                    let id = track.id
                    TrackSection(track: $track, siblings: item.tracks, output: item.output) {
                        item.removeTrack(id: id)
                    }
                    .id(id)
                }
            }
            .onChange(of: item.tracks.count) { old, new in
                if new > old, let id = item.tracks.last?.id {
                    withAnimation { reader.scrollTo(id, anchor: .top) }
                }
            }
        }
    }
}

private struct TrackSection: View {
    @Binding var track: Track
    let siblings: [Track]
    let output: OutputOptions
    let remove: () -> Void

    static let languages = CatalogLanguage.allCases.map(\.rawValue) + ["Unknown"]

    private var surroundOff: Bool { track.kind == .surround && !output.allowsSurround && !output.updatesMetadataOnly }

    /// Another track with sound must remain before this one can go.
    private var removable: Bool {
        track.kind == .subtitle || siblings.contains { $0.kind != .subtitle && $0.id != track.id }
    }

    var body: some View {
        InspectorSection(track.title, removeDisabled: !removable, remove: remove) {
            Readout(label: "Input", value: track.input)
            if track.kind != .subtitle {
                Readout(label: "Output", value: output.audioDescription(track, among: siblings))
            } else if track.encoding == "Bitmap" {
                Readout(label: "Output", value: "Skipped · bitmap subtitles")
            } else {
                Readout(label: "Output", value: "MPEG-4 Timed Text")
            }
            Check(label: "Enabled", value: surroundOff ? .constant(false) : $track.enabled)
                .disabled(surroundOff)
            FormRow(label: "Language") {
                Choice(label: "Language", value: $track.language,
                       options: Self.languages.contains(track.language) ? Self.languages : [track.language] + Self.languages)
            }
            switch track.kind {
            case .stereo:
                link("Subtitle Track", $track.subtitleTrack, to: .subtitle)
            case .surround:
                link("Fallback Track", $track.linkedTrack, to: .stereo)
                link("Subtitle Track", $track.subtitleTrack, to: .subtitle)
            case .subtitle:
                if track.encoding == "Bitmap" {
                    Readout(label: "Text Encoding", value: "Bitmap")
                } else {
                    let options = ["Unicode (UTF-8)"] + Track.encodings.keys.sorted()
                    FormRow(label: "Text Encoding") {
                        Choice(label: "Text Encoding", value: $track.encoding,
                               options: options.contains(track.encoding) ? options : [track.encoding] + options)
                    }
                    .disabled(!track.hasTextEncoding)
                    .help("Change this if the subtitle text looks garbled.")
                }
                link("Forced Track", $track.linkedTrack, to: .subtitle)
                FormRow(label: "Forced") {
                    Choice(label: "Forced", value: $track.forced, options: ["No", "Yes", "Some Samples"])
                }
            }
        }
    }

    private func link(_ title: String, _ selection: Binding<UUID?>, to kind: Track.Kind) -> some View {
        let targets = siblings.filter { $0.kind == kind && $0.id != track.id && $0.encoding != "Bitmap" }
        return FormRow(label: title) {
            Picker(title, selection: selection) {
                Text("None").tag(nil as UUID?)
                ForEach(targets) { target in
                    Text("\(target.title) (\(target.language))").tag(Optional(target.id))
                }
            }
            .labelsHidden().pickerStyle(.menu)
            .frame(maxWidth: .infinity, minHeight: Layout.control, alignment: .leading)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            .disabled(targets.isEmpty)
        }
    }
}
