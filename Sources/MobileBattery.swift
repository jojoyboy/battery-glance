import Foundation

struct MobileBattery: Codable, Sendable {
    let identifier: String
    let name: String
    let kind: String
    let model: String?
    let connection: String
    let charge: Int?
    let charging: Bool?
    let cycles: Int?
    let maximumCapacity: Int?
    let capacityVsDesign: Double?
    let manufactureDate: Date?
    let manufactureDateIsWeek: Bool
    let telemetry: BatteryTelemetry

    init(identifier: String, name: String, kind: String, model: String?, connection: String, charge: Int?, charging: Bool?,
         diagnostics: [String: Any] = [:]) {
        self.identifier = identifier
        self.name = name
        self.kind = kind
        self.model = model
        self.connection = connection
        self.charge = charge
        self.charging = charging
        let details = diagnostics["BatteryData"] as? [String: Any] ?? [:]
        func reading(_ key: String) -> NSNumber? {
            (diagnostics[key] ?? details[key]) as? NSNumber
        }
        cycles = (reading("CycleCount")?.intValue).flatMap { $0 >= 0 ? $0 : nil }
        maximumCapacity = (reading("MaximumCapacityPercent")?.intValue).flatMap { (0...100).contains($0) ? $0 : nil }
        let full = reading("AppleRawMaxCapacity") ?? reading("NominalChargeCapacity")
        if let full = full?.doubleValue, let design = reading("DesignCapacity")?.doubleValue, full > 0, design > 0 {
            capacityVsDesign = full / design
        } else {
            capacityVsDesign = nil
        }
        telemetry = BatteryTelemetry(diagnostics)
        let reported = BatteryManufacture.date(in: diagnostics) ?? BatteryManufacture.date(in: details)
        let estimated = reported == nil ? BatteryManufacture.legacyIPadWeek(
            serial: (diagnostics["Serial"] ?? details["Serial"]) as? String, model: model
        ) : nil
        manufactureDate = reported ?? estimated
        manufactureDateIsWeek = estimated != nil
    }

    var hasDiagnostics: Bool {
        cycles != nil || capacityVsDesign != nil || maximumCapacity != nil || manufactureDate != nil
    }

    var summary: String {
        let level = charge.map { "\($0)% charged" } ?? "Charge unavailable"
        let state = charging == true ? " · Charging" : ""
        let capacity = capacityVsDesign.map {
            " · \($0.formatted(.percent.precision(.fractionLength(1)))) capacity vs. design"
        } ?? ""
        let health = maximumCapacity.map { " · \($0)% reported maximum capacity" } ?? ""
        let cycleCount = cycles.map { " · \($0) cycles" } ?? ""
        return "\(name) · \(connection) · \(level)\(state)\(capacity)\(health)\(cycleCount)"
    }
}

enum MobileBatteryScan: Sendable {
    case unavailable
    case devices([MobileBattery])

    var batteries: [MobileBattery] {
        if case .devices(let batteries) = self { return batteries }
        return []
    }

