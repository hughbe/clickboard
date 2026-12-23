import ClickboardKit
import SwiftUI

extension DeviceDetails {
    /// This iPhone or iPad, as it is now.
    @MainActor static var current: DeviceDetails {
        let device = UIDevice.current
        // The level is negative if it isn't known, as in the simulator.
        let battery = device.batteryLevel < 0 ? nil : Battery(
            percent: Int((device.batteryLevel * 100).rounded()), isPluggedIn: device.batteryState == .charging || device.batteryState == .full
        )
        return DeviceDetails(model: modelName(for: modelIdentifier) ?? device.model, system: "\(device.systemName) \(device.systemVersion)", battery: battery)
    }

    /// Such as "iPhone18,3".
    private static var modelIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The battery and free space in a few words, such as "60% · 19.1 GB free". It has to fit
    /// between the buttons at the top of an iPhone.
    var glance: String {
        [battery.map { "\($0.percent)%" }, storage.map { "\($0.availableSummary) free" }].compactMap(\.self).joined(separator: " · ")
    }
}

extension View {
    /// Tells the Mac about this device, and about changes to its battery.
    func reportsDeviceDetails() -> some View { modifier(DeviceDetailsReporter()) }
}

private struct DeviceDetailsReporter: ViewModifier {
    @Environment(RemoteClient.self) private var client

    func body(content: Content) -> some View {
        content
            .onAppear {
                UIDevice.current.isBatteryMonitoringEnabled = true
                client.phoneDetails = .current
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in client.phoneDetails = .current }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in client.phoneDetails = .current }
    }
}

/// What the Mac has said about itself, as a section of a form.
struct MacDetailsSection: View {
    let name: String
    let details: DeviceDetails

    var body: some View {
        Section(name) {
            LabeledContent("Model", value: details.model)
            LabeledContent("System", value: details.system)
            if let battery = details.battery { LabeledContent("Battery", value: battery.summary) }
            if let storage = details.storage { LabeledContent("Free Space", value: storage.summary) }
        }
    }
}
