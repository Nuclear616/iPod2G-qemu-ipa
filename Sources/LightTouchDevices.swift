import FirmwareKit
import Foundation
import HostRuntime

/// Sets devices up for Light Touch's engine and starts them. There is nothing of iOS in here, so that
/// engine/lighttouch/test can compile it on Linux as well.
enum LightTouchDevices {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// One command line for the engine. It gets its code cache from here, since the standard size of that is far
    /// too large for a phone.
    private static func arguments(_ argv: [String]) -> [String] {
        var argv = argv
        // Light Touch forwards the keyboard of a Mac. Here it would only make the iPad complain about it.
        if let index = argv.firstIndex(where: { $0.hasPrefix("usb-kbd") }), index > 0, argv[index - 1] == "-device" {
            argv.removeSubrange(index - 1 ... index)
        }
        let cache = "split-wx=on,tb-size=128"
        if let index = argv.firstIndex(of: "-accel"), index + 1 < argv.count {
            argv[index + 1] += "," + cache
        } else {
            argv += ["-accel", "tcg," + cache]
        }
        return argv
    }

    /// Tells the converter which machines the engine has. Its own way to find out is to start a program.
    static func use(_ machines: [DeviceInfo]) { Machines.set(machines) }

    // MARK: Setting up

    /// The files of the firmware and what a device needs apart from it
    struct Source {
        var catalog: URL
        var id: String
        var ipsw: URL
        /// The firmware whose restore system this one borrows, see siblingID(of:)
        var sibling: URL?
        /// Has bootrom_240_4 for an iPod touch 2G.
        var bootroms: URL
        /// Has it_keybag and it_keybag-armv6, and the OpenGLES and gles-names.h of iOS 7.
        var guestTools: URL
        /// Has the jailbreakFiles(for:), to install Cydia, or Installer on version 1, which is older than Cydia.
        var jailbreak: URL?
        /// Whether the first start leads through Apple's setup assistant, for the versions of hasSetupAssistant(_:).
        var showsSetupAssistant = false
        /// Has the key and the certificate of the authority that the engine makes certificates with.
        var authority: URL?
    }

    static func entry(_ id: String, in catalog: URL) throws -> FirmwareEntry {
        try FirmwareEntry.load(id: id, fromCatalog: catalog)
    }

    /// Whether the device has to run once while it is being set up, to create the keys for its data.
    static func startsDuringSetup(_ entry: FirmwareEntry) -> Bool {
        FirmwareEntry.dataProtection(version: entry.version)
    }

    /// Whether there is a Cydia, or an Installer, for this version. On the iPhone 5, the converter only has it for iOS 9.
    static func canInstallCydia(_ entry: FirmwareEntry) -> Bool {
        !isPhone5(entry.board) || entry.version.hasPrefix("9.")
    }

    /// Whether the setup assistant of this version can be shown. It can be completed without Apple's servers.
    static func hasSetupAssistant(_ entry: FirmwareEntry) -> Bool {
        (Int(entry.version.prefix { $0 != "." }) ?? 0) >= 7
    }

    /// The converter does not make it trust the authority of the engine. Its iOS can do without: it knows TLS 1.2.
    private static func isPhone5(_ board: String?) -> Bool { board == "n42ap" }

    static func siblingID(of entry: FirmwareEntry) -> String? { entry.recipe?.keybagRamdiskFrom }

    struct JailbreakFile {
        let name: String
        let url: URL
        let sha1: String
    }

    static func jailbreakFiles(for entry: FirmwareEntry) -> [JailbreakFile] {
        guard isVersion1(entry) else {
            return SystemEdits.Cydia.files.map {
                JailbreakFile(name: $0.name, url: URL(string: SystemEdits.Cydia.source + $0.name)!, sha1: $0.sha1)
            }
        }
        let name = "Installer-2.63.zip"
        return [JailbreakFile(
            name: name,
            url: URL(string: "https://raw.githubusercontent.com/samhenrigold/lighttouchmac/"
                + "d3d53f39ebc7f15261319d8e7efac6bb5c189a50/build-support/jailbreak/\(name)")!,
            sha1: "fc170f683dfacf658ac75aecc7ee19dbd59dadcd")]
    }

    private static func isVersion1(_ entry: FirmwareEntry) -> Bool { entry.version.hasPrefix("1.") }

    /// A start of the engine while a device is being set up. It ends when the device turns itself off, or when the log
    /// at serial has the text to stop at.
    struct Run: Sendable {
        var arguments: [String]
        var serial: URL
        var stop: String?
        /// Asks the device to turn itself off this many seconds after its log has the marker, or its home screen is up.
        var powerdown: (marker: String, delay: Double)?
        var timeout: Double
    }

