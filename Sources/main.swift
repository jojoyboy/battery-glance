import AppKit
import IOKit.ps

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let updater = Updater()
    private var powerSource: CFRunLoopSource?
    private var deviceScan: Task<Void, Never>?
    private var deviceResult: MobileBatteryScan?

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
        Task { await updater.check() }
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
        populateDevices(devices, with: deviceResult)
        if deviceScan == nil {
            deviceScan = Task {
                let result = await Task.detached(priority: .utility) { MobileBatteryScan.read() }.value
                deviceResult = result
                deviceScan = nil
                if let submenu = menu.items.first(where: { $0.title == "iPhone & iPad" })?.submenu {
                    populateDevices(submenu, with: result)
                }
            }
        }
        menu.addItem(withTitle: "Check for Updates…", action: #selector(check), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Battery Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    private func populateDevices(_ menu: NSMenu, with result: MobileBatteryScan?) {
        menu.removeAllItems()
        let rows: [String]
        switch result {
        case nil: rows = ["Looking for paired devices…"]
        case .unavailable: rows = ["Device access unavailable on this Mac"]
        case .devices(let devices):
            rows = devices.isEmpty ? ["No reachable iPhone or iPad", "Connect and trust this Mac in Finder"] : devices.map(\.summary)
        }
        for row in rows { menu.addItem(withTitle: row, action: nil, keyEquivalent: "") }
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
