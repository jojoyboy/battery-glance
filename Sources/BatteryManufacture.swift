import Foundation

enum BatteryManufacture {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func date(in properties: [String: Any]) -> Date? {
        for key in ["ManufactureDate", "BatteryManufactureDate", "ManufacturingDate"] {
            if let number = properties[key] as? NSNumber, let parsed = decode(number.uint64Value) { return parsed }
            if let text = properties[key] as? String {
                let digits = text.replacingOccurrences(of: "-", with: "")
                if digits.count == 8, let number = UInt64(digits), let parsed = decode(number) { return parsed }
            }
        }
        return nil
    }

    static func legacyIPadWeek(serial: String?, model: String?) -> Date? {
        // These models launched in 2020, so the legacy one-digit year is unambiguous through 2029.
        guard model == "iPad11,6" || model == "iPad11,7",
              calendar.component(.year, from: Date()) < 2030,
              let serial, serial.utf8.count == 17 else { return nil }
        let digits = serial.utf8.dropFirst(3).prefix(4).map { Int($0) - 48 }
        guard digits.allSatisfy({ (0...9).contains($0) }), (1...7).contains(digits[3]) else { return nil }
        let year = 2020 + digits[0]
        let week = digits[1] * 10 + digits[2]
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        guard let date = iso.date(from: DateComponents(weekday: 2, weekOfYear: week, yearForWeekOfYear: year)),
              iso.component(.weekOfYear, from: date) == week, date <= Date() else { return nil }
        return date
    }

    private static func decode(_ raw: UInt64) -> Date? {
        if (1...UInt64(UInt16.max)).contains(raw) {
            return valid(year: 1980 + Int(raw >> 9), month: Int((raw >> 5) & 15), day: Int(raw & 31))
        }
        if (19_800_101...21_071_231).contains(raw) {
            return valid(year: Int(raw / 10_000), month: Int(raw / 100 % 100), day: Int(raw % 100))
        }
        // Apple Silicon packs six ASCII digits (YYMMDD, year offset 1992) into a little-endian integer.
        guard raw >> 48 == 0 else { return nil }
        let digits = (0..<6).map { Int((raw >> ($0 * 8)) & 255) - 48 }
        guard digits.allSatisfy({ (0...9).contains($0) }) else { return nil }
        return valid(year: 1992 + digits[0] * 10 + digits[1],
                     month: digits[2] * 10 + digits[3], day: digits[4] * 10 + digits[5])
    }

    private static func valid(year: Int, month: Int, day: Int) -> Date? {
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar),
              let date = calendar.date(from: components), date <= Date() else { return nil }
        return date
    }

    static func summary(_ date: Date) -> String {
        let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: calendar.timeZone)
        let age = calendar.dateComponents([.year, .month], from: date, to: Date())
        var parts: [String] = []
        if let years = age.year, years > 0 { parts.append(years == 1 ? "1 year" : "\(years) years") }
        if let months = age.month, months > 0 { parts.append(months == 1 ? "1 month" : "\(months) months") }
        let description = parts.isEmpty ? "under 1 month old" : parts.joined(separator: ", ") + " old"
        return "\(date.formatted(dateStyle)) (\(description))"
    }
}
