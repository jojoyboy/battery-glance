# Battery Glance

A free native macOS menu-bar app for checking MacBook battery charge, full-charge capacity versus design capacity, cycle count, and battery-side power. The percentage in the menu bar is the current charge. Capacity versus design uses the battery controller's raw full-charge capacity and can differ from macOS Maximum Capacity.

Download BatteryGlance.zip from [Releases](https://github.com/jojoyboy/battery-glance/releases), unzip it, and move Battery Glance to Applications. The universal build targets macOS 13 and later. Current release builds are ad-hoc signed and may be blocked by Gatekeeper on first launch.

Battery readings are local. The app uses power-source notifications to refresh the menu-bar percentage and reads details when the menu opens. It checks GitHub at launch and approximately hourly, and asks before installing an update. The installer verifies an Ed25519 signature over the release tag and archive digest before unpacking and replacing the app. Keep the app in a location you can write to for in-app updates.

## Build and release

Run `scripts/build.sh 0.1.0` with Apple's command-line tools installed. The app and ZIP are created in `dist/`. To use a Developer ID signing identity, supply it in `BATTERY_GLANCE_SIGNING_IDENTITY`.

For an official release, run `swift scripts/sign.swift sign PATH_TO_PRIVATE_KEY v0.1.0 dist/BatteryGlance.zip dist/BatteryGlance.sig` and publish both files to the corresponding GitHub release. Keep the updater signing key outside the repository and back it up before publishing further versions.
