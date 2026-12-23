#if os(macOS)
import ClickboardKit
import Foundation
import IOKit
import IOKit.ps

/// Reads what this Mac tells phones about itself.
enum MacDetails {
    /// Everything but the free space, which takes longer to find out.
    static func current() -> DeviceDetails {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let patch = version.patchVersion == 0 ? "" : ".\(version.patchVersion)"
        return DeviceDetails(
            model: model, system: "macOS \(version.majorVersion).\(version.minorVersion)\(patch)", battery: battery()
        )
    }

    static func battery() -> DeviceDetails.Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            // Other sources can be a backup supply for a desktop Mac.
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = details[kIOPSCurrentCapacityKey] as? Int,
                  let full = details[kIOPSMaxCapacityKey] as? Int, full > 0
            else { continue }
            return DeviceDetails.Battery(
                percent: current * 100 / full, isPluggedIn: details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            )
        }
        return nil
    }

    /// The disk that holds the user's files.
    @concurrent
    static func storage() async -> DeviceDetails.Storage? {
        guard let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let available = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity
        else { return nil }
        return DeviceDetails.Storage(available: available, total: Int64(total))
    }

    /// The model's name, such as "MacBook Air (13-inch, M4, 2025)".
    private static var model: String {
        // Only Macs with Apple silicon have this.
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        defer { if product != 0 { IOObjectRelease(product) } }
        if product != 0,
           let name = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data {
            return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
        }
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var identifier = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &identifier, &size, nil, 0)
        return DeviceDetails.modelName(for: String(decoding: identifier.prefix { $0 != 0 }, as: UTF8.self)) ?? "Mac"
    }
}
#endif
