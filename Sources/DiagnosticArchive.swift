import Foundation

struct DiagnosticArchive {
    let readings: [Reading]
    let sessions: [Discharge]

    init(folder: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else {
            readings = []
            sessions = []
            return
        }
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        var logs: [[Reading]] = []
        for url in files where url.pathExtension == "jsonl" {
            let data = try Data(contentsOf: url)
            // A crash may leave a partial last line. Only complete records are committed.
            guard let end = data.lastIndex(of: 10) else { continue }
            let log = try data[..<end].split(separator: 10).map { try decoder.decode(Reading.self, from: Data($0)) }
            if !log.isEmpty { logs.append(log) }
        }
        logs.sort { $0[0].time < $1[0].time }
        readings = logs.flatMap { $0 }
        sessions = logs.flatMap(Discharge.sessions)
    }

    struct SessionReport: Encodable {
        let start: Date
        let end: Date
        let supply: String
        let ac: DischargeBand?
        let upper: DischargeBand?
        let lower: DischargeBand?
        let assessment: BatteryAssessment
        let findings: [Finding]
        let report: [String]
    }

    struct ExportReading: Encodable {
        let sample: Reading
        let estimatedMAh: Double?
        let drawW: Double?
    }

    struct Export: Encodable {
        let generated: Date
        let readings: [ExportReading]
        let sessions: [SessionReport]
        let comparison: [String]
    }

    var comparison: [String] {
        let battery = sessions.filter { !$0.onAC }
        let comparable = battery.filter {
            $0.upper.loss >= 2 && $0.lower.loss >= 2 && $0.upper.averageW != nil && $0.lower.averageW != nil
        }
        var result = ["Battery segments: \(battery.count) · AC segments: \(sessions.count - battery.count). \(comparable.count) cover both ranges with at least two points lost in each."]
        if comparable.isEmpty {
            result.append("A full comparison needs ordinary use from near 100% through 85% and below. Repeat on another day at a similar workload.")
        } else {
            let faster = comparable.filter { session in
                guard let top = session.upper.minutesPerPoint, let bottom = session.lower.minutesPerPoint,
                      let upperW = session.upper.averageW, let lowerW = session.lower.averageW else { return false }
                return top < bottom * 0.7 && upperW <= lowerW * 1.3
            }.count
            result.append("\(faster) of \(comparable.count) segments lost points at least 30% faster near full charge without a comparable increase in draw.")
        }
        if battery.count > 1 {
            for session in battery {
                let date = session.samples[0].time.formatted(date: .abbreviated, time: .shortened)
                result.append("\(date) · 100–85% \(session.upper.description) · Below 85% \(session.lower.description)")
            }
        }
        return result
    }

    func export(to url: URL) throws {
        let summaries = sessions.map {
            SessionReport(start: $0.samples[0].time, end: $0.samples[$0.samples.count - 1].time,
                          supply: $0.samples[0].supplyLabel, ac: $0.onAC ? $0.ac : nil,
                          upper: $0.onAC ? nil : $0.upper, lower: $0.onAC ? nil : $0.lower, assessment: $0.assessment, findings: $0.findings, report: $0.report)
        }
        let data: Data
        if url.pathExtension.lowercased() == "csv" {
            let date = ISO8601DateFormatter()
            date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let columns = ["kind", "time", "event", "uptime_s", "source", "external", "adapter_present", "adapter_rated_W", "charging", "percent",
                           "raw_mAh", "estimated_mAh", "raw_full_mAh", "nominal_mAh", "design_mAh", "reserve_mAh",
                           "volts", "amps", "draw_W", "temperature_C", "cycles", "cpu_percent", "low_power", "report"]
            func value<T>(_ item: T?) -> String { item.map { String(describing: $0) } ?? "" }
            func row(_ fields: [String]) -> String {
                fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
            }
            var lines = [row(columns)]
            for r in readings {
                lines.append(row(["telemetry", date.string(from: r.time), r.event.rawValue, value(r.uptime),
                                  value(r.source), value(r.connected), value(r.adapterPresent), value(r.adapterRatedW), value(r.charging), value(r.percent),
                                  value(r.rawMAh), value(r.estimatedMAh), value(r.rawFullMAh), value(r.nominalMAh),
                                  value(r.designMAh), value(r.reserveMAh), value(r.volts), value(r.amps), value(r.drawW),
                                  value(r.celsius), value(r.cycles), value(r.cpuPercent), value(r.lowPower), ""]))
            }
            func reportRow(_ kind: String, _ time: Date, _ message: String) -> String {
                row([kind, date.string(from: time)] + Array(repeating: "", count: columns.count - 3) + [message])
            }
            for summary in summaries {
                let assessment = summary.assessment
                for line in [assessment.conclusion, assessment.evidence, assessment.uncertainty, assessment.nextStep] {
                    lines.append(reportRow("assessment", summary.start, line))
                }
                for line in summary.report { lines.append(reportRow("report", summary.start, line)) }
                for f in summary.findings { lines.append(reportRow("finding", f.time, f.kind + " · " + f.detail)) }
            }
            for line in comparison { lines.append(reportRow("comparison", Date(), line)) }
            data = Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let rows = readings.map { ExportReading(sample: $0, estimatedMAh: $0.estimatedMAh, drawW: $0.drawW) }
            data = try encoder.encode(Export(generated: Date(), readings: rows, sessions: summaries, comparison: comparison))
        }
        try data.write(to: url, options: .atomic)
    }
}
