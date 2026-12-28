import Foundation
import IOKit

struct Battery {
    let properties: [String: Any]
    private let pack: [String: Any]

    init?(includePack: Bool = true) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var result: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = result?.takeRetainedValue() as? [String: Any] else { return nil }
        properties = values
        let packService = includePack ? IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBatteryPack")) : 0
        var packData: Unmanaged<CFMutableDictionary>?
        if packService != 0 {
            _ = IORegistryEntryCreateCFProperties(packService, &packData, kCFAllocatorDefault, 0)
            IOObjectRelease(packService)
        }
        let packProperties = packData?.takeRetainedValue() as? [String: Any]
        pack = packProperties?["BatteryData"] as? [String: Any] ?? [:]
    }

    func number(_ key: String) -> Int? {
        let batteryData = properties["BatteryData"] as? [String: Any]
        return ((properties[key] ?? batteryData?[key] ?? pack[key]) as? NSNumber)?.intValue
    }

    var charge: Int? {
        guard let current = number("CurrentCapacity"), let maximum = number("MaxCapacity"),
              current >= 0, maximum > 0, current <= maximum else { return nil }
        return Int((100 * Double(current) / Double(maximum)).rounded())
    }

    var telemetry: BatteryTelemetry { BatteryTelemetry(properties, supplemental: pack) }

    var model: String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    var manufactureDate: Date? {
        BatteryManufacture.date(in: properties) ??
        BatteryManufacture.date(in: properties["BatteryData"] as? [String: Any] ?? [:]) ??
        BatteryManufacture.date(in: pack)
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
