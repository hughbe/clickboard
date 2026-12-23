import ClickboardKit
import SwiftUI
import UniformTypeIdentifiers

/// Starts a new button, either an empty one or a suggestion.
struct AddButtonMenu: View {
    let onChoose: (CustomButton) -> Void
    @Environment(RemoteClient.self) private var client

    var body: some View {
        Menu("Add Button", systemImage: "plus") {
            Button("New Button", systemImage: "plus") { onChoose(newButton()) }
            if let app = client.status.frontApp, let bundleID = app.bundleID {
                Button("New Button for \(app.name)", systemImage: "macwindow") {
                    onChoose(newButton(onlyIn: InstalledApp(bundleID: bundleID, name: app.name)))
                }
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

    private func newButton(onlyIn app: InstalledApp? = nil) -> CustomButton {
        CustomButton(title: "", steps: [.shortcut(key: .character("a"), modifiers: [.command])], onlyIn: app)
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
    @State private var export: ButtonBackupDocument?
    @State private var isImporting = false
    /// A backup that the user chose, until they agree to add its buttons.
    @State private var backup: ButtonBackup?
    @State private var alert: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(buttons.groups) { group in
                    Section {
                        ForEach(group.buttons) { button in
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
                        .onDelete { offsets in
                            update(group) { $0.remove(atOffsets: offsets) }
                        }
                        .onMove { offsets, destination in
                            update(group) { $0.move(fromOffsets: offsets, toOffset: destination) }
                        }
                    } header: {
                        Text(group.app.map { "In \($0.name)" } ?? "Always")
                    }
                }
                if !buttons.all.isEmpty {
                    Section {} footer: {
                        Text("Buttons also work from Control Center, the Action button and Siri.")
                    }
                }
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
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Backup", systemImage: "ellipsis") {
                        Button("Back Up Buttons…", systemImage: "square.and.arrow.up") {
                            export = ButtonBackupDocument(backup: ButtonBackup(buttons))
                        }
                        .disabled(buttons.all.isEmpty)
                        Button("Restore Buttons…", systemImage: "square.and.arrow.down") { isImporting = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
            }
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export, contentType: .json, defaultFilename: "Clickboard Buttons"
            ) { result in
                if case .failure(let error) = result { alert = error.localizedDescription }
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json], onCompletion: read)
            .alert(
                backup?.buttons.count == 1 ? "Restore 1 Button?" : "Restore \(backup?.buttons.count ?? 0) Buttons?",
                isPresented: Binding(get: { backup != nil }, set: { if !$0 { backup = nil } }), presenting: backup
            ) { backup in
                Button("Restore") { buttons.restore(backup) }
                Button("Cancel", role: .cancel) {}
            } message: { backup in
                Text("\(backup.buttons.prefix(5).map(\.title).formatted(.list(type: .and)))\(backup.buttons.count > 5 ? " and more" : ""). Changes to these buttons since the backup are lost. Only use files that you trust.")
            }
            .alert("Buttons", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button("OK") {}
            } message: {
                Text(alert ?? "")
            }
        }
    }

    private func read(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            backup = try ButtonBackup(contentsOf: Data(contentsOf: url))
        } catch {
            alert = error.localizedDescription
        }
    }

    private func update(_ group: CustomButtons.Group, change: (inout [CustomButton]) -> Void) {
        var group = group
        change(&group.buttons)
        buttons.update(group)
    }
}

/// A backup as a file for the user to save.
nonisolated private struct ButtonBackupDocument: FileDocument {
    static let readableContentTypes = [UTType.json]

    var backup: ButtonBackup

    init(backup: ButtonBackup) {
        self.backup = backup
    }

    init(configuration: ReadConfiguration) throws {
        backup = try ButtonBackup(contentsOf: configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try backup.data)
    }
}

