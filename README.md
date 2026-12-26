made with the help of claude
# iOS QEMU

An iOS app work area for a QEMU-based iOS Emulator for  older 32bit iOS versions

## Current status

The repository contains a SwiftUI app shell and a CI workflow to build the upstream `devos50/qemu-ios` ARM system emulator from its `ipod_touch_2g` branch. The engine workflow currently produces a **macOS host executable artifact** for smoke testing and is not yet linked into the iOS app. The app cannot boot the device at this stage.

## Build workflows

- **Build IPA**: builds and packages the unsigned iOS app.
- **Build QEMU-iOS engine (upstream macOS target)**: checks out the upstream branch, compiles `qemu-system-arm`, and uploads the executable and license/instruction files as an artifact.

Run the engine workflow manually from Actions. The artifact is intended for macOS-host testing; it is not an iOS executable.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- Source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- Upstream license files are included with the engine artifact.
