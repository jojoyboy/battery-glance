import Foundation

func reading(_ seconds: Int, _ percent: Int?, event: Reading.Event = .sample,
             source: String = "Battery Power", volts: Double? = 12, amps: Double? = -0.6,
             full: Int? = 3600, nominal: Int? = 3600, cpu: Double? = 20,
             uptime: Double? = nil) -> Reading {
    Reading(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(seconds)),
            uptime: uptime ?? Double(seconds), event: event, source: source,
            connected: source == "AC Power", charging: source == "AC Power",
            percent: percent, rawMAh: percent.map { $0 * 36 }, rawFullMAh: full,
            nominalMAh: nominal, designMAh: 4382, reserveMAh: 130, volts: volts, amps: amps,
            celsius: 34, cycles: 919, cpuPercent: cpu, lowPower: false)
}

let normal = (0...44).map { i in
    reading(i * 20, 87 - i / 11, event: i == 0 ? .start : .sample)
}
let steady = Discharge.sessions(normal)[0]
precondition(steady.findings.isEmpty)
precondition(steady.upper.loss == 2 && steady.lower.loss == 2)
precondition(abs(steady.measuredWh - 1.76) < 0.01 && abs(steady.indicatedWh - 1.728) < 0.01)
precondition(steady.assessment.conclusion.contains("consistent with power use"))

let fast = (0...44).map { i in
    reading(i * 20, i < 3 ? 88 - i : 85 - (i - 3) / 11)
}
let fastUpper = Discharge.sessions(fast)[0]
precondition(fastUpper.assessment.conclusion.contains("upper range fell faster"))
let heavyLoad = (0...44).map { i in
    reading(i * 20, i < 13 ? 89 - i / 3 : 84 - (i - 13) / 11, amps: i < 13 ? -2.2 : -0.6)
}
precondition(Discharge.sessions(heavyLoad)[0].assessment.conclusion.contains("Higher power demand"))
let acGauge = Discharge.sessions([reading(0, 85, source: "AC Power", amps: 0.4),
                                 reading(20, 79, source: "AC Power", amps: 0.4)])[0]
precondition(acGauge.assessment.conclusion.contains("without sustained battery draw"))
let stopped = Discharge.sessions([reading(0, 85, event: .start), reading(20, 84), reading(35, 84, event: .stop)])
precondition(stopped.count == 1 && stopped[0].lower.seconds == 35)
let jump = Discharge.sessions([reading(0, 100), reading(20, 85), reading(40, 86)])[0]
precondition(jump.findings.map(\.kind) == ["Drop", "Energy mismatch", "Rebound"])
precondition(jump.upper.loss == 14 && jump.lower.seconds == 0)
precondition(jump.assessment.conclusion.contains("gauge"))
let sag = Discharge.sessions([reading(0, 87), reading(20, 86, volts: 11.5, nominal: 3400)])[0]
precondition(sag.findings.map(\.kind) == ["Voltage sag", "Capacity change"])

precondition(sag.assessment.conclusion.contains("voltage sag"))
let charging = Discharge.sessions([
    reading(0, 90), reading(20, 89), reading(22, 89, event: .plug, source: "AC Power"),
    reading(40, 95, event: .unplug), reading(60, 94)
])
precondition(charging.count == 3 && charging[1].onAC)
precondition(charging.filter { !$0.onAC }.allSatisfy { $0.findings.isEmpty && $0.upper.loss == 1 })
let plugged = Discharge.sessions([
    reading(0, 85, source: "AC Power", amps: 0.4),
    reading(20, 86, source: "AC Power", amps: 0.4),
    reading(40, 85, source: "AC Power", amps: -0.6),
    reading(60, 79, source: "AC Power", amps: -0.6)
])[0]
precondition(plugged.ac.loss == 6 && plugged.upper.seconds == 0 && plugged.lower.seconds == 0)
precondition(plugged.findings.contains { $0.kind == "Charge loss on AC" })
precondition(!plugged.findings.contains { $0.kind == "Rebound" })
let rising = Discharge.sessions([reading(0, 79, source: "AC Power", amps: 0.4),
                                reading(20, 80, source: "AC Power", amps: 0.4)])[0]
precondition(rising.findings.isEmpty && rising.ac.averageW! < 0)
precondition(rising.assessment.conclusion.contains("charging on AC"))
precondition(plugged.assessment.conclusion.contains("supplied power"))
let gaps = Discharge.sessions([
    reading(0, 99), reading(20, 98), reading(21, 98, event: .sleep),
    reading(600, 84, event: .wake), reading(620, 83), reading(800, 75),
    reading(820, 70, uptime: 803)
])
precondition(gaps.count == 4 && gaps.allSatisfy { $0.findings.isEmpty })
let missing = Discharge.sessions([
    reading(0, 86), reading(20, nil, volts: nil, amps: nil, full: nil, nominal: nil, cpu: nil),
    reading(40, 79)
])[0]
precondition(missing.findings.isEmpty && missing.comparedSeconds == 0 && missing.rawSeconds == 0)
precondition(missing.upper.seconds == 0 && missing.lower.seconds == 0)
precondition(missing.assessment.conclusion.contains("Insufficient"))
let telemetry = BatteryTelemetry(["InstantAmperage": NSNumber(value: UInt64.max - 999),
                                  "Voltage": 12000, "Temperature": 3569])
precondition(telemetry.current == -1 && telemetry.power == -12 && telemetry.temperature == 35.69)
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }
let log = try normal.map { try JSONEncoder().encode($0) + Data([10]) }.reduce(Data(), +)
try log.write(to: folder.appendingPathComponent("normal.jsonl"))
try log.write(to: folder.appendingPathComponent("second.jsonl"))
let archive = try DiagnosticArchive(folder: folder)
precondition(archive.sessions.count == 2 && archive.comparison[0].contains("2 cover"))
for ext in ["csv", "json"] {
    let output = folder.appendingPathComponent("export." + ext)
    try archive.export(to: output)
    let data = try Data(contentsOf: output)
    if ext == "json" {
        let export = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition((export["readings"] as! [Any]).count == normal.count * 2)
        let sessions = export["sessions"] as! [[String: Any]]
        precondition(sessions[0]["assessment"] != nil)
    } else {
        precondition(String(decoding: data, as: UTF8.self).contains("consistent with power use"))
    }
}
print("Passed normal discharge, drops, rebounds, voltage sag, capacity changes, AC transitions, AC charge loss and charging, missing data, sleep gaps, sensor units and multi-session exports.")
