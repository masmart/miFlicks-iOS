import SwiftUI

struct SettingsInspector: View {
    @Bindable var item: QueueItem
    @Environment(\.settings) private var settings
    @State private var choosingFolder = false
    private let labelWidth: CGFloat = 98

    // Keep a preset selectable after it was edited or deleted in Settings.
    private var customChoices: [PresetChoice] {
        let choices = settings.customChoices
        guard item.output.custom != nil, !choices.contains(item.output.choice) else { return choices }
        return choices + [item.output.choice]
    }

    private var destination: String {
        item.output.folder?.name ?? "miFlicks Folder"
    }

    private func languages(subtitles: Bool) -> String {
        var seen = Set<String>()
        let list = item.tracks.filter { ($0.kind == .subtitle) == subtitles }
            .map(\.language).filter { seen.insert($0).inserted }
        return list.isEmpty ? "—" : list.joined(separator: ", ")
    }

    var body: some View {
        InspectorScroll(spacing: 24) {
            InspectorSection("General", expanded: true, contentSpacing: 12) {
                FormRow(label: "Preset", labelWidth: labelWidth) {
                    OutputMenu(label: "Preset", value: item.output.choice.title,
                               symbol: item.output.choice.symbol) {
                        Picker("Preset", selection: $item.output.choice) {
                            ForEach(VideoPreset.allCases) { preset in
                                if preset == .metadata { Divider() }
                                Label(preset.rawValue, systemImage: preset.symbol).tag(PresetChoice.builtIn(preset))
                            }
                            if !customChoices.isEmpty {
                                Divider()
                                ForEach(customChoices) { Label($0.title, systemImage: $0.symbol).tag($0) }
                            }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                }
                FormRow(label: "Destination", labelWidth: labelWidth) {
                    OutputMenu(label: "Destination", value: destination,
                               symbol: "folder.fill") {
                        Button("miFlicks Folder") { item.output.folder = nil }
                        if let folder = settings.values.folder, folder != item.output.folder {
                            Button(folder.name) { item.output.folder = folder }
                        }
                        Divider()
                        Button("Choose…") { choosingFolder = true }
                    }
                }
                FormRow(label: "Filename", labelWidth: labelWidth) {
                    M4VNameField(item: item)
                }
                Text(item.output.folder == nil ? "Saved in Files under On My \(UIDevice.kind), miFlicks. The original stays in place."
                     : "The original stays in place.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            InspectorSection("Details", expanded: true, contentSpacing: 12) {
                Readout(label: "Source", value: item.original.sourceName, labelWidth: labelWidth)
                Readout(label: "Duration", value: item.original.duration, labelWidth: labelWidth)
                Readout(label: "Video", value: item.original.stream, labelWidth: labelWidth)
                Readout(label: "Output", value: item.plannedStream, labelWidth: labelWidth)
                Readout(label: "Chapters", value: String(item.chapters.count), labelWidth: labelWidth)
                Readout(label: "Audio", value: languages(subtitles: false), labelWidth: labelWidth)
                Readout(label: "Subtitles", value: languages(subtitles: true), labelWidth: labelWidth)
                Readout(label: "Tracks", value: String(item.tracks.count), labelWidth: labelWidth)
            }
        }
        .folderPicker(isPresented: $choosingFolder) { item.output.folder = $0 }
    }
}

private struct OutputMenu<Contents: View>: View {
    let label: String
    let value: String
    let symbol: String
    @ViewBuilder var contents: () -> Contents

    var body: some View {
        Menu(content: contents) {
            HStack(spacing: 5) {
                Image(systemName: symbol).frame(width: 22)
                Text(value).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 9).padding(.trailing, 26)
            .frame(maxWidth: .infinity, minHeight: Layout.control, maxHeight: Layout.control, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.trailing, 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

private struct M4VNameField: View {
    let item: QueueItem
    @FocusState private var focused: Bool
    @State private var draft: String?

    private var title: Binding<String> {
        Binding(get: {
            if focused { return draft ?? item.exportTitle }
            return item.exportFilename
        }, set: { value in
            draft = value
            item.output.titleOverride = value.nonempty
        })
    }

    var body: some View {
        HStack(spacing: 2) {
            TextField("Filename", text: title, prompt: Text("Use video title"))
                .textFieldStyle(.plain)
                .truncationMode(.middle)
                .focused($focused)
                .onChange(of: focused) { _, active in if !active { draft = nil } }
                .onSubmit { focused = false }
                .accessibilityLabel("Output filename")
            if focused { Text(".m4v").foregroundStyle(.secondary).fixedSize() }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: Layout.control, maxHeight: Layout.control)
        .background(FieldSurface(focused: focused))
    }
}
