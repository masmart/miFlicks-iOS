import SwiftUI

struct ChaptersInspector: View {
    @Bindable var item: QueueItem
    @State private var selectedID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                InspectorScroll {
                    InspectorSection("Chapters") {
                        if item.original.isFile && item.chapters.isEmpty {
                            Text(item.fileWarning ?? "No embedded chapters found.")
                                .foregroundStyle(.secondary).font(.subheadline)
                        }
                        VStack(spacing: 7) {
                            ForEach($item.chapters) { $chapter in
                                let first = item.chapters.first?.id == chapter.id
                                HStack(spacing: 6) {
                                    EntryField(label: "Chapter time", value: $chapter.time)
                                        .monospacedDigit().frame(width: 122)
                                        .disabled(first).opacity(first ? 0.42 : 1)
                                    EntryField(label: "Chapter title", value: $chapter.title)
                                }
                                .id(chapter.id)
                                .background {
                                    if selectedID == chapter.id {
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(Color.accentColor.opacity(0.13)).padding(-2)
                                    }
                                }
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded { selectedID = chapter.id })
                                .contextMenu {
                                    Button("Remove Chapter") { remove(chapter.id) }.disabled(first)
                                }
                            }
                        }
                    }
                }
                .onChange(of: item.chapters.count) { old, new in
                    if new > old, let id = item.chapters.last?.id {
                        withAnimation { reader.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            InspectorFooter {
                IconButton("plus", "Add chapter") {
                    let chapter = Chapter(time: item.chapters.isEmpty ? "00:00:00.000" : "",
                                          title: String(format: "Chapter %02d", item.chapters.count + 1))
                    item.chapters.append(chapter)
                    selectedID = chapter.id
                }
                IconButton("minus", "Remove chapter") {
                    if let id = selectedID { remove(id) }
                }
                .disabled(selectedID == nil || selectedID == item.chapters.first?.id)
                Spacer()
                InspectorMenu {
                    Button("Renumber Chapters") {
                        for i in item.chapters.indices {
                            item.chapters[i].title = String(format: "Chapter %02d", i + 1)
                        }
                    }
                    .disabled(item.chapters.isEmpty)
                    Button("Restore Original Chapters") {
                        selectedID = nil
                        item.chapters = item.originalChapters
                    }
                }
            }
        }
    }

    private func remove(_ id: UUID) {
        guard id != item.chapters.first?.id else { return }
        item.chapters.removeAll { $0.id == id }
        selectedID = nil
    }
}