    static func merged(primary: Self?, fallback: [MobileBattery]) -> Self {
        if case .unavailable = primary, fallback.isEmpty { return .unavailable }
        var result = Dictionary(uniqueKeysWithValues: fallback.map { ($0.identifier.lowercased(), $0) })
        for battery in primary?.batteries ?? [] { result[battery.identifier.lowercased()] = battery }
        return .devices(result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    static func read() -> Self {
        guard let service = MobileDevice() else { return .unavailable }
        return .devices(service.read())
    }
}

private struct MobileDevice {
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias DeviceCall = @convention(c) (UnsafeRawPointer) -> Int32
    private typealias CopyValue = @convention(c) (UnsafeRawPointer, CFString?, CFString?, UInt32) -> Unmanaged<CFTypeRef>?

    private let createList: CreateList
    private let interface: DeviceCall
    private let connect: DeviceCall
    private let disconnect: DeviceCall
    private let paired: DeviceCall
    private let validate: DeviceCall
    private let start: DeviceCall
    private let stop: DeviceCall
    private let copyValue: CopyValue
    private let diagnostics: Diagnostics?

    // Keep Apple's framework loaded for the process. It can own background callbacks.
    private static let frameworkPaths: [String] = [
        "/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
        "/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice"
    ]
    private static let library = frameworkPaths.lazy.compactMap { dlopen($0, RTLD_LAZY | RTLD_LOCAL) }.first

    init?() {
        guard let library = Self.library else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let createList = symbol("AMDCreateDeviceList", as: CreateList.self),
              let interface = symbol("AMDeviceGetInterfaceType", as: DeviceCall.self),
              let connect = symbol("AMDeviceConnect", as: DeviceCall.self),
              let disconnect = symbol("AMDeviceDisconnect", as: DeviceCall.self),
              let paired = symbol("AMDeviceIsPaired", as: DeviceCall.self),
              let validate = symbol("AMDeviceValidatePairing", as: DeviceCall.self),
              let start = symbol("AMDeviceStartSession", as: DeviceCall.self),
              let stop = symbol("AMDeviceStopSession", as: DeviceCall.self),
              let copyValue = symbol("AMDeviceCopyValue", as: CopyValue.self) else { return nil }
        self.createList = createList
        self.interface = interface
        self.connect = connect
        self.disconnect = disconnect
        self.paired = paired
        self.validate = validate
        self.start = start
        self.stop = stop
        self.copyValue = copyValue
        self.diagnostics = Diagnostics(library: library)
    }

    func read() -> [MobileBattery] {
        guard let list = createList()?.takeRetainedValue() else { return [] }
        return withExtendedLifetime(list) {
            var devices: [String: MobileBattery] = [:]
            for index in 0..<CFArrayGetCount(list) {
                guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
                let connection: String
                switch interface(device) {
                case 1: connection = "USB"
                case 2: connection = "Wi-Fi"
                default: continue
                }
                guard let (id, battery) = read(device, connection: connection) else { continue }
                if devices[id]?.connection != "USB" { devices[id] = battery }
            }
            return devices.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func percent(_ number: NSNumber?) -> Int? {
        guard let value = number?.intValue, (0...100).contains(value) else { return nil }
        return value
    }

    private func read(_ device: UnsafeRawPointer, connection: String) -> (String, MobileBattery)? {
        guard connect(device) == 0 else { return nil }
        defer { _ = disconnect(device) }
        guard paired(device) == 1, validate(device) == 0, start(device) == 0 else { return nil }
        defer { _ = stop(device) }

        func metadata(_ key: String) -> String? {
            copyValue(device, nil, key as CFString, 0)?.takeRetainedValue() as? String
        }
        guard let kind = metadata("DeviceClass"), kind == "iPhone" || kind == "iPad",
              let id = metadata("UniqueDeviceID") else { return nil }
        let domain = "com.apple.mobile.battery" as CFString
        let data = copyValue(device, domain, nil, 0)?.takeRetainedValue() as? [String: Any] ?? [:]
        func value(_ key: String) -> NSNumber? {
            if let number = data[key] as? NSNumber { return number }
            return copyValue(device, domain, key as CFString, 0)?.takeRetainedValue() as? NSNumber
        }
        let charge = percent(value("BatteryCurrentCapacity"))
        let charging = value("BatteryIsCharging")?.boolValue
        let diagnostics = diagnostics?.read(device) ?? [:]
        return (id, MobileBattery(identifier: id, name: metadata("DeviceName") ?? kind, kind: kind, model: metadata("ProductType"), connection: connection,
                                  charge: charge, charging: charging, diagnostics: diagnostics))
    }
}

private struct Diagnostics {
    private typealias Start = @convention(c) (UnsafeRawPointer, CFString, CFDictionary?, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>) -> Int32
    private typealias Send = @convention(c) (CFTypeRef, CFDictionary, CFIndex) -> Int32
    private typealias Receive = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>, UnsafeMutablePointer<CFIndex>) -> Int32
    private typealias Invalidate = @convention(c) (CFTypeRef) -> Void

    private let start: Start
    private let send: Send
    private let receive: Receive
    private let invalidate: Invalidate

    init?(library: UnsafeMutableRawPointer) {
        guard let start = dlsym(library, "AMDeviceSecureStartService"),
              let send = dlsym(library, "AMDServiceConnectionSendMessage"),
              let receive = dlsym(library, "AMDServiceConnectionReceiveMessage"),
              let invalidate = dlsym(library, "AMDServiceConnectionInvalidate") else { return nil }
        self.start = unsafeBitCast(start, to: Start.self)
        self.send = unsafeBitCast(send, to: Send.self)
        self.receive = unsafeBitCast(receive, to: Receive.self)
        self.invalidate = unsafeBitCast(invalidate, to: Invalidate.self)
    }

    func read(_ device: UnsafeRawPointer) -> [String: Any]? {
        var reference: Unmanaged<CFTypeRef>?
        let service = "com.apple.mobile.diagnostics_relay" as CFString
        guard start(device, service, nil, &reference) == 0,
              let connection = reference?.takeRetainedValue() else { return nil }
        defer { invalidate(connection) }

        let request = ["Request": "IORegistry", "EntryClass": "AppleSmartBattery"] as CFDictionary
        guard send(connection, request, CFPropertyListFormat.xmlFormat_v1_0.rawValue) == 0 else { return nil }
        var response: Unmanaged<CFTypeRef>?
        var format: CFIndex = 0
        guard receive(connection, &response, &format) == 0,
              let reply = response?.takeRetainedValue() as? [String: Any],
              reply["Status"] as? String == "Success",
              let result = reply["Diagnostics"] as? [String: Any] else { return nil }
        return result["IORegistry"] as? [String: Any] ?? result
    }
}
