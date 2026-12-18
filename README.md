# iPod2G QEMU IPA

An iOS app work area for a QEMU-based iPod touch 2G (N72AP) emulator.

## Current status

The app contains a SwiftUI shell and persistent firmware-file importing. The Boot button remains disabled because the QEMU engine is not linked into the app and there is no app-callable boot bridge yet.

The experimental engine workflow cross-compiles QEMU's ARM system core for iOS arm64 and uploads the static core and dependency archives. This confirms compilation for the target architecture; it does **not** produce a ready-to-link framework or a bootable app. The archive still needs a C/Objective-C bridge, target-compatible third-party libraries, display/input wiring, and lifecycle handling.

The unsigned IPA workflow packages the app shell. It does not include a working emulator runtime.

## Build workflows

- **Build IPA**: builds and packages the unsigned iOS app shell.
- **Experimental iOS QEMU Core**: cross-compiles the upstream ARM system core and uploads archives and build diagnostics. Run it from Actions.

## Work still needed for an actual boot

- Build or package all QEMU and third-party dependencies for iOS and link them into the app.
- Add an app-callable engine bridge that configures the N72AP machine and starts/stops QEMU.
- Add a live guest display and touch input.
- Select and validate the user's matching BootROM, NOR and NAND images for iPhone OS 2.1.1, then verify a real boot on an iOS device.
- Implement and verify host-backed guest Wi-Fi, jailbreak and Cydia certificate behavior before marking those features supported.

The first storage target is 8 GiB raw NAND. Later firmware versions can be supported after matching user files are available and each version is validated. Imported files are copied into app storage and the app checks available space before import.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- Source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- Upstream code and licenses are included in the engine build source.
