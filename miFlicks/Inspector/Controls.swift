import SwiftUI

extension UIDevice {
    /// "iPhone" or "iPad", as in the name of the storage in Files.
    static let kind = current.model
}

enum Layout {
    static let inspector: CGFloat = 400
    static let label: CGFloat = 126
    /// Height of fields and menus, large enough to touch.
    static let control: CGFloat = 34
    static let footer: CGFloat = 50
}

struct InspectorContent: View {
    @Bindable var item: QueueItem
    let tab: InspectorTab

    var body: some View {
        Group {
            switch tab {
            case .settings: SettingsInspector(item: item)
            case .metadata: MetadataInspector(item: item)
            case .chapters: ChaptersInspector(item: item)
            case .tracks: TracksInspector(item: item)
            }
        }
        .font(.system(size: 15))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct InspectorScroll<Content: View>: View {
    var spacing: CGFloat = 34
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .padding(.top, 13).padding(.bottom, 22)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    let contentSpacing: CGFloat
    let collapsible: Bool
    let removeDisabled: Bool
    var remove: (() -> Void)?
    @State private var expanded: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, expanded: Bool? = nil, contentSpacing: CGFloat = 14, removeDisabled: Bool = false, remove: (() -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.contentSpacing = contentSpacing
        self.collapsible = expanded != nil
        _expanded = State(initialValue: expanded ?? true)
        self.removeDisabled = removeDisabled
        self.remove = remove
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            HStack(spacing: 0) {
                if collapsible {
                    Button {
                        withAnimation(.easeOut(duration: 0.13)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 0) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .frame(width: 12, alignment: .leading)
                                .padding(.trailing, 9)
                            Text(title)
                        }
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else {
                    Text(title).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if let remove {
                    IconButton("minus", "Remove " + title, width: 44, size: 13, action: remove).disabled(removeDisabled)
                }
            }
            .frame(height: 24)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.secondary)
            if expanded {
                VStack(alignment: .leading, spacing: 9) { content() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FormRow<Content: View>: View {
    let label: String
    var labelWidth: CGFloat = Layout.label
    var top = false
    var baseline = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: top ? .top : (baseline ? .firstTextBaseline : .center), spacing: 10) {
            Text(label)
                .foregroundStyle(.primary.opacity(0.82))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: labelWidth, alignment: .trailing)
                .padding(.top, top ? 8 : 0)
                .accessibilityHidden(true)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 26)
    }
}

struct EntryField: View {
    let label: String
    @Binding var value: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $value, prompt: Text(""))
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: Layout.control, maxHeight: Layout.control)
            .background(FieldSurface(focused: focused))
            .accessibilityLabel(label)
    }
}

struct MultiField: View {
    let label: String
    @Binding var value: String
    @FocusState private var focused: Bool

    var body: some View {
        // TextEditor has no natural height. Size it from hidden text, then scroll past the limit.
        Text(value + " ")
            .font(.system(size: 15))
            .padding(.vertical, 9).padding(.leading, 9).padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 240, alignment: .topLeading)
            .hidden()
            .overlay {
                TextEditor(text: $value)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 15))
                    .focused($focused)
                    .padding(.vertical, 1).padding(.horizontal, 4)
            }
            .background(FieldSurface(focused: focused))
            .accessibilityLabel(label)
    }
}

struct FieldSurface: View {
    var focused = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.primary.opacity(0.075))
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5)
                }
            }
    }
}

struct Choice: View {
    let label: String
    @Binding var value: String
    let options: [String]
    var symbol: String?

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    value = option
                } label: {
                    if option == value {
                        Label(option.isEmpty ? "Unset" : option, systemImage: "checkmark")
                    } else {
                        Text(option.isEmpty ? "Unset" : option)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 14)) }
                Text(value).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: Layout.control, maxHeight: Layout.control)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

struct Check: View {
    let label: String
    @Binding var value: Bool

    var body: some View {
        Toggle(label, isOn: $value).lineLimit(2).padding(.trailing, 2)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    let width: CGFloat
    let size: CGFloat
    let action: () -> Void

    init(_ symbol: String, _ label: String, width: CGFloat = 44, size: CGFloat = 18,
         action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.width = width
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: width, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverEffect()
        .help(label)
        .accessibilityLabel(label)
    }
}

struct InspectorFooter<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Layout.footer, maxHeight: Layout.footer)
    }
}

struct InspectorMenu<Content: View>: View {
    var symbol = "ellipsis.circle"
    var label = "More options"
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: symbol).font(.system(size: 18)).frame(width: 44, height: 44)
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct Readout: View {
    var label: String
    var value: String
    var labelWidth: CGFloat = Layout.label

    var body: some View {
        FormRow(label: label, labelWidth: labelWidth, baseline: true) {
            Text(value).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(label + " " + value)
        }
    }
}

/// Prefer the two working languages in both the lookup and settings pickers.
struct LanguageOptions: View {
    var body: some View {
        Text(CatalogLanguage.english.rawValue).tag(CatalogLanguage.english)
        Text(CatalogLanguage.persian.rawValue).tag(CatalogLanguage.persian)
        Divider()
        ForEach(CatalogLanguage.allCases.filter { $0 != .english && $0 != .persian }, id: \.self) { option in
            Text(option.rawValue).tag(option)
        }
    }
}

/// Opens the app's settings. A popover has to close before the settings can appear.
struct SettingsButton: View {
    let title: String
    var close: (() -> Void)?
    @Environment(\.showSettings) private var show

    init(_ title: String, close: (() -> Void)? = nil) {
        self.title = title
        self.close = close
    }

    var body: some View {
        Button(title) {
            guard let close else { return show() }
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { show() }
        }
        .buttonStyle(.borderless).font(.subheadline)
    }
}

private struct SettingsKey: EnvironmentKey {
    static let defaultValue = AppSettings()
}

private struct ShowSettingsKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var settings: AppSettings {
        get { self[SettingsKey.self] }
        set { self[SettingsKey.self] = newValue }
    }

    var showSettings: () -> Void {
        get { self[ShowSettingsKey.self] }
        set { self[ShowSettingsKey.self] = newValue }
    }
}

extension View {
    /// Lets the user pick a folder in Files, on a connected drive or in a cloud service.
    func folderPicker(isPresented: Binding<Bool>, choose: @escaping (FolderBookmark) -> Void) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do { choose(try FolderBookmark(url)) } catch {
                ActivityLog.app.write("Could not keep access to \(url.path). \(error.localizedDescription)")
            }
        }
    }
}
