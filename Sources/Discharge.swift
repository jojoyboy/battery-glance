import Foundation

struct DischargeBand: Codable {
    var seconds = 0.0
    var loss = 0.0
    var wattHours = 0.0
    var poweredSeconds = 0.0
    var cpuSeconds = 0.0
    var cpuTotal = 0.0

    var minutesPerPoint: Double? { loss > 0 ? seconds / loss / 60 : nil }
    var averageW: Double? { poweredSeconds > 0 ? wattHours * 3600 / poweredSeconds : nil }
    var averageCPU: Double? { cpuSeconds > 0 ? cpuTotal / cpuSeconds : nil }

    mutating func add(seconds duration: Double, loss: Double, power: Double?, cpu: Double?) {
        seconds += duration
        self.loss += loss
        if let power {
            poweredSeconds += duration
            wattHours += power * duration / 3600
        }
        if let cpu {
            cpuSeconds += duration
            cpuTotal += cpu * duration
        }
    }

    var description: String {
        guard seconds > 0 else { return "No comparable samples" }
        let change = loss < 0 ? "gained" : "lost"
        var parts = [String(format: "%.1f min · %.1f points %@", seconds / 60, abs(loss), change)]
        if let rate = minutesPerPoint { parts.append(String(format: "%.1f min/point", rate)) }
        if let watts = averageW { parts.append(String(format: "%.1f W", watts)) }
        if let cpu = averageCPU { parts.append(String(format: "%.0f%% CPU", cpu)) }
        return parts.joined(separator: " · ")
    }
}

struct Finding: Codable {
    let time: Date
    let kind: String
    let detail: String
}

struct Discharge {
    let samples: [Reading]
    var onAC: Bool { samples.first?.onAC == true }
    var ac = DischargeBand()
    var upper = DischargeBand()
    var lower = DischargeBand()
    var findings: [Finding] = []
    var measuredWh = 0.0
    var indicatedWh = 0.0
    var comparedSeconds = 0.0
    var rawLossMAh = 0
    var integratedMAh = 0.0
    var rawSeconds = 0.0
    var repeats = 0
    var cpuPowerPairs: [(Double, Double)] = []

    static func sessions(_ log: [Reading]) -> [Discharge] {
        var sessions: [Discharge] = []
        var current: [Reading] = []
        for next in log {
            let available = next.onBattery || next.onAC
            let endpoint = next.event == .stop && available
            let boundary = (next.event != .sample && !endpoint) || !available ||
                current.last.map { !validInterval($0, next) || $0.onAC != next.onAC || $0.charging != next.charging } == true
            if boundary && !current.isEmpty {
                sessions.append(Discharge(current))
                current.removeAll()
            }
            if available && next.event != .sleep && (!endpoint || !current.isEmpty) {
                current.append(next)
            }
            if endpoint && !current.isEmpty {
                sessions.append(Discharge(current))
                current.removeAll()
            }
        }
        if !current.isEmpty { sessions.append(Discharge(current)) }
        return sessions
    }

    static func validInterval(_ a: Reading, _ b: Reading) -> Bool {
        let duration = b.time.timeIntervalSince(a.time)
        let awake = b.uptime - a.uptime
        return duration > 0 && duration <= 45 && awake > 0 && abs(awake - duration) < 3
    }