    /// Makes the files of a device in the folder at destination. work must be empty, and on the same volume.
    static func setUp(
        _ source: Source, at destination: URL, work: URL,
        progress: @escaping @Sendable (_ step: String, _ fraction: Double) -> Void,
        boot: @escaping @Sendable (Run) throws -> (exited: Bool, sawMarker: Bool)
    ) async throws {
        let manager = FileManager.default
        var entry = try entry(source.id, in: source.catalog)
        // From version 5, the first start would lead through the setup assistant.
        let skipsSetup = !(source.showsSetupAssistant && hasSetupAssistant(entry))
        entry.recipe?.options["skip_setup"] = skipsSetup
        let jailbreak = canInstallCydia(entry) ? source.jailbreak : nil
        if jailbreak != nil { entry.recipe?.options["jailbreak"] = true }

        // The converter looks for these where the app of Light Touch has them, next to its helper program. There is
        // no such program here.
        let helper = work.appendingPathComponent("MacOS/LightTouchDevice")
        let resources = work.appendingPathComponent("Resources/Device", isDirectory: true)
        try manager.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("Not a program\n".utf8).write(to: helper)
        for name in ["bootrom_240_4", "bootrom_s5l8900"] {
            let bootrom = source.bootroms.appendingPathComponent(name)
            if manager.fileExists(atPath: bootrom.path) {
                try manager.copyItem(at: bootrom, to: resources.appendingPathComponent(name))
            }
        }

        Preparer.inProcess = { request in
            guard request.stopPattern == nil else { throw Failure("This firmware needs a boot that the app cannot do.") }
            let started = Date()
            let result = try boot(Run(
                arguments: arguments(request.argv), serial: request.serial, stop: request.stop,
                powerdown: request.powerdown, timeout: request.timeout))
            return .init(exited: result.exited, marker: result.sawMarker, seconds: Date().timeIntervalSince(started))
        }
        defer { Preparer.inProcess = nil }

        var options = Preparer.Options(
            entry: entry, ipsw: source.ipsw, out: work.appendingPathComponent("device", isDirectory: true),
            helper: helper, guestTools: work.appendingPathComponent("guest/tools", isDirectory: true))
        options.language = Locale.preferredLanguages.first
        options.authority = try source.authority.map(certificate)
        if let id = siblingID(of: entry) {
            guard let sibling = source.sibling else { throw Failure("The firmware \(id) is missing.") }
            options.sibling = (try LightTouchDevices.entry(id, in: source.catalog), sibling)
        }
        try manager.createDirectory(at: options.out, withIntermediateDirectories: true)

        // It looks for Installer next to the tools.
        try manager.createDirectory(at: options.guestTools, withIntermediateDirectories: true)
        for name in try manager.contentsOfDirectory(atPath: source.guestTools.path) {
            try manager.copyItem(
                at: source.guestTools.appendingPathComponent(name), to: options.guestTools.appendingPathComponent(name))
        }
        options.cydia = jailbreak
        if let jailbreak, isVersion1(entry) {
            let folder = work.appendingPathComponent("guest/jailbreak", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in jailbreakFiles(for: entry) {
                try manager.copyItem(
                    at: jailbreak.appendingPathComponent(file.name), to: folder.appendingPathComponent(file.name))
            }
        }

        let tracker = Tracker(progress)
        try await VolumeMount.$backend.withValue(.writer) {
            try await Preparer.create(options) { tracker.handle($0) }
        }
        try Task.checkCancellation()
        try manager.moveItem(at: options.out, to: destination)
    }

    /// The certificate in the engine's file with the authority: the sizes of the key and the certificate, then both
    private static func certificate(of authority: URL) throws -> Data {
        let data = try Data(contentsOf: authority)
        let sizes = data.prefix(8).reduce(into: [0, 0]) { $0 = [$0[0] << 8 | $0[1] >> 24, ($0[1] << 8 | Int($1)) & 0xffff_ffff] }
        guard data.count > 8, sizes[0] > 0, sizes[1] > 0, data.count == 8 + sizes[0] + sizes[1] else {
            throw Failure("The file with the certificate authority is damaged.")
        }
        return data.suffix(sizes[1])
    }

    /// Turns the events of the converter into the name of a step and how much of everything is done.
    private final class Tracker: @unchecked Sendable {
        private let lock = NSLock()
        private let progress: @Sendable (String, Double) -> Void
        private var seconds: [Double] = []
        private var index = 0
        private var name = "Setting up"

        init(_ progress: @escaping @Sendable (String, Double) -> Void) { self.progress = progress }

        func handle(_ event: PrepareEvent) {
            lock.lock()
            defer { lock.unlock() }
            var fraction = 0.0
            switch event {
            case let .begin(steps, seconds):
                self.seconds = seconds.count == steps ? seconds : Array(repeating: 1, count: steps)
            case let .step(index, name):
                self.index = index
                self.name = name
            case let .progress(value, detail):
                fraction = value
                if let detail { name = detail }
            default:
                return
            }
            let total = seconds.reduce(0, +)
            let before = seconds.prefix(index).reduce(0, +)
            let current = seconds.indices.contains(index) ? seconds[index] : 0
            progress(name, total > 0 ? min(1, (before + current * fraction) / total) : 0)
        }
    }

    /// Whether the device in the folder at base got Cydia or Installer
    static func isJailbroken(base: URL) -> Bool { (try? DeviceLock.read(base: base))?.jailbroken ?? false }

    // MARK: Starting

    /// Whether the emulated Wi-Fi chip should claim after a while that the device is in the network, though it did not
    /// ask for that. Before version 3, the device then never asks for an address. All those join by themselves anyway,
    /// as they know the network from when they were set up, or once it was chosen in the settings.
    static func needsForcedWiFi(base: URL) -> Bool {
        let version = (try? DeviceLock.read(base: base))?.productVersion ?? ""
        return (Int(version.prefix { $0 != "." }) ?? 3) >= 3
    }

    /// The arguments that start the device in the folder at base. What the guest saves goes to the folder at
    /// changes, so without that one the device is as new. With https, the engine makes the secure connections for the
    /// guest: roots has the certificates of today's authorities, and authority is the file of the engine's own one.
    static func arguments(
        base: URL, changes: URL, bootroms: URL, serial: URL, https: (roots: URL, authority: URL)? = nil
    ) throws -> [String] {
        guard let lock = try DeviceLock.read(base: base), let board = lock.board.flatMap(Board.init(rawValue:)) else {
            throw Failure("The files of this device are incomplete. Delete it and set it up again.")
        }
        // Stopping a device doesn't shut it down. The first iPhone and iPod touch then need minutes to put their flash in
        // order, and iPhone OS 1.0 damages it in the attempt, so that is done here first. If that fails, they still try.
        _ = try? N45FTL.repair(nand: changes.appendingPathComponent("nand", isDirectory: true))
        let hasNOR = FileManager.default.fileExists(atPath: base.appendingPathComponent("nor.bin").path)
        let https = isPhone5(lock.board) ? nil : https
        let boot = try PreparedDeviceBoot.prepare(
            board: board, base: base, overlay: changes,
            writableNOR: hasNOR ? changes.appendingPathComponent("nor.bin") : nil, storageKey: nil,
            bootrom: bootroms.appendingPathComponent(board.bootrom).path)
        let configuration = try boot.configuration(
            bootArgs: "amfi_allow_any_signature=1 cs_enforcement_disable=1 serial=3",
            usbAddress: nil, wifi: true, guestPackage: nil, serial: "file:" + serial.path,
            audio: ["-audio", "driver=none"],
            netdev: BootRecipe.wifiNetdev(guestForward: "", restricted: false)
                + (https.map { ",tls-roots=\(escaped($0.roots)),tls-authority=\(escaped($0.authority))" } ?? ""),
            carrier: CarrierSettings())
        let argv = arguments(configuration.argv)
        // Before a device with these starts again, the packages that Cydia left are installed. So it must not restart by
        // itself.
        let hasPackages = FileManager.default.fileExists(atPath: base.appendingPathComponent(A6Packages.file).path)
        return hasPackages ? argv.map { $0 == "-no-shutdown" ? "-no-reboot" : $0 } : argv
    }

    // MARK: Packages on iOS 9

    /// Whether Cydia was asked for something that iOS 9 can't do while it runs. serial is the log of the last start.
    static func hasWaitingPackages(base: URL, serial: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: base.appendingPathComponent(A6Packages.file).path),
              let log = try? Data(contentsOf: serial, options: .alwaysMapped) else { return false }
        return log.range(of: Data(A6Packages.requested.utf8)) != nil
    }

