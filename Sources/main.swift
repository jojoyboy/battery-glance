import AppKit
import IOKit.ps

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let updater = Updater()
    private var powerSource: CFRunLoopSource?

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
        menu.addItem(withTitle: "Check for Updates…", action: #selector(check), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Battery Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    private func add(_ title: String) {
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
    }

    @objc private func check() {
        Task { await updater.check(manual: true) }
    }
}

if CommandLine.arguments.contains("--read-battery") {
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