    init(_ samples: [Reading]) {
        self.samples = samples
        for (a, b) in zip(samples, samples.dropFirst()) {
            let seconds = b.time.timeIntervalSince(a.time)
            if let volts = a.volts, let amps = a.amps, let raw = a.rawMAh,
               volts == b.volts, amps == b.amps, raw == b.rawMAh { repeats += 1 }
            let power: Double?
            if let first = a.drawW, let last = b.drawW, onAC || (first >= 0 && last >= 0) {
                power = (first + last) / 2
                if let cpu = b.cpuPercent { cpuPowerPairs.append((cpu, (first + last) / 2)) }
            } else {
                power = nil
            }
            if let first = a.rawMAh, let last = b.rawMAh, let ampsA = a.amps, let ampsB = b.amps,
               onAC || (ampsA <= 0 && ampsB <= 0) {
                rawLossMAh += first - last
                integratedMAh += -(ampsA + ampsB) / 2 * seconds / 3.6
                rawSeconds += seconds
            }
            if let start = a.percent, let end = b.percent {
                let loss = Double(start - end)
                if onAC {
                    ac.add(seconds: seconds, loss: loss, power: power, cpu: b.cpuPercent)
                    if loss > 0 {
                        let direction = power.map { $0 > 0 ? "battery supplied power" : "no net draw observed" } ?? "power unavailable"
                        flag(b, "Charge loss on AC", "\(start)% → \(end)% · " + direction)
                    }
                }
                // Split an interval crossing 85% proportionally. A plateau at 85% belongs to the upper band.
                let fraction = loss == 0 ? (start >= 85 ? 1.0 : 0.0) :
                    min(1, max(0, Double(max(start, end) - 85) / abs(loss)))
                if !onAC && fraction > 0 {
                    upper.add(seconds: seconds * fraction, loss: loss * fraction, power: power, cpu: b.cpuPercent)
                }
                if !onAC && fraction < 1 {
                    lower.add(seconds: seconds * (1 - fraction), loss: loss * (1 - fraction), power: power, cpu: b.cpuPercent)
                }
                if loss >= 2 { flag(b, "Drop", "\(start)% → \(end)% in \(Int(seconds.rounded())) s") }
                if loss <= -1 && (!onAC || (b.charging == false && (power ?? -1) >= 0)) { flag(b, "Rebound", "\(start)% → \(end)% without charging") }
                if let power, let full = a.rawFullMAh, let volts = a.volts, let endVolts = b.volts {
                    let expected = loss / 100 * Double(full) / 1000 * (volts + endVolts) / 2
                    let observed = power * seconds / 3600
                    measuredWh += observed
                    indicatedWh += expected
                    comparedSeconds += seconds
                    if loss >= 2 && expected - observed > 0.35 && expected > 2 * observed {
                        flag(b, "Energy mismatch", String(format: "%.2f Wh indicated, %.2f Wh estimated from draw", expected, observed))
                    }
                }
            }
            if let start = a.volts, let end = b.volts, let current = a.amps, let next = b.amps,
               start - end >= 0.35, abs(next - current) <= 0.5 {
                flag(b, "Voltage sag", String(format: "%.2f V drop with little current change", start - end))
            }
            for (label, first, last) in [("Nominal", a.nominalMAh, b.nominalMAh), ("Full-charge", a.rawFullMAh, b.rawFullMAh)] {
                if let first, let last, abs(Double(last) - Double(first)) >= Double(first) * 0.02 {
                    flag(b, "Capacity change", "\(label) estimate \(first) → \(last) mAh")
                }
            }
        }
    }

    private mutating func flag(_ sample: Reading, _ kind: String, _ detail: String) {
        findings.append(Finding(time: sample.time, kind: kind, detail: detail))
    }

    var correlation: Double? {
        guard cpuPowerPairs.count >= 5 else { return nil }
        let n = Double(cpuPowerPairs.count)
        let cpu = cpuPowerPairs.reduce(0) { $0 + $1.0 } / n
        let power = cpuPowerPairs.reduce(0) { $0 + $1.1 } / n
        var cross = 0.0, x = 0.0, y = 0.0
        for pair in cpuPowerPairs {
            let dx = pair.0 - cpu, dy = pair.1 - power
            cross += dx * dy
            x += dx * dx
            y += dy * dy
        }
        return x > 0 && y > 0 ? cross / sqrt(x * y) : nil
    }

