# iPod2G QEMU IPA

An iOS app for experimenting with QEMU emulation of the iPod touch 2G (N72AP).

## Current status

The iOS workflow builds and links an ARM system QEMU runtime into an unsigned IPA. It includes firmware-file importing, a threaded QEMU start/stop bridge, and a 64 MiB TCG translation cache.

The app includes a StikJIT-compatible split-WX allocator path. On iOS 26 and later, QEMU prepares its executable translation region through StikJIT's universal breakpoint protocol. The app checks for SideStore's debugger attachment and a usable JIT mapping before enabling Boot. This code has not yet been validated on a physical iOS 27 device; a successful build alone does not prove firmware boot or JIT execution.

## Using StikJIT

1. Install the IPA in a way that preserves `get-task-allow`, for example with SideStore.
2. Tap **Enable** on the Boot screen. This opens StikDebug, which has to be installed and set up, with the **universal** script. SideStore's own JIT option works too; select the universal script there on iOS 26+.
3. Return to the app. The Boot screen should show JIT as ready.
4. Import matching BootROM, NOR and NAND images for the iPod touch 2G before starting QEMU.

The QEMU cache is prepared before the universal script detaches. If no debugger is attached or does not run the universal script, the app cannot safely execute translated code. The app does not contain StikDebug itself: a process stands still while a debugger attaches to it, so an app cannot do this for itself.

## Display and input

While the guest runs, the app shows its 320×480 screen with touch, a Home button, and power, volume and pause controls. Locking, unlocking and waking up from the guest's own sleep work, and the guest clock follows the host.

`engine/ios-bridge.c` connects QEMU to `Sources/QEMUDisplayView.swift`, and `engine/patches` holds the changes to QEMU itself. `engine/test/run-headless.sh` boots your firmware on Linux through the same bridge, plays a script from `engine/test/scenarios` and saves screenshots.

## Storage

The iPod has 7.9 GB, of which about 7.4 GB are free. The file system in the usual images is only 500 MB in size, so it grows to that size at the first boot. This does not take up space on the host until the guest uses it.

What the guest saves goes to `changes.bin` in the folder of the NAND image and is there again after a restart, even if iOS killed the app. As on a real device, the guest writes its files out about every 30 seconds, so the latest changes can be missing then. The image itself is never modified. **Settings → Erase the iPod’s changes** deletes that file.

`engine/patches/0010-ipod-touch-keep-nand-changes.patch` does this, and explains why it saves logical pages instead of the contents of the flash chips.

## Internet

The guest sees an open Wi-Fi network named **QEMU**, which shares the connection of the device through QEMU's user networking. Choose it once in the guest's Settings → Wi-Fi. The guest can open connections, but nothing can connect to it from outside.

`engine/patches/0009-ipod-touch-emulate-the-wi-fi-chip.patch` emulates the BCM4325 chip for Apple's own driver. iPhone OS 2.1.1 predates TLS 1.2 and today's root certificates, so most HTTPS sites do not open in it.

## Build workflow

The **Build IPA with iOS QEMU Runtime** workflow compiles the QEMU ARM runtime and its iOS dependencies, links them into the app, packages an unsigned IPA, and uploads the runtime archive as a build artifact.

## Current limitations

- A physical-device test is still needed to confirm iOS 27 StikJIT integration and boot the supplied iPhone OS 2.1.1 images.
- Wi-Fi and storage have been tested with the headless Linux build, not on a device yet.
- Jailbreaking, Cydia and current certificates are not implemented.
- The NAND target is 8 GiB raw capacity; usable guest space is lower after firmware and reserved blocks.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- QEMU source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- The upstream source and licenses are included in the engine build source.

<!-- ChatGPT GitHub write-permission check -->
