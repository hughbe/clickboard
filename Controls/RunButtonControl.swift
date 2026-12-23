import AppIntents
import ClickboardKit
import SwiftUI
import WidgetKit

@main
struct ClickboardControls: WidgetBundle {
    var body: some Widget {
        RunButtonControl()
        PresentationLiveActivity()
    }
}

/// A control for Control Center, the Lock Screen and the Action button, which runs one of the user's buttons.
struct RunButtonControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "com.hughbe.Clickboard.run-button", provider: Provider()) { value in
            ControlWidgetButton(action: value.button.map(RunButtonIntent.init) ?? RunButtonIntent()) {
                if value.hasFailed, let button = value.button {
                    Label("\(button.title) Didn’t Work", systemImage: "exclamationmark.triangle")
                        .controlWidgetStatus("\(button.title) didn’t work")
                } else {
                    Label(value.button?.title ?? "Choose a Button", systemImage: value.button?.symbol ?? "command.square")
                }
            }
            .tint(.orange)
            .disabled(value.button == nil)
        }
        .displayName("Run a Button")
        .description("Runs one of your buttons on your Mac.")
        .promptsForUserConfiguration()
    }

    nonisolated struct Value {
        var button: ButtonEntity?
        /// Whether the button's last run from outside the app failed.
        var hasFailed = false
    }

    nonisolated struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: ChooseButtonIntent) -> Value {
            Value(button: configuration.button)
        }

        func currentValue(configuration: ChooseButtonIntent) async throws -> Value {
            // The user may have renamed or deleted the button since.
            guard let id = configuration.button?.id, let button = CustomButtons.saved.all.first(where: { $0.id == id }) else {
                return Value()
            }
            return Value(button: ButtonEntity(button), hasFailed: FailedButtons.contains(id))
        }
    }
}

/// Which button a control runs.
struct ChooseButtonIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Button"

    @Parameter(title: "Button")
    var button: ButtonEntity?
}
