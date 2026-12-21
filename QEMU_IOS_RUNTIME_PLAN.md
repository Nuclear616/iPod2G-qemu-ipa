# iOS QEMU Runtime Integration Plan

This branch targets an iPod touch 2G (N72AP) running iPhone OS 2.1.1 first. The user has 2.1.1 files now and is open to adding other iOS versions later when they have matching firmware files. Keep firmware handling version-aware so additional N72AP versions can be added without replacing the 2.1.1 baseline. Mark each version supported only after its own boot and feature checks. The user confirmed that 8 GiB raw NAND is enough for the first version. Do not claim a feature is working until it is exercised in the guest.

## User requirements

- Functional iPod touch 2G emulation, with honest Boot, Pause, Resume and Stop states.
- Host-backed emulated Wi-Fi: the guest connects through a virtual access point and sends internet traffic over the host device's Wi-Fi connection.
- A functional jailbreak and Cydia with an updated, verified certificate setup.
- 8 GiB raw NAND capacity, with usable storage shown accurately after system and reserved areas.
- Copy imported firmware/NAND into persistent app storage and check free space before large imports or NAND creation.
- Keep room to add more iPod touch 2G firmware versions after the user provides matching files; 2.1.1 is the only available set now.

## Upstream limits to address

The upstream QEMU-iOS project can boot the N72AP to the home screen from a BootROM, NOR and NAND set. The iPod touch 2G Wi-Fi chip is a Broadcom BCM4325 on SDIO. Upstream work has initialized parts of the chip, but SSID scanning, association and data transfer are incomplete. For this app, the guest should join a virtual access point backed by the host's active Wi-Fi connection; verify packets reach the internet before showing Wi-Fi as connected.

The upstream `qemu-ios-generate-nand` README describes an iPhone OS 2.1.1 filesystem image with SSH and Bash from Telesphoreo. This is a useful candidate jailbroken base, but Cydia itself and its present-day certificate behavior still need verification in the guest. The current app does not apply certificate updates.

The NAND generator defines four chip enables with 4096 blocks each, 128 pages per block and 4096 data bytes per page: 8 GiB raw NAND before reserved blocks and system/data partitioning. The 16 GB layout is out of scope for the first version.

## Required integration layers

1. **Build and package**: cross-compile the ARM softmmu core for iOS arm64, verify its archive architecture, and collect all required archives. The core archive now builds in Actions; it has not yet been linked into the IPA.
2. **Engine bridge**: a narrow C ABI and threaded start/stop bridge now exist, and the Swift boot controls call them. Link QEMU plus iOS-built third-party dependencies into the Xcode target before enabling boot.
3. **Machine boot configuration**: initialize the upstream N72AP machine with version-specific firmware paths for each imported BootROM, NOR and NAND set.
4. **Persistent storage**: copy user-selected image files/directories into the app container, show used/free space, estimate NAND growth, and stop imports before the device runs out of space.
5. **Display and input**: render QEMU framebuffer updates in UIKit/SwiftUI and map touch events to emulated input.
6. **Wi-Fi**: implement guest-side virtual AP discovery/association and route guest packets through the host's active Wi-Fi interface. Verify DNS and internet traffic from inside the guest before showing Wi-Fi as connected.
7. **Jailbreak and Cydia**: boot and verify the 2.1.1 jailbreak base, then verify Cydia launches, refreshes a compatible repository, and validates certificates without disabling TLS checks globally.
8. **Lifecycle and audio**: serialize start/pause/resume/stop, keep the UI responsive, release engine resources, and add an iOS audio output path.
9. **Additional firmware**: accept and identify later user-provided N72AP firmware sets, then validate each version before exposing it as supported.
10. **Validation**: build the IPA and verify actual boot, 8 GiB NAND reporting, Wi-Fi scan/join, jailbreak access and Cydia certificate behavior before marking those features supported.

## Current status

- Swift emulator UI: three tabs exist; imported image names are detected and Boot/Stop call the native bridge. Boot stays disabled while QEMU entry points are absent.
- Display groundwork: `QEMUDisplayView.swift` now renders native BGRA snapshots in a 320×480 SwiftUI screen and displays guest dimensions/frame count. This is a renderer surface only: no QEMU display listener currently supplies frames, so the screen remains in its waiting state until the QEMU-side framebuffer callback is added.
- iOS arm64 QEMU core archive: builds in GitHub Actions, passes an arm64 archive check and is included in a 51 MB workflow artifact; it is not yet linked into the app.
- App file imports: copied into persistent app storage, with a free-space check that reserves the 8 GiB NAND capacity and headroom. The IPA workflow built successfully after this change.
- Native bridge: C start/stop entry points and the Swift call path compile in CI. The QEMU core archive and iOS-compatible third-party libraries are not linked into the IPA, so the app still cannot boot.
- Persistent imports and storage preflight: implemented and build-checked; device-level large-file behavior still needs validation.
- Wi-Fi scan/join: unsupported upstream and not implemented.
- Jailbreak base: candidate shell/SSH filesystem exists upstream; not yet verified through this app.
- Cydia certificates: not implemented or verified.
- Additional firmware versions: not currently available; add support only after matching files are provided and tested.
