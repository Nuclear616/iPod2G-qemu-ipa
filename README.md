made with the help of claude
# iOS QEMU

An iOS app that emulates the iPod touch 2G (N72AP) and other old iPhones, iPods and iPads with QEMU.

## Current status

The iOS workflow builds two ARM system emulators and puts them into an unsigned IPA. The app gets the firmware files, sets devices up, and starts and stops them.

The app gets 128 MB of memory for the code that the emulators generate, and all of them use it, one after the other. On iOS 26 and later, the debugger has to prepare it, which the app asks for through StikJIT's universal breakpoint protocol (`Sources/JIT.c`). The guest has been seen running to its home screen and into Safari on an iPhone; everything else has been tested with the headless Linux build.

## Enabling JIT

The emulators need JIT, which iOS only allows to apps that a debugger has attached to. The app has to be installed in a way that preserves `get-task-allow`, for example with SideStore. The gear next to **JIT** on the Home page chooses who does it.

**Built in** needs iOS 17.4 or later:

1. When you install the app, keep its app extensions if the tool asks.
2. Pair the device, once. On iOS 27 and later, tap **Pair this iPhone**, go to Settings → Privacy & Security → Developer Mode, tap **Pair with iOS QEMU**, and enter the code. Before iOS 27, choose a remote pairing file (RPPairing), as StikDebug uses it, or make one on a computer with [idevice_pair](https://github.com/jkcoxson/idevice_pair).
3. Turn on [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044), which lets apps reach the device that they run on.
4. Tap **Enable**. The first time, this downloads Apple's developer files from [doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage) and installs them, which lasts until the device restarts.

**StikDebug** is a separate app, which **Enable** opens with the **universal** script. Return to this app right away. SideStore's own JIT option works too.

Either way, the app gets the memory for its code as soon as it sees the debugger. After that, JIT is on until the app gets closed, so it can set up and start as many devices as you like.

A process stands still while a debugger attaches to it, so an app cannot do this for itself. That is why the built-in way has a second process, the app extension in `JITHelper`. It contains [StikJIT](https://github.com/StikDebug/StikJIT) (MPL 2.0) with [idevice](https://github.com/jkcoxson/idevice) (MIT). `Sources/BuiltInJIT.swift` starts it with the ID of the app's process and the pairing file, and `Sources/PairingHost.m` pairs the device. If it does not work, `StikJIT/log.txt` in the app's folder in Files says what happened. The pairing file next to it is secret.

## Display and input

While the guest runs, the app shows its 320×480 screen with touch, a Home button, and power, volume and pause controls. Locking, unlocking and waking up from the guest's own sleep work, and the guest clock follows the host.

`engine/ios-bridge.c` connects QEMU to `Sources/QEMUDisplayView.swift`, and `engine/patches` holds the changes to QEMU itself. `engine/test/run-headless.sh` boots your firmware on Linux through the same bridge, plays a script from `engine/test/scenarios` and saves screenshots.

## Storage

The iPod has 7.9 GB, of which about 7.4 GB are free. The file system in the usual images is only 500 MB in size, so it grows to that size at the first boot. This does not take up space on the host until the guest uses it.

What the guest saves goes to `changes.bin` in the folder of the NAND image and is there again after a restart, even if iOS killed the app. As on a real device, the guest writes its files out about every 30 seconds, so the latest changes can be missing then. The image itself is never modified. The trash button next to the version can erase that file only.

`engine/patches/0010-ipod-touch-keep-nand-changes.patch` does this, and explains why it saves logical pages instead of the contents of the flash chips.

## Firmware files

The app does not contain firmware. **Get** next to iPhone OS 2.1.1 gets its three images from the [release of the qemu-ios project](https://github.com/devos50/qemu-ios/releases/tag/n72ap_v1), checks their SHA-256 hashes, and unpacks the NAND image. That is a download of 260 MB, and 1.1 GB afterwards. Images that are already there are kept.

## Starting another device

QEMU cannot be initialized twice, as it never releases all that it has. So both emulators are frameworks, and the app loads another copy of one for every device that it starts after the first (`Sources/EngineLibrary.c`). A copy has variables of its own. A stopped device gives the memory of the guest back, but 30 to 60 MB stay in use until the app gets closed.

## Devices and versions

The app has two emulators. The first runs only iPhone OS 2.1.1 for the iPod touch 2G, with Cydia, 8 GB and current certificates. Most of this file is about that one. The other is [the emulator](https://github.com/samhenrigold/qemu-ios) of [Light Touch](https://github.com/samhenrigold/LightTouchMac) by Sam Henri Gold. It runs everything else on the **iOS Versions** page: from the original iPhone and iPod touch with iPhone OS 1 to the iPhone 4, the iPod touch 4G and the iPad, and iOS 9.0, 9.1, 9.2.1 and 9.3.5 on the iPhone 5.

**Get** downloads the firmware from Apple, checks it, and turns it into a device on the iPhone itself, with Light Touch's converter. Where Apple does not offer a version, **Open** takes the file from you. Versions from 4.0 start once during that, to create the keys for their data, so they need JIT then. An iPhone runs all devices but the iPad, which needs an iPad.

| Where | What |
| --- | --- |
| `engine/lighttouch/build.sh`, `patches` | Builds the emulator as a framework that the app loads when it needs it |
| `engine/lighttouch/guest-gl.sh`, `.github/workflows/build-angle.yml` | iOS 7 draws with OpenGL ES: the library in the guest that hands its calls to the emulator, and [ANGLE](https://chromium.googlesource.com/angle/angle), which draws them with Metal |
| `engine/lighttouch/prepare-converter.sh`, `converter-patches` | What makes Light Touch's converter run on iOS |
| `engine/lighttouch/guest-tools.sh`, `guest` | Builds the small programs that run inside the devices |
| `Sources/LightTouchDevices.swift` | Sets devices up and puts the arguments for the emulator together |
| `engine/lighttouch/test` | Runs that same file on Linux |
| `guest/make-catalog.py`, `guest/make-device-list.py` | Make the app's catalogs from Light Touch's, and `guest/more-firmware.json` for iOS 9 |

Versions marked **TESTED** were set up and started that way on Linux. Light Touch runs the others marked **NEW**, but nobody tried them with this app.

## Cydia

**Settings → Install Cydia** is on by default. Light Touch's emulator gets it while a version is set up: Cydia 1.1.30 from iPhone OS 2 on, with Substrate from 3 to 6, and Nullriver's Installer on iPhone OS 1. The servers that Installer had its packages from are gone. The app downloads all this from the repositories of [Legacy iOS Kit](https://github.com/LukeZGD/Legacy-iOS-Kit) and Light Touch, and checks the SHA-1 hashes. On the iPod touch 2G, Substrate does not start again after a restart, because iOS 4.2.1 then hangs at the Apple logo.

iOS 9 can't write to its system volume while it runs. There, a script takes the place of `dpkg` and keeps what Cydia asks for. The next time that you start the device, the app first starts it from Apple's restore disk, which can write to that volume, and lets the real `dpkg` finish (`engine/lighttouch/guest/it_packages.c`). There is no Substrate for it, so tweaks do not work.

**Settings → Start with “Hello”** shows Apple's setup assistant on devices with iOS 7 or later that you get from then on. It is off by default, and they start at the Home screen.

The rest of this section is about iPhone OS 2.1.1. There, it puts Cydia 1.1.27 and what it needs on the iPod the next time that it starts. The home screen can restart once after that, while Cydia finishes installing itself. Unsigned programs run, since the images already turn off the signature checks of the kernel.

`guest/make-cydia.py` packs this when the app gets built, from Saurik's own packages with the hashes in `guest/cydia-packages.txt`. It changes two places in Cydia, which otherwise quits at once on iPhone OS 2 and after the emulator was closed at a bad time. It also skips the step that moves folders to another partition, keeps APT's cache in a folder which the iPod empties when it starts, and gives this Cydia a version above all others, as a complete upgrade would otherwise replace it with one that quits at once. Where that already happened, starting the iPod with a new version of the app repairs it, and keeps the other packages.

## Internet

The guest sees an open Wi-Fi network named **QEMU**, which shares the connection of the device through QEMU's user networking. Choose it once in the guest's Settings → Wi-Fi. The guest can open connections, but nothing can connect to it from outside.

The devices of Light Touch's emulator know that network from when they are set up, and trust the certificate authority of the app. `engine/lighttouch/patches/0005-net-make-the-secure-connections-of-the-guest.patch` makes their secure connections in the same way.

`engine/patches/0009-ipod-touch-emulate-the-wi-fi-chip.patch` emulates the BCM4325 chip for Apple's own driver.

Secure connections work with current certificates, although iPhone OS 2.1.1 only knows TLS 1.0 and SHA-1. The emulator ends the guest's connections to the HTTPS, SMTPS, IMAPS and POP3S ports itself, and connects to the actual server with TLS 1.2. It checks that server's certificate against Mozilla's root certificates of the day that the app was built, and shows the guest a certificate from an authority that it created for this guest only. Its key stays in the app. If the server's certificate is not valid, the guest warns about it as usual. Connections to a bare address, and those that become secure later (STARTTLS), do not get this. Nor does it make old Safari understand today's pages.

Common firmware images have the DNS service turned off, so the app turns it back on with the files in `guest/services`. Those also keep the home screen from drawing with the graphics chip, which is not emulated and made it freeze when an app opened. `engine/patches/0012-ipod-touch-names-and-https.patch` contains both the installer for those files and the secure connections.

## Build workflow

The **Build IPA with iOS QEMU Runtime** workflow compiles the two emulators and their iOS dependencies, puts them into the app as frameworks, and packages an unsigned IPA. **Take pictures of the app** builds the same pages for the simulator, with `test/ui` in place of the emulators, and takes pictures of them. It also starts the JIT helper there, with a debugger that only pretends.

## Current limitations

- Storage, secure connections, Cydia and the other iOS versions have been tested with the headless Linux build, not on a device yet.
- Devices from before version 0.7 of the app have to be set up again for Cydia and the current certificates.
- iOS 7 is new and only 7.1.2 has been tested. Its first start takes a few minutes, and it reacts slowly for the first two or three minutes after every start, while it does its own work in the background. Its Bluetooth is off.
- The status bar still says iPod or iPad instead of QEMU on iPhone OS 2.1.1, and on those devices from iOS 4.2.
- The iPhone 5 only has iOS 9, and it is experimental. Setting it up downloads 1.7 GB, needs about 9 GB of free space, and starts it twice, which can take half an hour. It makes its secure connections itself. iOS 8.0 and 10.3.4 do not work yet. 9.3.5 is the last iOS 9 that Apple made for it.
- The NAND target is 8 GiB raw capacity; usable guest space is lower after firmware and reserved blocks.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- QEMU source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- Light Touch: https://github.com/samhenrigold/LightTouchMac and https://github.com/samhenrigold/qemu-ios, under the GPL. The workflows name the versions that the app uses.
- The upstream source and licenses are included in the engine build source.

<!-- ChatGPT GitHub write-permission check -->
