import QuickLook
import SwiftUI

struct QueueView: View {
    @Bindable var workspace: Workspace
    let compact: Bool
    let add: () -> Void
    @State private var isTargeted = false
    private let background = Color(white: 0.137)

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 140 : 190, maximum: 270), spacing: 14, alignment: .top)], alignment: .leading, spacing: 22) {
                    ForEach(workspace.items) { item in
                        QueueTile(item: item, workspace: workspace, compact: compact).id(item.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: workspace.selection) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.18)) { reader.scrollTo(id) } }
            }
            .onChange(of: workspace.currentID) { _, id in
                if let id { withAnimation { reader.scrollTo(id) } }
            }
        }
        .overlay { if workspace.items.isEmpty { empty } }
        .background(background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { if workspace.isEncoding { status } }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.item, .folder], isTargeted: $isTargeted) { workspace.accept($0) }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 54)).foregroundStyle(.white.opacity(0.35))
            Text("Add videos to begin").font(.title3.weight(.semibold))
            Text(compact ? "Choose them from Files." : "Choose them from Files or drag them here.").foregroundStyle(.white.opacity(0.6))
            Button("Add Videos…", action: add).buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
        }
        .foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center).padding(24)
    }

    private var status: some View {
        HStack(spacing: 12) {
            ProgressView().tint(.white)
            VStack(alignment: .leading, spacing: 1) {
                Text(workspace.stopping ? "Stopping…" : "Encoding \(workspace.position) of \(workspace.batchCount)")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                if !BackgroundActivity.shared.granted {
                    Text("Keep miFlicks open until this is done.").font(.caption).foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 11)
        .background(Color(white: 0.24), in: Capsule())
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct QueueTile: View {
    let item: QueueItem
    let workspace: Workspace
    let compact: Bool
    @State private var preview: URL?

    private var selected: Bool { !compact && workspace.selection == item.id }
    private var active: Bool { workspace.currentID == item.id }

    var body: some View {
        VStack(spacing: 6) {
            Button {
                workspace.select(item.id)
                workspace.detailVisible = compact
            } label: {
                VStack(spacing: 4) {
                    cover
                        .overlay(alignment: .bottom) {
                            if active { EncodingOverlay(progress: workspace.progress, stopping: workspace.stopping) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .padding(6)
                        .background(.white.opacity(selected ? 0.3 : 0), in: RoundedRectangle(cornerRadius: 11))
                        .frame(maxWidth: .infinity).frame(height: compact ? 150 : 170)
                    Text(item.queueTitle).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
                    Text(item.metadata.year.isEmpty ? " " : item.metadata.year).font(.caption)
                }
                .foregroundStyle(.white.opacity(selected || compact ? 0.95 : 0.68))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .allowsHitTesting(!item.loading)
            .accessibilityLabel(item.queueTitle + " " + item.metadata.year)
            .accessibilityValue(active ? (workspace.stopping ? "Stopping" : workspace.progress?.formatted(.percent) ?? "Encoding") : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                if !workspace.isEncoding {
                    Button("Remove from Queue", systemImage: "minus.circle", role: .destructive) {
                        workspace.select(item.id)
                        workspace.removeSelection()
                    }
                }
            }
            exportStatus
        }
        .quickLookPreview($preview)
    }

    @ViewBuilder private var exportStatus: some View {
        Group {
            switch item.exportState {
            case .pending, .encoding: EmptyView()
            case .cancelled: Label("Stopped", systemImage: "stop.circle")
            case .failed(let reason):
                Menu {
                    Text(reason)
                    Button("Copy Error", systemImage: "doc.on.doc") { UIPasteboard.general.string = reason }
                } label: {
                    Label("Failed · " + reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            case .completed(let result):
                Menu {
                    Button("Play", systemImage: "play") { preview = result.url }
                    ShareLink("Share…", item: result.url)
                    if item.output.folder == nil {
                        Button("Show in Files", systemImage: "folder") { showInFiles(result.url) }
                    }
                    ForEach(result.warnings, id: \.self) { Text($0) }
                } label: {
                    Label(result.url.lastPathComponent, systemImage: result.warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle")
                }
            }
        }
        .lineLimit(1).truncationMode(.middle).font(.footnote).frame(minHeight: 30)
        .foregroundStyle(.white.opacity(0.9)).frame(maxWidth: 250)
    }

    /// The Files app opens its own address scheme at a path that it can show, such as this app's folder.
    private func showInFiles(_ url: URL) {
        var parts = URLComponents(url: url.deletingLastPathComponent(), resolvingAgainstBaseURL: true)
        parts?.scheme = "shareddocuments"
        if let address = parts?.url { UIApplication.shared.open(address) }
    }

    // Apply the highlight to the image's fitted bounds, not to the full grid cell.
    @ViewBuilder private var cover: some View {
        if case let .remote(url) = item.metadata.artwork {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().interpolation(.high).scaledToFit()
                case .empty: placeholder.overlay { ProgressView() }
                default: placeholder
                }
            }
            .id(url)
        } else if item.metadata.artwork == .none {
            placeholder.overlay(alignment: .topTrailing) {
                if item.loading || item.identifying { ProgressView().padding(8) }
            }
        } else {
            ArtworkView(artwork: item.metadata.artwork).aspectRatio(16 / 9, contentMode: .fit)
        }
    }

    private var placeholder: some View {
        Color(white: 0.57)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                Image(systemName: "film")
                    .font(.system(size: 46, weight: .medium))
                    .foregroundStyle(.black.opacity(0.26))
                    .accessibilityHidden(true)
            }
    }
}

private struct EncodingOverlay: View {
    let progress: Double?
    let stopping: Bool

    var body: some View {
        HStack(spacing: 7) {
            if let progress, !stopping {
                ProgressView(value: progress).progressViewStyle(.linear)
                    .tint(.white).controlSize(.small)
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().fixedSize()
            } else {
                ProgressView().controlSize(.small)
                Text(stopping ? "Stopping…" : "Encoding…")
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white).colorScheme(.dark)
        .padding(.horizontal, 9).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.82)],
                                   startPoint: .top, endPoint: .bottom))
    }
}

struct ArtworkView: View {
    let artwork: Metadata.Artwork
    private static let images: [String: UIImage] = {
        var images: [String: UIImage] = [:]
        for name in Set(Metadata.Artwork.samples.compactMap(\.imageName)) {
            if let url = Bundle.main.url(forResource: name, withExtension: "jpg") {
                images[name] = UIImage(contentsOfFile: url.path)
            }
        }
        return images
    }()

    // Alternate framings of the supplied stills, shared by every preview size.
    private var framing: (zoom: CGFloat, anchor: UnitPoint) {
        switch artwork {
        case .portrait: return (1.55, .topLeading)
        case .cockpit: return (1.65, .leading)
        case .track: return (1.5, .bottomLeading)
        case .closeup: return (1.75, .topTrailing)
        default: return (1, .center)
        }
    }

    var body: some View {
        if case let .remote(url) = artwork {
            AsyncImage(url: url) { phase in
                switch phase {
                case .empty:
                    ProgressView().controlSize(.small)
                case .success(let image):
                    image.resizable().interpolation(.high).scaledToFit()
                case .failure:
                    Image(systemName: "photo.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                @unknown default:
                    placeholder
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Artwork")
        } else if let name = artwork.imageName, let image = Self.images[name] {
            Image(uiImage: image).resizable().interpolation(.high)
                .scaleEffect(framing.zoom, anchor: framing.anchor)
                .clipped()
                .accessibilityLabel(artwork.rawValue)
        } else if artwork == .tv {
            ZStack {
                LinearGradient(colors: [Color(red: 0.04, green: 0.08, blue: 0.2),
                                         Color(red: 0.21, green: 0.43, blue: 0.54)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 6) {
                    Image(systemName: "moon.stars").font(.title2)
                    Text("THE NIGHT SHIFT").font(.caption2.weight(.semibold)).tracking(1.3).lineLimit(1)
                }
                .foregroundStyle(.white)
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color(white: 0.08)
            Image(systemName: "film").font(.title2).foregroundStyle(.white.opacity(0.42))
        }
    }
}
