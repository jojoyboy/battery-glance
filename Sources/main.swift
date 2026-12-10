import AppKit
import IOKit.ps

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let updater = Updater()
    private var powerSource: CFRunLoopSource?
    private var deviceScan: Task<Void, Never>?
    private var deviceResult: MobileBatteryScan?
    private weak var deviceMenu: NSMenu?
    private var statusWindow: NSWindow?
    private weak var deviceLabel: NSTextField?

    func applicationDidFinishLaunching(_ notification: Notification) {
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

    func windowWillClose(_ notification: Notification) {
        statusWindow = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showStatus(nil)
        return false
    }

    private func refreshTitle() {
        status.button?.title = Battery()?.charge.map { " \($0)%" } ?? ""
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
        menu.addItem(withTitle: "Open Battery Glance", action: #selector(showStatus(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(check), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Battery Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    private func scanDevices() {
        guard deviceScan == nil else { return }
        deviceScan = Task {
            let result = await Task.detached(priority: .utility) { MobileBatteryScan.read() }.value
            deviceResult = result
            deviceScan = nil
            if let deviceMenu { populateDevices(deviceMenu, with: result) }
            deviceLabel?.stringValue = deviceRows(result).joined(separator: "\n")
        }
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
        let window: NSWindow
        if let statusWindow {
            window = statusWindow
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 225),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Battery Glance"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentMinSize = NSSize(width: 370, height: 225)
            window.center()
            statusWindow = window
        }

        let mac = NSTextField(labelWithString: "This Mac")
        mac.font = .systemFont(ofSize: 16, weight: .semibold)
        var readings: [String] = []
        if let battery = Battery() {
            if let charge = battery.charge { readings.append("\(charge)% charged") }
            if let capacity = battery.capacity {
                readings.append("\(capacity.formatted(.percent.precision(.fractionLength(1)))) capacity vs. design")
            }
            if let count = battery.number("CycleCount") { readings.append("\(count) cycles") }
        }
        let batteryLabel = NSTextField(wrappingLabelWithString: readings.isEmpty ? "Internal battery unavailable" : readings.joined(separator: " · "))
        let mobile = NSTextField(labelWithString: "iPhone & iPad")
        mobile.font = mac.font
        let details = NSTextField(wrappingLabelWithString: deviceRows(deviceResult).joined(separator: "\n"))
        deviceLabel = details
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(showStatus(_:)))
        let updates = NSButton(title: "Check for Updates…", target: self, action: #selector(check))
        let controls = NSStackView(views: [refresh, updates])
        controls.spacing = 8
        let stack = NSStackView(views: [mac, batteryLabel, mobile, details, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(16, after: batteryLabel)
        stack.setCustomSpacing(16, after: details)
        let content = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20)
        ])
        window.contentView = content
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [])
        scanDevices()
    }

    private func add(_ title: String) {
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
    }

    @objc private func check() {
        Task { await updater.check(manual: true) }
    }
}

if CommandLine.arguments.contains("--read-devices") {
    switch MobileBatteryScan.read() {
    case .unavailable: print("MobileDevice framework or required symbols unavailable")
    case .devices(let devices):
        if devices.isEmpty { print("No reachable paired iPhone or iPad") }
        for device in devices { print(device.summary) }
    }
} else if CommandLine.arguments.contains("--read-battery") {
    if let battery = Battery() {
        print("Charge: \(battery.charge ?? 0)%")
        print("Capacity vs. design: \(battery.capacity?.formatted(.percent.precision(.fractionLength(1))) ?? "unavailable")")
        print("State: \(battery.state)")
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