/// A step while the user edits it. What each kind of step does is kept separately, so that switching
/// between them loses nothing.
private struct StepDraft: Identifiable, Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case shortcut = "Press Shortcut"
        case media = "Press Media Key"
        case app = "Open App"
        case text = "Type Text"
        case window = "Move Window"
        case wait = "Wait"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .shortcut: "command"
            case .media: "playpause"
            case .app: "macwindow"
            case .text: "character.cursor.ibeam"
            case .window: "rectangle.lefthalf.filled"
            case .wait: "clock"
            }
        }
    }

    let id = UUID()
    var kind: Kind
    var key = Key.character("a")
    var modifiers: Set<Modifier> = [.command]
    var mediaKey = MediaKey.playPause
    var app: InstalledApp?
    var text = ""
    var pressesReturn = false
    var windowAction = WindowAction.leftHalf
    var seconds = 1.0

    init(kind: Kind) {
        self.kind = kind
    }

    init(_ step: CustomButton.Step) {
        switch step {
        case .shortcut(let key, let modifiers):
            kind = .shortcut
            self.key = key
            self.modifiers = modifiers
        case .media(let key):
            kind = .media
            mediaKey = key
        case .openApp(let bundleID, let name):
            kind = .app
            app = InstalledApp(bundleID: bundleID, name: name)
        case .type(let text, let pressesReturn):
            kind = .text
            self.text = text
            self.pressesReturn = pressesReturn
        case .window(let action):
            kind = .window
            windowAction = action
        case .wait(let seconds):
            kind = .wait
            self.seconds = seconds
        }
    }

    var step: CustomButton.Step {
        switch kind {
        case .shortcut: .shortcut(key: key, modifiers: modifiers)
        case .media: .media(key: mediaKey)
        case .app: .openApp(bundleID: app?.bundleID ?? "", name: app?.name ?? "")
        case .text: .type(text: text, pressesReturn: pressesReturn)
        case .window: .window(action: windowAction)
        case .wait: .wait(seconds: seconds)
        }
    }
}

/// Edits one button. Changes are kept only when the user taps Save.
struct ButtonForm: View {
    @State private var button: CustomButton
    @State private var steps: [StepDraft]
    /// The step that the user has just added, while they fill it in.
    @State private var addedStep: StepDraft.ID?
    private let isNew: Bool
    private let onSave: (CustomButton) -> Void

    @Environment(\.dismiss) private var dismiss

    init(button: CustomButton, isNew: Bool, onSave: @escaping (CustomButton) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _button = State(initialValue: button)
        _steps = State(initialValue: button.steps.map(StepDraft.init))
    }

