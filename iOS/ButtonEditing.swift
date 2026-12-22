import ClickboardKit
import SwiftUI

/// Starts a new button, either an empty one or a suggestion.
struct AddButtonMenu: View {
    let onChoose: (CustomButton) -> Void

    var body: some View {
        Menu("Add Button", systemImage: "plus") {
            Button("New Button", systemImage: "plus") {
                onChoose(CustomButton(title: "", action: .shortcut(key: .character("a"), modifiers: [.command])))
            }
            Section("Suggestions") {
                ForEach(CustomButton.suggestions) { suggestion in
                    Button(suggestion.title, systemImage: suggestion.symbol) { onChoose(suggestion) }
                }
            }
        }
        // Keeps New Button at the top when the menu opens upwards.
        .menuOrder(.fixed)
    }
}

/// Adds, reorders, edits and deletes the user's buttons.
struct ButtonList: View {
    private struct Draft: Hashable {
        var button: CustomButton
        var isNew: Bool
    }

    @Binding var buttons: CustomButtons
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Draft] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(buttons.all) { button in
                    Button {
                        path = [Draft(button: button, isNew: false)]
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: button.symbol)
                                .foregroundStyle(button.color.color)
                                .frame(width: 28)
                            VStack(alignment: .leading) {
                                Text(button.title)
                                Text(button.summary)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { buttons.all.remove(atOffsets: $0) }
                .onMove { buttons.all.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .overlay {
                if buttons.all.isEmpty {
                    ContentUnavailableView("No Buttons", systemImage: "command.square", description: Text("Tap Add Button to make one."))
                }
            }
            .navigationTitle("Your Buttons")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Draft.self) { draft in
                ButtonForm(button: draft.button, isNew: draft.isNew) { buttons.save($0) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    AddButtonMenu { path = [Draft(button: $0, isNew: true)] }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
            }
        }
    }
}

/// Edits one button. Changes are kept only when the user taps Save.
struct ButtonForm: View {
    private enum Kind: String, CaseIterable, Identifiable {
        case shortcut = "Press Shortcut"
        case app = "Open App"
        case text = "Type Text"

        var id: Self { self }
    }

    @State private var button: CustomButton
    @State private var kind: Kind
    // What each kind of button does is kept separately, so that switching between them loses nothing.
    @State private var key = Key.character("a")
    @State private var modifiers: Set<Modifier> = [.command]
    @State private var app: InstalledApp?
    @State private var text = ""
    @State private var pressesReturn = false
    private let isNew: Bool
    private let onSave: (CustomButton) -> Void

    @Environment(\.dismiss) private var dismiss

    init(button: CustomButton, isNew: Bool, onSave: @escaping (CustomButton) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _button = State(initialValue: button)
        switch button.action {
        case .shortcut(let key, let modifiers):
            _kind = State(initialValue: .shortcut)
            _key = State(initialValue: key)
            _modifiers = State(initialValue: modifiers)
        case .openApp(let bundleID, let name):
            _kind = State(initialValue: .app)
            _app = State(initialValue: InstalledApp(bundleID: bundleID, name: name))
        case .type(let text, let pressesReturn):
            _kind = State(initialValue: .text)
            _text = State(initialValue: text)
            _pressesReturn = State(initialValue: pressesReturn)
        }
    }

    /// The button with everything the user has chosen.
    private var edited: CustomButton {
        var result = button
        result.action = switch kind {
        case .shortcut: .shortcut(key: key, modifiers: modifiers)
        case .app: .openApp(bundleID: app?.bundleID ?? "", name: app?.name ?? "")
        case .text: .type(text: text, pressesReturn: pressesReturn)
        }
        return result
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $button.title)
            } header: {
                CustomButtonTile(button: button) {}
                    .frame(width: 112)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)
            }

            Section {
                Picker("Action", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                switch kind {
                case .shortcut: shortcutRows
                case .app: appRow
                case .text: textRows
                }
            } footer: {
                if kind == .text {
                    Text("Anyone who can use this iPhone can read the text, so don’t use it for passwords.")
                }
            }

            Section("Color") {
                HStack {
                    ForEach(CustomButton.Color.allCases, id: \.self) { color in
                        choice(isSelected: button.color == color, label: color.rawValue.capitalized) {
                            button.color = color
                        } content: {
                            Circle().fill(color.color.gradient).padding(4)
                        }
                    }
                }
            }

            Section("Icon") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                    ForEach(CustomButton.symbols, id: \.self) { symbol in
                        choice(isSelected: button.symbol == symbol, label: symbol.replacing(".", with: " ")) {
                            button.symbol = symbol
                        } content: {
                            Image(systemName: symbol).font(.title3)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(isNew ? "New Button" : "Edit Button")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", role: .confirm) {
                    onSave(edited)
                    dismiss()
                }
                .disabled(!edited.isComplete)
            }
        }
    }

    @ViewBuilder
    private var shortcutRows: some View {
        HStack(spacing: 8) {
            ForEach(Modifier.allCases, id: \.self) { modifier in
                Toggle(modifier.symbol, isOn: Binding(
                    get: { modifiers.contains(modifier) },
                    set: { isOn in
                        if isOn { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
                    }
                ))
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(modifier.rawValue.capitalized)
            }
        }
        Picker("Key", selection: $key) {
            ForEach(Key.groups) { group in
                Section(group.title) {
                    ForEach(group.keys, id: \.self) { key in
                        Text(key.title)
                            .accessibilityLabel(key.spokenTitle)
                            .tag(key)
                    }
                }
            }
        }
        .pickerStyle(.navigationLink)
    }

    private var appRow: some View {
        NavigationLink {
            AppPicker(selection: $app)
        } label: {
            LabeledContent("App", value: app?.name ?? "Choose")
        }
    }

    @ViewBuilder
    private var textRows: some View {
        TextField("Text", text: $text, axis: .vertical)
            .lineLimit(1...6)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        Toggle("Press Return at the End", isOn: $pressesReturn)
    }

    private func choice(isSelected: Bool, label: String, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.2))
                        RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: 2)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Chooses one of the apps on the Mac.
private struct AppPicker: View {
    @Binding var selection: InstalledApp?
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var apps: [InstalledApp] {
        client.installedApps.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        List(apps) { app in
            Button {
                selection = app
                dismiss()
            } label: {
                HStack {
                    Text(app.name)
                    Spacer()
                    if app.bundleID == selection?.bundleID {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    }
                }
                .contentShape(.rect)
            }
            .foregroundStyle(.primary)
            .accessibilityAddTraits(app.bundleID == selection?.bundleID ? .isSelected : [])
        }
        .searchable(text: $search, prompt: "Search Apps")
        .overlay {
            if apps.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle("Choose an App")
        .navigationBarTitleDisplayMode(.inline)
    }
}
