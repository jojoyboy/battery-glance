import Foundation

struct BatteryAssessment: Encodable {
    let conclusion: String
    let evidence: String
    let uncertainty: String
    let nextStep: String
}

extension Discharge {
    var assessment: BatteryAssessment {
        let repeatCheck = "Compare another ordinary session with similar load. Keep recording through the next unexpected change."
        guard samples.count > 1 else {
            return BatteryAssessment(conclusion: "Waiting for a second reading",
                                     evidence: "Only one sample is available.",
                                     uncertainty: "A single reading cannot establish a rate of change.",
                                     nextStep: "Leave recording on during normal use.")
        }
        if onAC { return assessAC() }
        if findings.contains(where: { $0.kind == "Voltage sag" }) {
            return BatteryAssessment(conclusion: "Possible voltage sag under load",
                                     evidence: "Voltage dropped at least 0.35 V while current changed by at most 0.5 A.",
                                     uncertainty: "A short load spike between readings could produce this pattern. A single drop cannot establish cell damage.",
                                     nextStep: "If the drop repeats or the Mac shuts down unexpectedly, request a battery service assessment.")
        }
        let mismatch = findings.contains { $0.kind == "Energy mismatch" }
        let rebound = findings.contains { $0.kind == "Rebound" }
        let sustained = comparedSeconds >= 120 && indicatedWh > measuredWh * 1.5 && indicatedWh - measuredWh > 0.35
        if mismatch || rebound || sustained {
            let evidence = findings.first { $0.kind == "Energy mismatch" || $0.kind == "Rebound" }?.detail ??
                String(format: "The display implied %.2f Wh of loss against %.2f Wh estimated from draw.", indicatedWh, measuredWh)
            return BatteryAssessment(conclusion: "A battery gauge adjustment is plausible",
                                     evidence: evidence,
                                     uncertainty: "A missed power spike, rounding or a changing full-charge estimate could affect this comparison.",
                                     nextStep: repeatCheck)
        }
        if let top = upper.minutesPerPoint, let bottom = lower.minutesPerPoint, upper.loss >= 2, lower.loss >= 2,
           let high = upper.averageW, let low = lower.averageW, low > 0,
           upper.poweredSeconds >= upper.seconds * 0.8, lower.poweredSeconds >= lower.seconds * 0.8,
           top < bottom * 0.7 {
            let evidence = String(format: "Above 85%% each point took %.1f min at %.1f W. Below 85%% it took %.1f min at %.1f W.", top, high, bottom, low)
            if high > low * 1.3 {
                return BatteryAssessment(conclusion: "Higher power demand may explain the faster drop",
                                         evidence: evidence,
                                         uncertainty: "Battery power includes the display, processor and peripherals. CPU load alone cannot identify the cause.",
                                         nextStep: "Compare another session at similar power across both ranges.")
            }
            return BatteryAssessment(conclusion: "The upper range fell faster at similar or lower power",
                                     evidence: evidence,
                                     uncertainty: "Gauge adjustment and reduced usable capacity can both produce this pattern.",
                                     nextStep: repeatCheck)
        }
        if findings.contains(where: { $0.kind == "Capacity change" }) {
            return BatteryAssessment(conclusion: "The battery revised its capacity estimate",
                                     evidence: "A full-charge estimate changed by at least 2% in one interval.",
                                     uncertainty: "Temperature, load and gauge updates can change this estimate during ordinary use.",
                                     nextStep: repeatCheck)
        }
        guard comparedSeconds >= 120, measuredWh > 0, comparedSeconds >= (upper.seconds + lower.seconds) * 0.8 else {
            return BatteryAssessment(conclusion: "Insufficient evidence to explain the drop",
                                     evidence: "The session needs at least two minutes of paired charge and power readings with 80% coverage.",
                                     uncertainty: "Missing or short intervals prevent a reliable energy comparison.",
                                     nextStep: "Record a longer stretch of normal use.")
        }
        let consistent = abs(indicatedWh - measuredWh) <= max(0.35, measuredWh * 0.3)
        let evidence = String(format: "Estimated draw was %.2f Wh. Displayed loss implied %.2f Wh over %.1f min.",
                              measuredWh, indicatedWh, comparedSeconds / 60)
        let limited = upper.loss < 2 || lower.loss < 2
        return BatteryAssessment(conclusion: consistent ? "The observed drop is consistent with power use" : "The two energy estimates differ",
                                 evidence: evidence,
                                 uncertainty: limited ? "This segment cannot explain the full-charge drop. It lacks enough readings on both sides of 85%." :
                                    "The display rounds to whole points and battery sensors may repeat readings.",
                                 nextStep: limited ? "Record normal use from near full charge through 85% and below." : repeatCheck)
    }

    private func assessAC() -> BatteryAssessment {
        let next = "If charge falls again on AC, check the charger and cable and compare the readings with the workload at that time."
        guard let watts = ac.averageW, ac.poweredSeconds >= ac.seconds * 0.8, ac.seconds > 0 else {
            return BatteryAssessment(conclusion: "AC power flow is uncertain",
                                     evidence: "Too few current and voltage readings were available.",
                                     uncertainty: "A change in displayed charge alone cannot establish battery flow.",
                                     nextStep: "Keep recording while plugged in to capture the next change.")
        }
        let change: String
        if ac.loss == 0, let start = samples.first?.percent, let end = samples.last?.percent, start == end {
            change = "The display held at \(start)%"
        } else {
            change = String(format: "The display changed by %+.1f points", -ac.loss)
        }
        var evidence = change + String(format: " over %.1f min. Average battery draw was %+.1f W.", ac.seconds / 60, watts)
        if rawSeconds > 0 && rawLossMAh != 0 {
            evidence += " Raw charge \(rawLossMAh < 0 ? "rose" : "fell") by \(abs(rawLossMAh)) mAh."
        }
        let uncertainty = "Battery power measures the pack only. It cannot establish the power delivered by the adapter."
        if ac.loss > 0 && watts > 0 {
            return BatteryAssessment(conclusion: "The battery supplied power while plugged in",
                                     evidence: evidence, uncertainty: uncertainty, nextStep: next)
        }
        if ac.loss > 0 {
            return BatteryAssessment(conclusion: "Displayed charge fell without sustained battery draw",
                                     evidence: evidence,
                                     uncertainty: "A gauge adjustment or a short interruption between samples could explain the drop.",
                                     nextStep: next)
        }
        if watts < 0 {
            return BatteryAssessment(conclusion: "The battery was charging on AC",
                                     evidence: evidence,
                                     uncertainty: "Whole-percent readings can lag behind rising raw charge. This interval cannot explain an earlier drop.",
                                     nextStep: "Keep recording on AC if the percentage starts to fall again.")
        }
        return BatteryAssessment(conclusion: watts > 0 ? "The battery supplied some power on AC" : "Battery charge held steady on AC",
                                 evidence: evidence, uncertainty: uncertainty, nextStep: next)
    }
}