    var report: [String] {
        var lines: [String]
        if onAC {
            lines = [samples[0].supplyLabel + " · " + ac.description]
            if let watts = ac.averageW {
                lines.append(String(format: "Estimated net battery flow %.2f Wh over %.1f min at %.1f W.", ac.wattHours, ac.poweredSeconds / 60, watts))
            }
            if let rated = samples.last?.adapterRatedW {
                lines.append("Adapter rating \(rated) W. Battery-side power measures pack flow only.")
            }
            if ac.loss > 0 {
                if let watts = ac.averageW, watts > 0 {
                    lines.append("The battery supplied power while plugged in. Check the adapter, cable and workload if this repeats. The readings alone cannot establish why the Mac drew from the battery.")
                } else {
                    lines.append("Charge fell while plugged in. The power readings give limited support for sustained discharge. Check for a change in the capacity estimate or a brief power interruption.")
                }
            } else if ac.loss < 0 {
                lines.append("Charge rose on AC. Negative battery draw indicates energy entering the pack.")
            } else {
                lines.append("Displayed charge held steady on AC. The percentage can lag behind changes in pack current.")
            }
        } else {
            lines = ["100–85% · " + upper.description, "Below 85% · " + lower.description]
        }
        if comparedSeconds > 0 && !onAC {
            lines.append(String(format: "%.2f Wh estimated from draw versus %.2f Wh indicated over %.1f min.",
                                measuredWh, indicatedWh, comparedSeconds / 60))
        }
        if rawSeconds > 0 {
            lines.append(String(format: "Raw charge loss %d mAh versus %.0f mAh integrated from current over %.1f min.",
                                rawLossMAh, integratedMAh, rawSeconds / 60))
        }
        if repeats > 0 {
            lines.append("\(repeats) of \(samples.count - 1) intervals repeated voltage, current and raw charge. Sensor refresh timing limits energy estimates.")
        }
        if let correlation {
            lines.append(String(format: "CPU load and draw correlation r = %.2f across %d intervals. Display, GPU and peripherals also use power.", correlation, cpuPowerPairs.count))
        }
        if !onAC && comparedSeconds >= 120 && indicatedWh > measuredWh * 1.5 && indicatedWh - measuredWh > 0.35 {
            lines.append("Indicated loss exceeded the energy estimate over several minutes. Check for repeated jumps at similar draw before attributing this to the gauge.")
        }
        if onAC {
            lines.append("Positive watts mean discharge. Negative watts mean charging. AC readings are excluded from the unplugged comparison.")
        } else if upper.loss < 2 || lower.loss < 2 {
            lines.append("Too little coverage to compare the two ranges. Record a normal session starting near 100% and continuing below 85%.")
        } else if let top = upper.minutesPerPoint, let bottom = lower.minutesPerPoint,
                  let high = upper.averageW, let low = lower.averageW, top < bottom * 0.7 {
            lines.append(high > low * 1.3 ? "Higher draw near full charge could explain the faster decline. Compare sessions with similar workloads." :
                            "The upper range fell faster at similar or lower draw. Gauge adjustment or reduced usable capacity is plausible. Check whether this repeats.")
        } else {
            lines.append("This session gives limited evidence for a faster decline near full charge. Compare other sessions at similar power.")
        }
        if findings.contains(where: { $0.kind == "Energy mismatch" || $0.kind == "Rebound" }) {
            lines.append("A jump or rebound without matching energy use suggests a gauge correction. Short power spikes between samples can also explain a mismatch.")
        }
        if findings.contains(where: { $0.kind == "Voltage sag" }) {
            lines.append("Voltage fell at similar current. Repeated sag or unexpected shutdowns warrant a battery service assessment.")
        }
        if let first = samples.first?.rawFullMAh, let end = samples.last?.rawFullMAh, first != end {
            lines.append("The raw full-charge estimate moved from \(first) to \(end) mAh during this segment.")
        }
        if let last = samples.last, let full = last.rawFullMAh, let design = last.designMAh, design > 0 {
            lines.append(String(format: "Raw full charge is %.1f%% of design at %@ cycles. Wear can shorten runtime. This ratio varies with conditions.",
                                100 * Double(full) / Double(design), last.cycles.map(String.init) ?? "unknown"))
        }
        lines.append("Energy is estimated from sampled voltage and current. The displayed percentage is rounded and may use a different capacity estimate.")
        return lines
    }
}
