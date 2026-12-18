# iOS QEMU Runtime Integration Plan

This branch introduces `Sources/QEMURuntime.swift` as an app-facing lifecycle facade. It is intentionally honest about the current backend status: the macOS QEMU artifact is not an iOS library and cannot be loaded into the IPA.

## Required integration layers

1. **Cross-compile QEMU for iOS**: build upstream `devos50/qemu-ios` branch `ipod_touch_2g` for iOS device arm64 (and simulator separately if desired). Avoid desktop SDL frontends; use an iOS-native frontend.
2. **Link engine**: expose a narrow C ABI/header from QEMU and link static libraries into the Xcode target. Configure the Xcode project so the engine is included in the IPA.
3. **Machine boot configuration**: initialize the upstream iPod touch 2G/N72AP machine target; define CPU, RAM, machine arguments and firmware paths based on upstream supported options.
4. **Firmware access**: copy user-selected BootROM, NOR, NAND and disk files into app sandbox storage, retain security-scoped access during import, and validate required images before boot.
5. **Display bridge**: replace SDL windowing with a UIKit/SwiftUI-rendered framebuffer surface. Use a callback or shared pixel buffer to transfer frames to the UI.
6. **Input**: map touch gestures and virtual hardware controls to QEMU input events.
7. **Lifecycle and safety**: serialize start/pause/resume/stop operations; marshal callbacks to main queue; release QEMU resources and avoid blocking the UI thread.
8. **Audio**: route QEMU audio through an iOS audio output implementation, configurable in Settings.
9. **Validation**: build IPA on Actions, verify symbols and linked engine, then test boot with user's N72AP firmware set. Record actual boot outcome before enabling the Boot button.

## Current status

- Swift lifecycle facade: added.
- Native iOS QEMU build and link: not done.
- N72AP machine and firmware mapping: not done.
- Framebuffer/input/audio bridge: not done.
- Boot controls: should remain unavailable until backend integration is verified.
