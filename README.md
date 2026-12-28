# Battery Glance

A free native macOS battery monitor with separate Mac, iPhone, and iPad tabs and a compact menu-bar item. It shows available charge, capacity, cycle count, manufacture date and age, and electrical readings such as temperature, voltage, current, and battery-side power. The percentage in the menu bar is the current charge. Capacity versus design uses the battery controller's raw full-charge capacity and can differ from macOS Maximum Capacity.

Download BatteryGlance.zip from [Releases](https://github.com/jojoyboy/battery-glance/releases), unzip it, and move Battery Glance to Applications. The universal build targets macOS 13 and later. Current release builds are ad-hoc signed and may be blocked by Gatekeeper on first launch.

Use the Appearance menu in the window to follow the system appearance or choose Light or Dark. Battery readings are local. The app uses power-source notifications to refresh the menu-bar percentage and reads details when the menu opens. It checks GitHub at launch and approximately hourly, and asks before installing an update. The installer verifies an Ed25519 signature over the release tag and archive digest before unpacking and replacing the app. Keep the app in a location you can write to for in-app updates.

## Battery Diagnostics

Open **Diagnostics** in Battery Glance and select **Start recording**. Use the Mac normally. Closing the window keeps recording in the menu bar. Stop from the same tab or quit Battery Glance. The recorder samples every 20 seconds with up to two seconds of timer tolerance on battery and AC power. It records actual battery-side flow separately from the reported source, charger connection and charging state. It records power and charging transitions and sleep and wake notifications without keeping the Mac awake.

Logs are local JSON Lines files in `~/Library/Application Support/Battery Glance/Diagnostics`. Each recording has its own file. The session picker shows uninterrupted AC and battery segments. AC readings have their own reports and plots. Positive draw means the pack supplies power and negative draw means it is charging. The adapter rating is distinct from measured power. Sleep, source changes, gaps over 45 seconds and clock discontinuities break the curve. **Export CSV** and **Export JSON** include readings, events, findings and reports for all recordings. CSV uses a kind column to identify telemetry and report rows. JSON includes individual samples and derived estimates.

The internal battery percentage and power source come from IOKit power sources. The app reads mAh estimates from AppleSmartBattery and its BatteryData dictionaries. Raw remaining, raw full-charge, nominal full-charge and design capacity are separate readings. Estimated remaining mAh is displayed percentage times nominal capacity divided by 100. These estimates and macOS Maximum Capacity can differ. Battery voltage is in mV and signed current in mA. The graph converts them to volts and amps and uses positive watts for discharge. On supported Apple Silicon packs the temperature reading is in hundredths of a degree Celsius. Missing sensors leave gaps. CPU load is the fraction of non-idle system CPU ticks since the previous sample.

Discharge energy is the trapezoidal integral of battery power. Indicated energy uses the displayed percentage loss, starting raw full-charge capacity and mean voltage. The report compares minutes per percentage point, power and CPU above and below 85% during unplugged use. A drop on AC is flagged separately. It splits crossings proportionally and uses only intervals with the required readings. A comparison requires at least two points lost in each range. Each report opens with an assessment, supporting readings, uncertainty and a recommended next step. It checks for voltage sag, possible gauge adjustments, elevated demand and battery draw while plugged in. A normal segment below 85% cannot explain a drop from full charge. The report flags drops of two or more points per interval, rebounds, voltage falls of at least 0.35 V at similar current, capacity estimate changes of at least 2%, and large energy mismatches. These are screening rules. Rounded percentages, repeated sensor readings and power spikes between samples limit precision.

Run `scripts/test-diagnostics.sh` for the synthetic checks. The same app executable accepts `--record-diagnostics 300` for a five-minute recording and `--export-diagnostics DIRECTORY` to write both formats locally.

## iPhone and iPad

Open **iPhone & iPad** in the menu to see paired devices and their charge and charging state. When available, capacity versus design uses the device's full-charge capacity divided by its original design capacity. Battery Glance labels the current charge and any device-reported maximum capacity separately. Cycle count also appears when available. Battery Glance loads Apple's MobileDevice framework on demand and reads devices in the background when the menu opens.

- **USB.** Connect with a data cable, unlock the device, and complete the Trust prompt in Finder and on the device.
- **Wi-Fi.** With the device connected by cable, select it in Finder, enable **Show this iPhone when on Wi-Fi** or **Show this iPad when on Wi-Fi**, and click **Apply**. Keep the Mac and device on the same network, then unplug the cable. If macOS asks for Local Network access, allow it and click **Refresh**. You can also check **System Settings → Privacy & Security → Local Network**. When macOS does not list a paired mobile device, Battery Glance tries its advertised local IPv4 address and verifies the device certificate against its existing Apple pairing. Advanced diagnostics depend on what the device returns. If only live charge is available, the app can show the last successful health reading for up to 30 days, with its timestamp.

Device support uses a private macOS framework and can vary by OS version and device. To inspect discovery from Terminal, run the application executable with `--read-devices`.

## Build and release

Run `scripts/build.sh 0.1.0` with Apple's command-line tools installed. The app and ZIP are created in `dist/`. To use a Developer ID signing identity, supply it in `BATTERY_GLANCE_SIGNING_IDENTITY`.

For an official release, run `swift scripts/sign.swift sign PATH_TO_PRIVATE_KEY v0.1.0 dist/BatteryGlance.zip dist/BatteryGlance.sig` and publish both files to the corresponding GitHub release. Keep the updater signing key outside the repository and back it up before publishing further versions.
