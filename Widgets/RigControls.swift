import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, Lock Screen and Action button controls. Each one wakes the
/// app in the background, which reconnects to the rig and sends the command.
struct StartHeatingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.monklabs.rigsapp.start") {
            ControlWidgetButton(action: StartSessionIntent()) {
                Label("Start Heating", systemImage: "flame")
            }
        }
        .displayName("Start Heating")
        .description("Starts a session on your Switch 2.")
    }
}

/// Starts a session at one chosen preset: pick it when adding the control.
struct HeatPresetControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "org.monklabs.rigsapp.heatPreset", intent: HeatPresetConfiguration.self) { config in
            ControlWidgetButton(action: StartSessionIntent(preset: config.preset)) {
                Label("Heat Preset \(config.preset.rawValue)", systemImage: "flame.fill")
            }
        }
        .displayName("Heat a Preset")
        .description("Switches your Switch 2 to a preset and starts a session.")
    }
}

struct HeatPresetConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Preset to Heat"

    @Parameter(title: "Preset", default: .one)
    var preset: PresetSlot
}

struct StopHeatingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.monklabs.rigsapp.stop") {
            ControlWidgetButton(action: StopSessionIntent()) {
                Label("Stop Heating", systemImage: "stop.fill")
            }
        }
        .displayName("Stop Heating")
        .description("Stops the session on your Switch 2.")
    }
}
