# iPod2G QEMU IPA

An iOS app work area for a QEMU-based iPod touch 2G (N72AP) emulator.

## Current status

The app contains a SwiftUI shell, persistent firmware-file importing, N72AP image detection, and a native threaded start/stop bridge. The Boot button stays disabled until the QEMU entry points are present in the app binary.

The experimental engine workflow cross-compiles QEMU's ARM system core for iOS arm64 and uploads the static core and dependency archives. This confirms compilation for the target architecture; it does **not** produce a linked runtime or a bootable app. The bridge source exists, but the archive and target-compatible third-party libraries are not linked into the IPA. Display/input wiring and full lifecycle handling also remain.

The unsigned IPA workflow packages the app shell. It does not include a working emulator runtime.

## Build workflows

- **Build IPA**: builds and packages the unsigned iOS app shell.
- **Experimental iOS QEMU Core**: cross-compiles the upstream ARM system core and uploads archives and build diagnostics. Run it from Actions.

## Work still needed for an actual boot

- Build or package all QEMU and third-party dependencies for iOS and link them into the app.
- Link the iOS QEMU archive and target-compatible third-party libraries, then exercise the start/stop bridge with the N72AP machine.
- Add a live guest display and touch input.
- Select and validate the user's matching BootROM, NOR and NAND images for iPhone OS 2.1.1, then verify a real boot on an iOS device.
- Implement and verify host-backed guest Wi-Fi, jailbreak and Cydia certificate behavior before marking those features supported.

The first storage target is 8 GiB raw NAND. Later firmware versions can be supported after matching user files are available and each version is validated. Imported files are copied into app storage and the app checks available space before import.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- Source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- Upstream code and licenses are included in the engine build source.
