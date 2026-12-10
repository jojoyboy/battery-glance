import Foundation

struct BatteryTelemetry: Codable, Sendable {
    let remaining: Int?
    let full: Int?
    let design: Int?
    let nominal: Int?
    let temperature: Double?
    let voltage: Double?
    let current: Double?

    init(_ properties: [String: Any], supplemental: [String: Any] = [:]) {
        let details = properties["BatteryData"] as? [String: Any] ?? [:]
        func number(_ key: String) -> Int? {
            ((properties[key] ?? details[key] ?? supplemental[key]) as? NSNumber)?.intValue
        }
        func positive(_ key: String) -> Int? {
            number(key).flatMap { $0 > 0 ? $0 : nil }
        }
        remaining = number("AppleRawCurrentCapacity").flatMap { $0 >= 0 ? $0 : nil }
        nominal = positive("NominalChargeCapacity")
        full = positive("AppleRawMaxCapacity") ?? nominal
        design = positive("DesignCapacity")
        temperature = number("Temperature").map { Double($0) / 100 }.flatMap { (-20...85).contains($0) ? $0 : nil }
        voltage = (positive("AppleRawBatteryVoltage") ?? positive("Voltage")).map { Double($0) / 1_000 }
        current = (number("InstantAmperage") ?? number("Amperage")).map {
            Double(Int32(truncatingIfNeeded: $0)) / 1_000
        }
    }

    var power: Double? {
        guard let voltage, let current else { return nil }
        return voltage * current
    }

    var capacityRows: [(String, String)] {
        var rows: [(String, String)] = []
        if let full { rows.append(("Full-charge capacity", "\(full.formatted()) mAh")) }
        if let design { rows.append(("Design capacity", "\(design.formatted()) mAh")) }
        if let nominal, nominal != full { rows.append(("Nominal charge capacity", "\(nominal.formatted()) mAh")) }
        return rows
    }

    var rows: [(String, String)] {
        var rows = capacityRows
        if let remaining { rows.insert(("Remaining capacity", "\(remaining.formatted()) mAh"), at: 0) }
        if let temperature { rows.append(("Battery temperature", "\(temperature.formatted(.number.precision(.fractionLength(1)))) °C")) }
        if let voltage { rows.append(("Battery voltage", "\(voltage.formatted(.number.precision(.fractionLength(2)))) V")) }
        if let current { rows.append(("Battery current", "\(String(format: "%+.2f", current)) A")) }
        if let power { rows.append(("Battery-side power", "\(String(format: "%+.2f", power)) W")) }
        return rows
    }
}
