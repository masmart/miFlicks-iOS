import SwiftUI

struct RuleSettings: View {
    @Bindable var settings: AppSettings
    @State private var event = Rule.Event.load
    @State private var editing: Rule?
    @State private var confirmRestore = false

    private var rules: [Rule] { settings.values.rules.filter { $0.event == event } }

    var body: some View {
        List {
            Section {
                Picker("Event", selection: $event) {
                    ForEach(Rule.Event.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            Section {
                ForEach(rules) { rule in
                    HStack {
                        Button { editing = rule } label: {
                            Text(rule.name).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Toggle("Active", isOn: active(rule.id)).labelsHidden()
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { settings.values.rules.removeAll { $0.id == rule.id } }
                        Button("Duplicate") { duplicate(rule) }
                    }
                }
                .onMove(perform: move)
                Button("Add Rule", systemImage: "plus") {
                    let kind = Rule.Action.Kind.available(for: event)[0]
                    editing = Rule(event: event, conditions: [Rule.Condition()],
                                   actions: [Rule.Action(kind: kind, value: kind.initialValue)])
                }
            } footer: { Text("Rules run from top to bottom. Tap a rule to edit it. Hold and drag to change the order.") }
            Section {
                Button("Restore Default Rules…", role: .destructive) { confirmRestore = true }
                    .confirmationDialog("Restore the default rules?", isPresented: $confirmRestore, titleVisibility: .visible) {
                        Button("Restore", role: .destructive) { settings.values.rules = Rule.builtIn }
                    } message: { Text("Your own rules and changes will be removed.") }
            }
        }
        .navigationTitle("Rules").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule, settings: settings) { updated in
                if let index = settings.values.rules.firstIndex(where: { $0.id == updated.id }) {
                    settings.values.rules[index] = updated
                } else {
                    settings.values.rules.append(updated)
                }
            }
        }
    }

    private func active(_ id: UUID) -> Binding<Bool> {
        Binding(get: { settings.values.rules.first { $0.id == id }?.active ?? false }, set: { value in
            guard let index = settings.values.rules.firstIndex(where: { $0.id == id }) else { return }
            settings.values.rules[index].active = value
        })
    }

    private func duplicate(_ rule: Rule) {
        guard let index = settings.values.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var copy = rule
        copy.id = UUID()
        copy.name += " Copy"
        settings.values.rules.insert(copy, at: index + 1)
    }

    /// Only the rules of this event move. The order across events has no meaning.
    private func move(_ from: IndexSet, _ to: Int) {
        var visible = rules
        visible.move(fromOffsets: from, toOffset: to)
        settings.values.rules = settings.values.rules.filter { $0.event != event } + visible
    }
}

struct RuleEditor: View {
    @State var rule: Rule
    let settings: AppSettings
    let save: (Rule) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Description", text: $rule.name) }
                Section {
                    if rule.conditions.count > 1 {
                        Picker("Match", selection: $rule.matchAll) {
                            Text("All conditions").tag(true)
                            Text("Any condition").tag(false)
                        }
                    }
                    ForEach($rule.conditions) { $condition in row($condition) }
                        .onDelete { rule.conditions.remove(atOffsets: $0) }
                    Button("Add Condition", systemImage: "plus") { rule.conditions.append(Rule.Condition()) }
                } header: { Text("If") } footer: {
                    if rule.conditions.isEmpty { Text("Without conditions the rule applies to every video.") }
                }
                Section {
                    ForEach($rule.actions) { $action in row($action) }
                        .onDelete { rule.actions.remove(atOffsets: $0) }
                    Button("Add Action", systemImage: "plus") {
                        let kind = Rule.Action.Kind.available(for: rule.event)[0]
                        rule.actions.append(Rule.Action(kind: kind, value: kind.initialValue))
                    }
                } header: { Text("Do") } footer: {
                    Text("Text can include " + RuleEngine.placeholders.joined(separator: " ") + ". Swipe left to delete a line.")
                }
            }
            .navigationTitle(rule.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(rule)
                        dismiss()
                    }
                    .disabled(rule.name.nonempty == nil || rule.actions.isEmpty)
                }
            }
        }
    }

    private func row(_ condition: Binding<Rule.Condition>) -> some View {
        HStack {
            Picker("Field", selection: condition.field) {
                ForEach(Rule.Condition.Field.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Picker("Comparison", selection: condition.comparison) {
                ForEach(Rule.Condition.Comparison.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            TextField("Value", text: condition.value)
        }
    }

    private func row(_ action: Binding<Rule.Action>) -> some View {
        HStack {
            Picker("Action", selection: Binding(get: { action.wrappedValue.kind }, set: { kind in
                action.wrappedValue = Rule.Action(id: action.wrappedValue.id, kind: kind, value: kind.initialValue)
            })) {
                ForEach(Rule.Action.Kind.available(for: rule.event)) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            value(action)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func value(_ action: Binding<Rule.Action>) -> some View {
        switch action.wrappedValue.kind.input {
        case .none: EmptyView()
        case .text(let sample): TextField("Value", text: action.value, prompt: Text(sample)).labelsHidden()
        case .toggle: options(action, ["On", "Off"])
        case .choice(let values): options(action, values)
        case .preset:
            Picker("Preset", selection: action.value) {
                ForEach(VideoPreset.listed) { Text($0.rawValue).tag($0.rawValue) }
                ForEach(settings.customChoices) { Text($0.title).tag($0.id) }
            }
            .labelsHidden()
        }
    }

    private func options(_ action: Binding<Rule.Action>, _ values: [String]) -> some View {
        Picker("Value", selection: action.value) { ForEach(values, id: \.self) { Text($0).tag($0) } }
            .labelsHidden().fixedSize()
    }
}