    /// Starts the device from its restore disk, which does what Cydia was asked for, and turns the device off.
    static func installPackages(
        base: URL, changes: URL, bootroms: URL, serial: URL,
        boot: (Run) throws -> (exited: Bool, sawMarker: Bool)
    ) throws {
        let usual = "kboot=" + escaped(base.appendingPathComponent("kboot.bin"))
        let arguments = try arguments(base: base, changes: changes, bootroms: bootroms, serial: serial)
            .map { $0.replacingOccurrences(of: usual, with: "kboot=" + escaped(base.appendingPathComponent(A6Packages.file))) }
        _ = try boot(Run(arguments: arguments, serial: serial, timeout: 900))
        let log = try Data(contentsOf: serial, options: .alwaysMapped)
        guard log.range(of: Data(A6Packages.done.utf8)) != nil else {
            throw Failure("The packages could not be installed.")
        }
    }

    /// Removes files of a device, or of an attempt to set one up. The converter takes the permission to change some.
    static func remove(_ url: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return }
        let contents = manager.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey])
        while let item = contents?.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
            }
        }
        try manager.removeItem(at: url)
    }

    /// A path for an option of the engine, where a comma starts the next option
    private static func escaped(_ file: URL) -> String { file.path.replacingOccurrences(of: ",", with: ",,") }
}
