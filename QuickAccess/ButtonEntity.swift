import AppIntents
import ClickboardKit

/// One of the user's buttons, for Siri, Shortcuts and Control Center.
nonisolated struct ButtonEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Button"
    static let defaultQuery = ButtonQuery()

    var id: UUID
    var title: String
    var symbol: String
    var summary: String

    init(_ button: CustomButton) {
        id = button.id
        title = button.title
        symbol = button.symbol
        summary = button.onlyIn.map { "\(button.summary) in \($0.name)" } ?? button.summary
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(summary)", image: .init(systemName: symbol))
    }
}

nonisolated struct ButtonQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ButtonEntity] {
        CustomButtons.saved.all.filter { identifiers.contains($0.id) }.map(ButtonEntity.init)
    }

    func entities(matching string: String) async throws -> [ButtonEntity] {
        CustomButtons.saved.all.filter { $0.title.localizedStandardContains(string) }.map(ButtonEntity.init)
    }

    func suggestedEntities() async throws -> [ButtonEntity] {
        CustomButtons.saved.all.map(ButtonEntity.init)
    }
}
