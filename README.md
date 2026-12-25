# iPod2G QEMU IPA

An iOS app for experimenting with QEMU emulation of the iPod touch 2G (N72AP).

## Current status

The iOS workflow builds and links an ARM system QEMU runtime into an unsigned IPA. It includes firmware-file importing, a threaded QEMU start/stop bridge, and a 64 MiB TCG translation cache.

The app includes a StikJIT-compatible split-WX allocator path. On iOS 26 and later, QEMU prepares its executable translation region through StikJIT's universal breakpoint protocol. The app checks for SideStore's debugger attachment and a usable JIT mapping before enabling Boot. This code has not yet been validated on a physical iOS 27 device; a successful build alone does not prove firmware boot or JIT execution.

## Using StikJIT

1. Install the IPA with the SideStore fork that provides StikJIT and preserves `get-task-allow`.
2. In SideStore, enable JIT for **iPod2GQEMU** and select the **universal** script for iOS 26+.
3. Return to the app. The Boot screen should show JIT as ready.
4. Import matching BootROM, NOR and NAND images for the iPod touch 2G before starting QEMU.

The QEMU cache is prepared before the universal script detaches. If the fork has not attached its debugger or does not run the universal script, the app cannot safely execute translated code. This project uses the SideStore fork for JIT acquisition; it does not embed a StikJIT helper or framework.

## Display and input

While the guest runs, the app shows its 320×480 screen with touch, a Home button, and power, volume and pause controls. Locking, unlocking and waking up from the guest's own sleep work, and the guest clock follows the host.

`engine/ios-bridge.c` connects QEMU to `Sources/QEMUDisplayView.swift`, and `engine/patches` holds the changes to QEMU itself. `engine/test/run-headless.sh` boots your firmware on Linux through the same bridge, plays a script from `engine/test/scenarios` and saves screenshots.

## Build workflow

The **Build IPA with iOS QEMU Runtime** workflow compiles the QEMU ARM runtime and its iOS dependencies, links them into the app, packages an unsigned IPA, and uploads the runtime archive as a build artifact.

## Current limitations

- A physical-device test is still needed to confirm iOS 27 StikJIT integration and boot the supplied iPhone OS 2.1.1 images.
- Guest changes do not survive a restart: QEMU reads the NAND image but does not write to it yet.
- Host-backed guest Wi-Fi, jailbreak behavior, and current Cydia certificate behavior are not implemented or verified.
- The NAND target is 8 GiB raw capacity; usable guest space is lower after firmware and reserved blocks.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- QEMU source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- The upstream source and licenses are included in the engine build source.

<!-- ChatGPT GitHub write-permission check -->
