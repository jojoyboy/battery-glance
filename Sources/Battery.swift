import Foundation
import IOKit

struct Battery {
    let properties: [String: Any]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var result: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = result?.takeRetainedValue() as? [String: Any] else { return nil }
        properties = values
    }

    func number(_ key: String) -> Int? {
        let batteryData = properties["BatteryData"] as? [String: Any]
        return ((properties[key] ?? batteryData?[key]) as? NSNumber)?.intValue
    }

    var charge: Int? {
        guard let current = number("CurrentCapacity"), let maximum = number("MaxCapacity"),
              current >= 0, maximum > 0, current <= maximum else { return nil }
        return Int((100 * Double(current) / Double(maximum)).rounded())
    }

    var capacity: Double? {
        guard let raw = number("AppleRawMaxCapacity"), raw > 0,
              let design = number("DesignCapacity"), design > 0 else { return nil }
        return Double(raw) / Double(design)
    }

    var state: String {
        if properties["IsCharging"] as? Bool == true { return "Charging" }
        if properties["ExternalConnected"] as? Bool == true { return "Plugged in" }
        return "On battery"
    }

    var power: Double? {
        guard let voltage = number("Voltage"), let current = number("InstantAmperage") else { return nil }
        return Double(voltage) * Double(Int32(truncatingIfNeeded: current)) / 1_000_000
    }
}
