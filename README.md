# iPod2G QEMU IPA

An iOS app work area for a QEMU-based iPod touch 2G (N72AP) emulator.

## Current status

This repository contains an initial SwiftUI app shell and GitHub Actions build workflow. **QEMU itself is not integrated yet**, so this scaffold can select files but cannot boot the device.

## Build

Push to `main` or run the **Build IPA** workflow manually. It uses a macOS runner, XcodeGen, and Xcode to package an unsigned IPA as a workflow artifact.

## Planned integration

- Integrate a QEMU build with the required ARMv6/S5L8720 platform support.
- Add an iPod touch 2G (N72AP) machine/device model; generic ARM emulation alone is insufficient.
- Connect NAND/NOR/BootROM images to the emulator backend.
- Add touch/display input and lifecycle controls.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.
