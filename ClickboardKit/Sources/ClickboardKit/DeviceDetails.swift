import Foundation
import UniformTypeIdentifiers

/// What a device tells the one it is connected to about itself.
///
/// Both devices send this once they have paired and connected, and again when it changes.
public struct DeviceDetails: Codable, Sendable, Hashable {
    public struct Battery: Codable, Sendable, Hashable {
        /// How full the battery is, in whole percent.
        public var percent: Int
        /// Whether the device is plugged in, even if the battery is full.
        public var isPluggedIn: Bool

        public init(percent: Int, isPluggedIn: Bool) {
            self.percent = min(max(percent, 0), 100)
            self.isPluggedIn = isPluggedIn
        }
    }

    public struct Storage: Codable, Sendable, Hashable {
        /// The space that is free, or that the system can free, in bytes.
        public var available: Int64
        /// The size of the disk in bytes.
        public var total: Int64

        /// Rounds the free space to 100 MB, so that small changes don't have to be sent.
        public init(available: Int64, total: Int64) {
            self.available = max(available, 0) / 100_000_000 * 100_000_000
            self.total = total
        }
    }

    /// The name of the model, such as "MacBook Air (13-inch, M4, 2025)".
    public var model: String
    /// The system and its version, such as "macOS 27.2".
    public var system: String
    /// The battery, or `nil` if the device has none or doesn't say.
    public var battery: Battery?
    /// The disk, or `nil` if the device doesn't say.
    public var storage: Storage?

    public init(model: String, system: String, battery: Battery? = nil, storage: Storage? = nil) {
        self.model = model
        self.system = system
        self.battery = battery
        self.storage = storage
    }

    /// The name of the model with an identifier such as "iPhone18,3", or `nil` if this device's system
    /// doesn't know it.
    public static func modelName(for identifier: String) -> String? {
        UTType(tag: identifier, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)?.localizedDescription
    }
}

extension DeviceDetails.Battery {
    /// Such as "60%" or "60%, plugged in".
    public var summary: String {
        let level = (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
        return isPluggedIn ? "\(level), plugged in" : level
    }
}

extension DeviceDetails.Storage {
    /// Such as "19.1 GB".
    public var availableSummary: String { available.formatted(.byteCount(style: .file)) }

    /// Such as "19.1 GB of 245.11 GB".
    public var summary: String { "\(availableSummary) of \(total.formatted(.byteCount(style: .file)))" }
}
