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
        /// Has it_keybag and it_keybag-armv6.
        var guestTools: URL
    }

    static func entry(_ id: String, in catalog: URL) throws -> FirmwareEntry {
        try FirmwareEntry.load(id: id, fromCatalog: catalog)
    }

    /// Whether the device has to run once while it is being set up, to create the keys for its data.
    static func startsDuringSetup(_ entry: FirmwareEntry) -> Bool {
        FirmwareEntry.dataProtection(version: entry.version)
    }

    static func siblingID(of entry: FirmwareEntry) -> String? { entry.recipe?.keybagRamdiskFrom }

    /// Makes the files of a device in the folder at destination. work must be empty, and on the same volume.
    /// boot runs the engine with these arguments. It ends it when the log at serial has the text to stop at.
    static func setUp(
        _ source: Source, at destination: URL, work: URL,
        progress: @escaping @Sendable (_ step: String, _ fraction: Double) -> Void,
        boot: @escaping @Sendable (_ arguments: [String], _ serial: URL, _ stop: String?, _ timeout: Double) throws
            -> (exited: Bool, sawStop: Bool)
    ) async throws {
        let manager = FileManager.default
        var entry = try entry(source.id, in: source.catalog)
        // From version 5, the first start would lead through the setup assistant, which wants Apple's servers.
        entry.recipe?.options["skip_setup"] = true

        // The converter looks for these where the app of Light Touch has them, next to its helper program. There is
        // no such program here, but it checks that the file exists.
        let helper = work.appendingPathComponent("MacOS/LightTouchDevice")
        let resources = work.appendingPathComponent("Resources/Device", isDirectory: true)
        try manager.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("Not a program\n".utf8).write(to: helper)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        for name in ["bootrom_240_4", "bootrom_s5l8900"] {
            let bootrom = source.bootroms.appendingPathComponent(name)
            if manager.fileExists(atPath: bootrom.path) {
                try manager.copyItem(at: bootrom, to: resources.appendingPathComponent(name))
            }
        }

        Preparer.inProcess = { request in
            guard request.stopPattern == nil else { throw Failure("This firmware needs a boot that the app cannot do.") }
            let started = Date()
            let result = try boot(arguments(request.argv), request.serial, request.stop, request.timeout)
            return .init(exited: result.exited, marker: result.sawStop, seconds: Date().timeIntervalSince(started))
        }
        defer { Preparer.inProcess = nil }

        var options = Preparer.Options(
            entry: entry, ipsw: source.ipsw, out: work.appendingPathComponent("device", isDirectory: true),
            helper: helper, guestTools: source.guestTools)
        options.language = Locale.preferredLanguages.first
        if let id = siblingID(of: entry) {
            guard let sibling = source.sibling else { throw Failure("The firmware \(id) is missing.") }
            options.sibling = (try LightTouchDevices.entry(id, in: source.catalog), sibling)
        }
        try manager.createDirectory(at: options.out, withIntermediateDirectories: true)

        let tracker = Tracker(progress)
        try await VolumeMount.$backend.withValue(.writer) {
            try await Preparer.create(options) { tracker.handle($0) }
        }
        try Task.checkCancellation()
        try manager.moveItem(at: options.out, to: destination)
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

    // MARK: Starting

    /// The arguments that start the device in the folder at base. What the guest saves goes to the folder at
    /// changes, so without that one the device is as new.
    static func arguments(base: URL, changes: URL, bootroms: URL, serial: URL) throws -> [String] {
        guard let lock = try DeviceLock.read(base: base), let board = lock.board.flatMap(Board.init(rawValue:)) else {
            throw Failure("The files of this device are incomplete. Delete it and set it up again.")
        }
        let hasNOR = FileManager.default.fileExists(atPath: base.appendingPathComponent("nor.bin").path)
        let boot = try PreparedDeviceBoot.prepare(
            board: board, base: base, overlay: changes,
            writableNOR: hasNOR ? changes.appendingPathComponent("nor.bin") : nil, storageKey: nil,
            bootrom: bootroms.appendingPathComponent(board.bootrom).path)
        let configuration = try boot.configuration(
            bootArgs: "amfi_allow_any_signature=1 cs_enforcement_disable=1 serial=3",
            usbAddress: nil, wifi: true, guestPackage: nil, serial: "file:" + serial.path,
            audio: ["-audio", "driver=none"],
            netdev: BootRecipe.wifiNetdev(guestForward: "", restricted: false))
        return arguments(configuration.argv)
    }
}
