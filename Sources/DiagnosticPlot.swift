import AppKit

final class DiagnosticPlot: NSView {
    private let points: [(Double, Double?)]
    private let estimates: [(Double, Double?)]
    private let label: String
    private let reference: Double?

    init(_ label: String, samples: [Reading], value: (Reading) -> Double?,
         estimate: ((Reading) -> Double?)? = nil, reference: Double? = nil) {
        let start = samples.first?.time ?? Date()
        points = samples.map { ($0.time.timeIntervalSince(start), value($0)) }
        estimates = estimate.map { get in samples.map { ($0.time.timeIntervalSince(start), get($0)) } } ?? []
        self.label = label
        self.reference = reference
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 148).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let values = (points + estimates).compactMap { $0.1 }
        let style = [NSAttributedString.Key.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                     .foregroundColor: NSColor.secondaryLabelColor]
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat) {
            (string as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: style)
        }
        text(label, 0, bounds.height - 16)
        guard let minimum = values.min(), let maximum = values.max() else {
            text("No readings", 0, 55)
            return
        }
        let range = max(maximum - minimum, 0.1)
        let lower = minimum - range * 0.08
        let upper = maximum + range * 0.08
        let area = NSRect(x: 60, y: 23, width: max(1, bounds.width - 74), height: bounds.height - 48)
        let elapsed = max(1, points.last?.0 ?? 0)
        func position(_ seconds: Double, _ value: Double) -> NSPoint {
            NSPoint(x: area.minX + area.width * seconds / elapsed,
                    y: area.minY + area.height * (value - lower) / (upper - lower))
        }
        for value in [minimum, (minimum + maximum) / 2, maximum] {
            let y = position(0, value).y
            text(String(format: "%.2f", value), 0, y - 6)
            NSColor.separatorColor.setStroke()
            NSBezierPath.strokeLine(from: NSPoint(x: area.minX, y: y), to: NSPoint(x: area.maxX, y: y))
            if minimum == maximum { break }
        }
        if let reference, (lower...upper).contains(reference) {
            let path = NSBezierPath()
            path.move(to: position(0, reference))
            path.line(to: position(elapsed, reference))
            path.setLineDash([4, 4], count: 2, phase: 0)
            NSColor.systemOrange.setStroke()
            path.stroke()
        }
        func plot(_ series: [(Double, Double?)], color: NSColor, dashed: Bool) {
            let path = NSBezierPath()
            path.lineWidth = 1.8
            if dashed { path.setLineDash([5, 3], count: 2, phase: 0) }
            var previous = false
            color.setStroke()
            color.setFill()
            for (seconds, value) in series {
                guard let value else { previous = false; continue }
                let point = position(seconds, value)
                if previous { path.line(to: point) } else { path.move(to: point) }
                if series.count < 100 {
                    NSBezierPath(ovalIn: NSRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)).fill()
                }
                previous = true
            }
            path.stroke()
        }
        plot(points, color: .systemTeal, dashed: false)
        plot(estimates, color: .systemPurple, dashed: true)
        text("0", area.minX, 0)
        text(String(format: "%.1f min", elapsed / 60), area.maxX - 55, 0)
    }
}
