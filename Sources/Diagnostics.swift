import AppKit
import IOKit.ps

struct Reading: Codable {
    enum Event: String, Codable {
        case start, sample, unplug, plug, charging, sleep, wake, gap, stop
    }
    let time: Date
    let uptime: Double
    var event: Event
    let source: String?
    let connected: Bool?
    var adapterPresent: Bool? = nil
    var adapterRatedW: Int? = nil
    let charging: Bool?
    let percent: Int?
    let rawMAh: Int?
    let rawFullMAh: Int?
    let nominalMAh: Int?
    let designMAh: Int?
    let reserveMAh: Int?
    let volts: Double?
    let amps: Double?
    let celsius: Double?
    let cycles: Int?
    var cpuPercent: Double?
    let lowPower: Bool

    var onBattery: Bool { source == "Battery Power" && !onAC && charging != true }
    var onAC: Bool { source == "AC Power" || adapterPresent == true || connected == true }
    var supplyLabel: String {
        if onAC { return charging == true ? "AC · Charging" : "AC · Plugged in" }
        return onBattery ? "Battery" : "Unknown source"
    }
    var drawW: Double? {
        guard let amps, let volts else { return nil }
        return -amps * volts
    }
    var estimatedMAh: Double? {
        guard let percent, let nominalMAh else { return nil }
        return Double(percent) * Double(nominalMAh) / 100
    }

    static func capture(_ event: Event) -> Reading {
        let battery = Battery()
        let telemetry = battery?.telemetry
        var supply: [String: Any] = [:]
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                supply = data
                break
            }
        }
        let displayed = supply[kIOPSCurrentCapacityKey] as? Int
        let maximum = supply[kIOPSMaxCapacityKey] as? Int
        let percent = displayed.flatMap { (0...100).contains($0) && maximum == 100 ? $0 : nil }
        let full = battery?.number("AppleRawMaxCapacity").flatMap { $0 > 0 ? $0 : nil }
        return Reading(time: Date(), uptime: ProcessInfo.processInfo.systemUptime, event: event,
                       source: supply[kIOPSPowerSourceStateKey] as? String,
                       connected: battery?.properties["ExternalConnected"] as? Bool,
                       adapterPresent: battery?.properties["AppleRawExternalConnected"] as? Bool,
                       adapterRatedW: (battery?.properties["AdapterDetails"] as? [String: Any])?["Watts"] as? Int,
                       charging: supply[kIOPSIsChargingKey] as? Bool,
                       percent: percent ?? battery?.charge, rawMAh: telemetry?.remaining,
                       rawFullMAh: full, nominalMAh: telemetry?.nominal, designMAh: telemetry?.design,
                       reserveMAh: battery?.number("PackReserve"), volts: telemetry?.voltage,
                       amps: telemetry?.current, celsius: telemetry?.temperature,
                       cycles: battery?.number("CycleCount"), cpuPercent: nil,
                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

private struct CPULoad {
    private var previous: [UInt32]?

    mutating func read() -> Double? {
        var ticks = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &ticks) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let t = ticks.cpu_ticks
        let current = [t.0, t.1, t.2, t.3]
        defer { previous = current }
        guard let previous else { return nil }
        let delta = zip(current, previous).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        return total > 0 ? 100 * (total - delta[Int(CPU_STATE_IDLE)]) / total : nil
    }
}

@MainActor
final class DiagnosticRecorder: NSObject {
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Battery Glance/Diagnostics", isDirectory: true)
    private var output: FileHandle?
    private var timer: Timer?
    private var cpu = CPULoad()
    private var previous: Reading?
    private var sleeping = false
    private var source: CFRunLoopSource?
    private(set) var error: String?
    var changed: (() -> Void)?
    var running: Bool { output != nil }

    func start() {
        guard !running else { return }
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = Self.folder.appendingPathComponent(UUID().uuidString + ".jsonl")
            try Data().write(to: url, options: .withoutOverwriting)
            output = try FileHandle(forWritingTo: url)
            error = nil
        } catch {
            self.error = error.localizedDescription
            changed?()
            return
        }
        cpu = CPULoad()
        sleeping = false
        previous = nil
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        source = IOPSNotificationCreateRunLoopSource({ pointer in
            guard let pointer else { return }
            let recorder = Unmanaged<DiagnosticRecorder>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { recorder.capture(nil) }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        capture(.start)
    }

    func stop() {
        if running { capture(.stop) }
        close()
        changed?()
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        try? output?.close()
        output = nil
    }

    @objc private func willSleep() {
        sleeping = true
        capture(.sleep)
    }

    @objc private func didWake() {
        sleeping = false
        cpu = CPULoad()
        capture(.wake)
    }

    @objc private func sample() { capture(.sample) }

    private func capture(_ event: Reading.Event?) {
        guard let output, !sleeping || event == .sleep || event == .stop else { return }
        var reading = Reading.capture(event ?? .sample)
        if let last = previous, event == nil || event == .sample {
            if last.connected != reading.connected || last.adapterPresent != reading.adapterPresent || last.source != reading.source {
                if reading.onBattery { reading.event = .unplug }
                else if reading.onAC { reading.event = .plug }
                else { reading.event = .gap }
            } else if last.charging != reading.charging {
                reading.event = .charging
            } else if event == nil {
                return
            } else if reading.time.timeIntervalSince(last.time) > 45 {
                reading.event = .gap
            }
        }
        if reading.event != .sample && reading.event != .stop { cpu = CPULoad() }
        reading.cpuPercent = cpu.read()
        do {
            var line = try JSONEncoder().encode(reading)
            line.append(10)
            try output.write(contentsOf: line)
        } catch {
            self.error = error.localizedDescription
            close()
            changed?()
            return
        }
        previous = reading
        timer?.invalidate()
        timer = nil
        if !sleeping && event != .stop {
            let next = Timer(timeInterval: 20, target: self, selector: #selector(sample), userInfo: nil, repeats: false)
            next.tolerance = 2
            RunLoop.main.add(next, forMode: .common)
            timer = next
        }
        changed?()
    }
}
