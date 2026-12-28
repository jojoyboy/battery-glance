import AppKit
import IOKit.ps

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let updater = Updater()
    private let recorder = DiagnosticRecorder()
    private var selectedSession: Date?
    private enum Appearance: Int, CaseIterable {
        case system, light, dark

        var title: String {
            switch self {
            case .system: return "System"
            case .light: return "Light"
            case .dark: return "Dark"
            }
        }

        var name: NSAppearance.Name? {
            switch self {
            case .system: return nil
            case .light: return .aqua
            case .dark: return .darkAqua
            }
        }
    }
    private var appearance = Appearance(rawValue: UserDefaults.standard.integer(forKey: "appearance")) ?? .system
    private struct SavedDiagnostics: Codable {
        let battery: MobileBattery
        let observed: Date
    }
    private var savedDiagnostics: [String: SavedDiagnostics] = {
        guard let data = UserDefaults.standard.data(forKey: "mobileBatteryDiagnostics"),
              let saved = try? JSONDecoder().decode([String: SavedDiagnostics].self, from: data) else { return [:] }
        return saved
    }()
    private var powerSource: CFRunLoopSource?
    private var deviceScan: Task<Void, Never>?
    private var deviceResult: MobileBatteryScan?
    private weak var deviceMenu: NSMenu?
    private var statusWindow: NSWindow?
    private weak var tabPicker: NSSegmentedControl?
    private weak var detailPane: NSScrollView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance()
        recorder.changed = { [weak self] in
            guard let self, self.tabPicker?.selectedSegment == 3 else { return }
            self.renderSelectedTab()
        }
        status.button?.image = NSImage(systemSymbolName: "battery.75percent", accessibilityDescription: "Battery Glance")
        status.button?.imagePosition = .imageLeading
        status.menu = menu
        menu.delegate = self
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ pointer in
            guard let pointer else { return }
            let app = Unmanaged<App>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { app.refreshTitle() }
        }, context)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        refreshTitle()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.updater.check() }
        }.tolerance = 300
        showStatus(nil)
        Task { await updater.check() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.stop()
    }

    func windowWillClose(_ notification: Notification) {
        statusWindow = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showStatus(nil)
        return false
    }

    private func refreshTitle() {
        status.button?.title = Battery(includePack: false)?.charge.map { " \($0)%" } ?? ""
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        if let battery = Battery() {
            add(battery.state)
            if let capacity = battery.capacity {
                add("Capacity vs. design  \(capacity.formatted(.percent.precision(.fractionLength(1))))")
            }
            if let raw = battery.number("AppleRawMaxCapacity"), let design = battery.number("DesignCapacity"), raw > 0, design > 0 {
                add("Full charge  \(raw) / \(design) mAh")
            }
            if let cycles = battery.number("CycleCount") { add("Cycles  \(cycles)") }
            if let date = battery.manufactureDate { add("Battery made \(BatteryManufacture.summary(date))") }
            if let power = battery.power { add("Battery power  \(String(format: "%+.1f", power)) W") }
        } else {
            add("Internal battery unavailable")
        }
        menu.addItem(.separator())
        let devices = NSMenu()
        let deviceItem = menu.addItem(withTitle: "iPhone & iPad", action: nil, keyEquivalent: "")
        deviceItem.submenu = devices
        deviceMenu = devices
        populateDevices(devices, with: deviceResult)
        scanDevices()
        menu.addItem(withTitle: recorder.running ? "Diagnostics · Recording" : "Battery Diagnostics…",
                     action: #selector(openDiagnostics), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Battery Glance", action: #selector(showStatus(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(check), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Battery Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    private func scanDevices() {
        guard deviceScan == nil else { return }
        deviceScan = Task {
            enum ScanResult: Sendable {
                case primary(MobileBatteryScan)
                case fallback([MobileBattery])
            }
            await withTaskGroup(of: ScanResult.self) { group in
                group.addTask {
                    let scan = await Task.detached(priority: .utility) { MobileBatteryScan.read() }.value
                    return .primary(scan)
                }
                group.addTask {
                    let scan = await Task.detached(priority: .utility) { IPv4Battery.read(onlyMissing: true) }.value
                    return .fallback(scan)
                }
                var primary: MobileBatteryScan?
                var fallback: [MobileBattery] = []
                for await result in group {
                    switch result {
                    case .primary(let scan): primary = scan
                    case .fallback(let scan): fallback = scan
                    }
                    if primary != nil || !fallback.isEmpty {
                        showDevices(MobileBatteryScan.merged(primary: primary, fallback: fallback))
                    }
                }
            }
            deviceScan = nil
            renderSelectedTab()
        }
    }

    private func showDevices(_ result: MobileBatteryScan) {
        deviceResult = result
        let now = Date()
        let fresh = result.batteries.filter(\.hasDiagnostics)
        if !fresh.isEmpty {
            savedDiagnostics = savedDiagnostics.filter { now.timeIntervalSince($0.value.observed) < 30 * 86_400 }
            for device in fresh {
                savedDiagnostics[device.identifier.lowercased()] = SavedDiagnostics(battery: device, observed: now)
            }
            if let data = try? JSONEncoder().encode(savedDiagnostics) {
                UserDefaults.standard.set(data, forKey: "mobileBatteryDiagnostics")
            }
        }
        if let deviceMenu { populateDevices(deviceMenu, with: result) }
        renderSelectedTab()
    }

    private func deviceRows(_ result: MobileBatteryScan?) -> [String] {
        switch result {
        case nil: return ["Looking for paired devices…"]
        case .unavailable: return ["Device access unavailable on this Mac"]
        case .devices(let devices):
            return devices.isEmpty ? ["No reachable iPhone or iPad", "Connect and trust this Mac in Finder, or check Local Network access for Wi-Fi."] : devices.map(\.summary)
        }
    }

    private func populateDevices(_ menu: NSMenu, with result: MobileBatteryScan?) {
        menu.removeAllItems()
        for row in deviceRows(result) { menu.addItem(withTitle: row, action: nil, keyEquivalent: "") }
    }

    @objc private func showStatus(_ sender: Any?) {
        if statusWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 710, height: 630),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Battery Glance"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentMinSize = NSSize(width: 655, height: 410)
            window.center()
            statusWindow = window

            let tabs = NSSegmentedControl(labels: ["Mac", "iPhone", "iPad", "Diagnostics"], trackingMode: .selectOne,
                                          target: self, action: #selector(selectTab))
            tabs.selectedSegment = 0
            tabPicker = tabs
            let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
            let updates = NSButton(title: "Check for Updates…", target: self, action: #selector(check))
            let appearancePicker = NSPopUpButton()
            appearancePicker.addItems(withTitles: Appearance.allCases.map(\.title))
            appearancePicker.selectItem(at: appearance.rawValue)
            appearancePicker.target = self
            appearancePicker.action = #selector(changeAppearance(_:))
            appearancePicker.setAccessibilityLabel("Appearance")
            appearancePicker.toolTip = "Appearance"
            let controls = NSStackView(views: [tabs, NSView(), appearancePicker, refresh, updates])
            controls.spacing = 8
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = false
            detailPane = scroll

            let content = NSView()
            controls.translatesAutoresizingMaskIntoConstraints = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(controls)
            content.addSubview(scroll)
            NSLayoutConstraint.activate([
                controls.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                controls.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                controls.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
                scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
                scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)
            ])
            window.contentView = content
        }
        NSApp.setActivationPolicy(.regular)
        statusWindow?.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [])
        refresh()
    }

    @objc private func changeAppearance(_ sender: NSPopUpButton) {
        guard let selected = Appearance(rawValue: sender.indexOfSelectedItem) else { return }
        appearance = selected
        UserDefaults.standard.set(selected.rawValue, forKey: "appearance")
        applyAppearance()
    }

    private func applyAppearance() {
        NSApp.appearance = appearance.name.flatMap { NSAppearance(named: $0) }
    }

    @objc private func openDiagnostics() {
        showStatus(nil)
        tabPicker?.selectedSegment = 3
        renderSelectedTab()
    }

    @objc private func selectTab() { renderSelectedTab() }

    @objc private func refresh() {
        if tabPicker?.selectedSegment != 3 { scanDevices() }
        renderSelectedTab()
    }

    private func renderSelectedTab() {
        guard let pane = detailPane, let tab = tabPicker?.selectedSegment else { return }
        let document = BatteryDetailView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        if tab == 3 {
            diagnosticsContent(stack)
        } else if tab == 0 {
            if let battery = Battery() {
                var rows: [(String, String)] = [("Power state", battery.state)]
                if let model = battery.model { rows.append(("Model identifier", model)) }
                if let cycles = battery.number("CycleCount") { rows.append(("Charge cycles", cycles.formatted())) }
                rows.append(("Battery manufactured", battery.manufactureDate.map(BatteryManufacture.summary) ?? "Unavailable"))
                rows += battery.telemetry.rows
                rows.append(("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))
                stack.addArrangedSubview(card(title: "This Mac", charge: battery.charge, capacity: battery.capacity, rows: rows))
            } else {
                stack.addArrangedSubview(NSTextField(labelWithString: "Internal battery unavailable"))
            }
        } else {
            let kind = tab == 1 ? "iPhone" : "iPad"
            let devices = deviceResult?.batteries.filter { $0.kind == kind } ?? []
            for battery in devices {
                var rows = [("Connection", battery.connection)]
                if let model = battery.model { rows.append(("Model identifier", model)) }
                if let charging = battery.charging { rows.append(("Charging", charging ? "Yes" : "No")) }
                let saved = savedDiagnostics[battery.identifier.lowercased()].flatMap {
                    Date().timeIntervalSince($0.observed) < 30 * 86_400 && !battery.hasDiagnostics ? $0 : nil
                }
                let diagnostics = saved?.battery ?? battery
                if let saved {
                    rows.append(("Health readings last checked", saved.observed.formatted(date: .abbreviated, time: .shortened)))
                }
                if let cycles = diagnostics.cycles { rows.append(("Charge cycles", cycles.formatted())) }
                if let maximum = diagnostics.maximumCapacity { rows.append(("Device-reported maximum capacity", "\(maximum)%")) }
                let dateLabel = diagnostics.manufactureDateIsWeek ? "Battery made · estimated week of" : "Battery manufactured"
                rows.append((dateLabel, diagnostics.manufactureDate.map(BatteryManufacture.summary) ?? "Unavailable"))
                rows += saved == nil ? battery.telemetry.rows : diagnostics.telemetry.capacityRows
                stack.addArrangedSubview(card(title: battery.name, charge: battery.charge,
                                              capacity: diagnostics.capacityVsDesign,
                                              healthTitle: saved == nil ? "Capacity vs. design" : "Capacity vs. design · last reading",
                                              rows: rows))
            }
            if devices.isEmpty {
                let message = deviceScan == nil ? "No reachable \(kind). Connect over USB or enable Finder Wi-Fi sync." : "Looking for paired \(kind) devices…"
                stack.addArrangedSubview(NSTextField(wrappingLabelWithString: message))
            }
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        pane.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: pane.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: pane.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: pane.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 13),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -18)
        ])
        for card in stack.arrangedSubviews {
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func diagnosticsContent(_ stack: NSStackView) {
        let heading = NSTextField(labelWithString: "Battery Diagnostics")
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        stack.addArrangedSubview(heading)
        let button = NSButton(title: recorder.running ? "Stop recording" : "Start recording",
                              target: self, action: #selector(toggleRecording))
        let csv = NSButton(title: "Export CSV…", target: self, action: #selector(exportDiagnostics(_:)))
        let json = NSButton(title: "Export JSON…", target: self, action: #selector(exportDiagnostics(_:)))
        json.tag = 1
        let buttons = NSStackView(views: [button, NSView(), csv, json])
        stack.addArrangedSubview(buttons)
        func paragraph(_ string: String) {
            let label = NSTextField(wrappingLabelWithString: string)
            label.maximumNumberOfLines = 0
            stack.addArrangedSubview(label)
        }
        if let error = recorder.error { paragraph(error) }
        let state = recorder.running ? "Recording · Samples every 20 seconds on battery and AC. Closing this window continues recording." :
            "Record during normal use. Battery Glance saves readings locally and samples on AC and battery. Recording pauses during sleep."
        paragraph(state)
        do {
            let archive = try DiagnosticArchive(folder: DiagnosticRecorder.folder)
            csv.isEnabled = !archive.readings.isEmpty
            json.isEnabled = csv.isEnabled
            if let last = archive.readings.last {
                paragraph("Latest · \(last.time.formatted(date: .abbreviated, time: .standard)) · \(last.source ?? "Unknown source") · \(last.percent.map { "\($0)%" } ?? "—")")
            }
            guard !archive.sessions.isEmpty else {
                paragraph("Graphs appear when Battery Glance receives power readings.")
                return
            }
            let picker = NSPopUpButton()
            picker.target = self
            picker.action = #selector(chooseSession(_:))
            for session in archive.sessions {
                let start = session.samples[0].time
                picker.addItem(withTitle: session.samples[0].supplyLabel + " · " + start.formatted(date: .abbreviated, time: .standard))
                picker.lastItem?.representedObject = start
            }
            let index = archive.sessions.firstIndex { $0.samples[0].time == selectedSession } ?? archive.sessions.count - 1
            picker.selectItem(at: index)
            stack.addArrangedSubview(picker)
            let session = archive.sessions[index]
            let samples = session.samples
            let assessment = session.assessment
            let title = NSTextField(wrappingLabelWithString: assessment.conclusion)
            title.font = .systemFont(ofSize: 17, weight: .semibold)
            stack.addArrangedSubview(title)
            paragraph(assessment.evidence)
            paragraph(assessment.uncertainty)
            paragraph(assessment.nextStep)
            for line in session.report { paragraph(line) }
            for finding in session.findings {
                paragraph("\(finding.time.formatted(date: .omitted, time: .standard)) · \(finding.kind) · \(finding.detail)")
            }
            for line in archive.comparison { paragraph(line) }
            stack.addArrangedSubview(DiagnosticPlot("Displayed charge (%) · dashed line at 85%", samples: samples,
                                                    value: { $0.percent.map(Double.init) }, reference: 85))
            stack.addArrangedSubview(DiagnosticPlot("Voltage (V)", samples: samples, value: { $0.volts }))
            stack.addArrangedSubview(DiagnosticPlot("Battery draw (W) · negative values indicate charging", samples: samples, value: { $0.drawW }))
            stack.addArrangedSubview(DiagnosticPlot("Temperature (°C)", samples: samples, value: { $0.celsius }))
            stack.addArrangedSubview(DiagnosticPlot("Remaining capacity (mAh) · raw solid, estimated dashed", samples: samples,
                                                    value: { $0.rawMAh.map(Double.init) }, estimate: { $0.estimatedMAh }))
            stack.addArrangedSubview(DiagnosticPlot("Full-charge capacity (mAh) · raw solid, nominal dashed", samples: samples,
                                                    value: { $0.rawFullMAh.map(Double.init) }, estimate: { $0.nominalMAh.map(Double.init) }))
            stack.addArrangedSubview(DiagnosticPlot("CPU load (%)", samples: samples, value: { $0.cpuPercent }))
        } catch {
            paragraph(error.localizedDescription)
        }
    }

    @objc private func toggleRecording() {
        if recorder.running { recorder.stop() } else {
            selectedSession = nil
            recorder.start()
        }
    }

    @objc private func chooseSession(_ sender: NSPopUpButton) {
        selectedSession = sender.selectedItem?.representedObject as? Date
        renderSelectedTab()
    }

    @objc private func exportDiagnostics(_ sender: NSButton) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Battery Diagnostics." + (sender.tag == 1 ? "json" : "csv")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiagnosticArchive(folder: DiagnosticRecorder.folder).export(to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func card(title: String, charge: Int?, capacity: Double?, healthTitle: String = "Capacity vs. design", rows: [(String, String)]) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        let chargeText = charge.map { "\($0)%" } ?? "—"
        let healthText = capacity.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—"
        let glance = NSStackView(views: [metric("Current charge", chargeText), metric(healthTitle, healthText)])
        glance.distribution = .fillEqually
        let fullRows = rows.map { label, value in
            let name = NSTextField(labelWithString: label)
            name.textColor = .secondaryLabelColor
            let reading = NSTextField(labelWithString: value)
            reading.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            reading.setContentCompressionResistancePriority(.required, for: .horizontal)
            return NSStackView(views: [name, NSView(), reading])
        }
        let separator = NSBox()
        separator.boxType = .separator
        let stack = NSStackView(views: [heading, glance, separator] + fullRows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: glance)
        for row in stack.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func metric(_ title: String, _ value: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.textColor = .secondaryLabelColor
        let number = NSTextField(labelWithString: value)
        number.font = .monospacedDigitSystemFont(ofSize: 29, weight: .semibold)
        let column = NSStackView(views: [number, label])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 1
        return column
    }

    private func add(_ title: String) {
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
    }

    @objc private func check() {
        Task { await updater.check(manual: true) }
    }
}

private final class BatteryDetailView: NSView {
    override var isFlipped: Bool { true }
}

private func printDevice(_ device: MobileBattery) {
    print(device.summary)
    if let date = device.manufactureDate {
        let qualification = device.manufactureDateIsWeek ? "estimated week of " : ""
        print("  Battery made \(qualification)\(BatteryManufacture.summary(date))")
    }
    for (label, value) in device.telemetry.rows { print("  \(label): \(value)") }
}

if let index = CommandLine.arguments.firstIndex(of: "--export-diagnostics"),
   CommandLine.arguments.indices.contains(index + 1) {
    do {
        let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
        let archive = try DiagnosticArchive(folder: DiagnosticRecorder.folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for format in ["csv", "json"] {
            let output = directory.appendingPathComponent("Battery Diagnostics." + format)
            try archive.export(to: output)
            print(output.path)
        }
        for session in archive.sessions {
            let assessment = session.assessment
            print([assessment.conclusion, assessment.evidence, assessment.uncertainty, assessment.nextStep].joined(separator: "\n"))
            print(session.report.joined(separator: "\n"))
        }
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
} else if let index = CommandLine.arguments.firstIndex(of: "--record-diagnostics"),
   CommandLine.arguments.indices.contains(index + 1),
   let duration = Double(CommandLine.arguments[index + 1]), (1...3600).contains(duration) {
    MainActor.assumeIsolated {
        let diagnostics = DiagnosticRecorder()
        diagnostics.start()
        if diagnostics.running {
            print("Recording in \(DiagnosticRecorder.folder.path)")
            RunLoop.main.run(until: Date().addingTimeInterval(duration))
            diagnostics.stop()
        }
        if let error = diagnostics.error { print(error) }
    }
} else if CommandLine.arguments.contains("--read-ipv4-devices") {
    let devices = IPv4Battery.read()
    if devices.isEmpty { print("No paired device reachable via the IPv4 fallback") }
    for device in devices { printDevice(device) }
} else if CommandLine.arguments.contains("--read-devices") {
    switch MobileBatteryScan.merged(primary: MobileBatteryScan.read(), fallback: IPv4Battery.read(onlyMissing: true)) {
    case .unavailable: print("MobileDevice framework or required symbols unavailable")
    case .devices(let devices):
        if devices.isEmpty { print("No reachable paired iPhone or iPad") }
        for device in devices { printDevice(device) }
    }
} else if CommandLine.arguments.contains("--read-battery") {
    if let battery = Battery() {
        print("Charge: \(battery.charge ?? 0)%")
        print("Capacity vs. design: \(battery.capacity?.formatted(.percent.precision(.fractionLength(1))) ?? "unavailable")")
        print("State: \(battery.state)")
        if let cycles = battery.number("CycleCount") { print("Cycles: \(cycles)") }
        if let date = battery.manufactureDate { print("Battery made \(BatteryManufacture.summary(date))") }
        for (label, value) in battery.telemetry.rows { print("\(label): \(value)") }
    } else {
        print("Internal battery unavailable")
    }
} else {
    MainActor.assumeIsolated {
        let application = NSApplication.shared
        let delegate = App()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
