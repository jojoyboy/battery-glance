# Battery Glance

A free native macOS battery monitor with separate Mac, iPhone, and iPad tabs and a compact menu-bar item. It shows available charge, capacity, cycle count, manufacture date and age, and electrical readings such as temperature, voltage, current, and battery-side power. The percentage in the menu bar is the current charge. Capacity versus design uses the battery controller's raw full-charge capacity and can differ from macOS Maximum Capacity.

Download BatteryGlance.zip from [Releases](https://github.com/jojoyboy/battery-glance/releases), unzip it, and move Battery Glance to Applications. The universal build targets macOS 13 and later. Current release builds are ad-hoc signed and may be blocked by Gatekeeper on first launch.

Use the Appearance menu in the window to follow the system appearance or choose Light or Dark. Battery readings are local. The app uses power-source notifications to refresh the menu-bar percentage and reads details when the menu opens. It checks GitHub at launch and approximately hourly, and asks before installing an update. The installer verifies an Ed25519 signature over the release tag and archive digest before unpacking and replacing the app. Keep the app in a location you can write to for in-app updates.

## iPhone and iPad

Open **iPhone & iPad** in the menu to see paired devices and their charge and charging state. When available, capacity versus design uses the device's full-charge capacity divided by its original design capacity. Battery Glance labels the current charge and any device-reported maximum capacity separately. Cycle count also appears when available. Battery Glance loads Apple's MobileDevice framework on demand and reads devices in the background when the menu opens.

- **USB.** Connect with a data cable, unlock the device, and complete the Trust prompt in Finder and on the device.
- **Wi-Fi.** With the device connected by cable, select it in Finder, enable **Show this iPhone when on Wi-Fi** or **Show this iPad when on Wi-Fi**, and click **Apply**. Keep the Mac and device on the same network, then unplug the cable. If macOS asks for Local Network access, allow it and click **Refresh**. You can also check **System Settings → Privacy & Security → Local Network**. When macOS does not list a paired mobile device, Battery Glance tries its advertised local IPv4 address and verifies the device certificate against its existing Apple pairing. Advanced diagnostics depend on what the device returns. If only live charge is available, the app can show the last successful health reading for up to 30 days, with its timestamp.

Device support uses a private macOS framework and can vary by OS version and device. To inspect discovery from Terminal, run the application executable with `--read-devices`.

## Build and release

Run `scripts/build.sh 0.1.0` with Apple's command-line tools installed. The app and ZIP are created in `dist/`. To use a Developer ID signing identity, supply it in `BATTERY_GLANCE_SIGNING_IDENTITY`.

For an official release, run `swift scripts/sign.swift sign PATH_TO_PRIVATE_KEY v0.1.0 dist/BatteryGlance.zip dist/BatteryGlance.sig` and publish both files to the corresponding GitHub release. Keep the updater signing key outside the repository and back it up before publishing further versions.