    /// The button with everything the user has chosen.
    private var edited: CustomButton {
        var result = button
        result.steps = steps.map(\.step)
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

            if steps.count == 1 {
                Section {
                    StepRows(draft: $steps[0], canWait: false)
                    addStepMenu
                } footer: {
                    if steps[0].kind == .text { StepRows.passwordWarning }
                }
            } else {
                stepList
            }

            Section {
                NavigationLink {
                    AppPicker(selection: $button.onlyIn, noneTitle: "Always")
                } label: {
                    LabeledContent("Show", value: button.onlyIn.map { "In \($0.name)" } ?? "Always")
                }
            } footer: {
                if let app = button.onlyIn {
                    Text("Shows only while \(app.name) is in front.")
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
        .navigationDestination(item: $addedStep) { id in
            StepForm(draft: Binding(
                get: { steps.first { $0.id == id } ?? StepDraft(kind: .shortcut) },
                set: { draft in
                    if let index = steps.firstIndex(where: { $0.id == id }) { steps[index] = draft }
                }
            ))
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

    private var stepList: some View {
        Section {
            ForEach($steps) { $draft in
                NavigationLink {
                    StepForm(draft: $draft)
                } label: {
                    Label {
                        if draft.step.isComplete {
                            Text(draft.step.summary)
                                .lineLimit(1)
                        } else {
                            Text(draft.kind == .app ? "Choose an App" : "Enter the Text")
                                .foregroundStyle(.red)
                        }
                    } icon: {
                        Image(systemName: draft.kind.symbol)
                    }
                }
            }
            .onDelete { steps.remove(atOffsets: $0) }
            .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            addStepMenu
        } header: {
            Text("Steps")
        } footer: {
            Text("Touch and hold a step to move it. Swipe left to delete it.")
        }
    }

    private var addStepMenu: some View {
        Menu {
            ForEach(StepDraft.Kind.allCases) { kind in
                Button(kind.rawValue, systemImage: kind.symbol) {
                    let draft = StepDraft(kind: kind)
                    steps.append(draft)
                    addedStep = draft.id
                }
            }
        } label: {
            // Makes the whole row open the menu.
            Label("Add Step", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .menuOrder(.fixed)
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

/// Edits one of several steps.
private struct StepForm: View {
    @Binding var draft: StepDraft

    var body: some View {
        Form {
            Section {
                StepRows(draft: $draft, canWait: true)
            } footer: {
                switch draft.kind {
                case .text: StepRows.passwordWarning
                case .wait: Text("For apps that need a moment after opening.")
                case .shortcut, .media, .app, .window: EmptyView()
                }
            }
        }
        .navigationTitle("Step")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The rows of a form that say what a step does.
private struct StepRows: View {
    static let passwordWarning = Text("Don’t use this for passwords. The text isn’t hidden.")

    @Binding var draft: StepDraft
    /// Whether the step can be one that only waits. That is no use to a button without other steps.
    let canWait: Bool

    var body: some View {
        Picker("Action", selection: $draft.kind) {
            ForEach(StepDraft.Kind.allCases.filter { canWait || $0 != .wait || draft.kind == .wait }) {
                Text($0.rawValue).tag($0)
            }
        }
        switch draft.kind {
        case .shortcut: shortcutRows
        case .media: mediaRow
        case .app: appRow
        case .text: textRows
        case .window: windowRow
        case .wait: waitRow
        }
    }

    @ViewBuilder
    private var shortcutRows: some View {
        HStack(spacing: 8) {
            ForEach(Modifier.allCases, id: \.self) { modifier in
                Toggle(modifier.symbol, isOn: Binding(
                    get: { draft.modifiers.contains(modifier) },
                    set: { isOn in
                        if isOn { draft.modifiers.insert(modifier) } else { draft.modifiers.remove(modifier) }
                    }
                ))
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(modifier.rawValue.capitalized)
            }
        }
        Picker("Key", selection: $draft.key) {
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

    private var mediaRow: some View {
        Picker("Media Key", selection: $draft.mediaKey) {
            ForEach(MediaKey.allCases) { Text($0.title).tag($0) }
        }
    }

    private var appRow: some View {
        NavigationLink {
            AppPicker(selection: $draft.app)
        } label: {
            LabeledContent("App", value: draft.app?.name ?? "Choose")
        }
    }

    @ViewBuilder
    private var textRows: some View {
        TextField("Text", text: $draft.text, axis: .vertical)
            .lineLimit(1...6)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        Toggle("Press Return at the End", isOn: $draft.pressesReturn)
    }

    private var windowRow: some View {
        Picker("Position", selection: $draft.windowAction) {
            ForEach(WindowAction.allCases) { action in
                Text(action.title).tag(action)
            }
        }
    }

    private var waitRow: some View {
        Stepper(value: $draft.seconds, in: CustomButton.Step.waitingTimes, step: 0.5) {
            LabeledContent("Seconds", value: draft.seconds.formatted())
        }
    }
}

/// Chooses one of the apps on the Mac.
private struct AppPicker: View {
    @Binding var selection: InstalledApp?
    /// The title of the row that chooses no app, or `nil` to leave it out.
    var noneTitle: String?
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    /// The apps that are running, then the rest.
    private var apps: (running: [InstalledApp], others: [InstalledApp]) {
        // Some running apps aren't in the list of installed ones, such as Finder.
        let running = client.status.runningApps.compactMap { app in
            app.bundleID.map { InstalledApp(bundleID: $0, name: app.name) }
        }
        var seen = Set<String>()
        func matching(_ apps: [InstalledApp]) -> [InstalledApp] {
            apps.filter { seen.insert($0.bundleID).inserted && (search.isEmpty || $0.name.localizedStandardContains(search)) }
        }
        return (
            matching(running.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }),
            matching(client.installedApps)
        )
    }

    var body: some View {
        let apps = apps
        List {
            if let noneTitle, search.isEmpty {
                row(noneTitle, app: nil)
            }
            if !apps.running.isEmpty {
                Section("Open Now") {
                    ForEach(apps.running) { row($0.name, app: $0) }
                }
            }
            if !apps.others.isEmpty {
                Section("All Apps") {
                    ForEach(apps.others) { row($0.name, app: $0) }
                }
            }
        }
        .searchable(text: $search, prompt: "Search Apps")
        .overlay {
            if apps.running.isEmpty, apps.others.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle("Choose an App")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, app: InstalledApp?) -> some View {
        let isSelected = app?.bundleID == selection?.bundleID
        return Button {
            selection = app
            dismiss()
        } label: {
            HStack {
                Text(title)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
