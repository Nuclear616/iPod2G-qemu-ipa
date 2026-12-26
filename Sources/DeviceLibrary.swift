import CryptoKit
import FirmwareKit
import Foundation
import HostRuntime
import UIKit

/// The devices that run in Light Touch's engine: gets their firmware, sets them up, and starts them.
@MainActor
final class DeviceLibrary: ObservableObject {
    struct Job {
        let id: String
        var step: String
        var fraction: Double
    }

    /// The ones that are set up
    @Published private(set) var installed: Set<String> = []
    /// Those of them with Cydia, or Installer
    @Published private(set) var jailbroken: Set<String> = []
    @Published private(set) var job: Job?
    /// How the last thing that was done to a device ended
    @Published private(set) var message: (id: String, text: String)?
    private var task: Task<Void, Never>?

    init() {
        try? LightTouchDevices.remove(Self.workFolder)
        reload()
        explainUnfinishedJob()
    }

    /// The iPad only runs on an iPad, everything else runs on both.
    static func canRun(board: String) -> Bool {
        board != Board.k48.rawValue || UIDevice.current.userInterfaceIdiom == .pad
    }

    private static func check(board: String) throws {
        guard canRun(board: board) else {
            throw LightTouchDevices.Failure("The iPad only runs on an iPad.")
        }
    }

    // MARK: Jobs that did not finish

    /// What the app does at the moment, in case that it does not survive that
    private static let unfinishedKey = "unfinishedJob"
    private var lastNote = Date.distantPast

    private func noteJob(_ job: Job) {
        guard Date().timeIntervalSince(lastNote) > 0.5 else { return }
        lastNote = Date()
        UserDefaults.standard.set(
            ["id": job.id, "step": job.step, "percent": String(Int(job.fraction * 100)), "memory": AppMemory.description],
            forKey: Self.unfinishedKey)
    }

    private func explainUnfinishedJob() {
        guard let note = UserDefaults.standard.dictionary(forKey: Self.unfinishedKey) as? [String: String],
              let id = note["id"], let step = note["step"], let percent = note["percent"], let memory = note["memory"]
        else { return }
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        message = (id, "The app closed before this was ready. It was at “\(step)” (\(percent)%), and used \(memory) memory.")
    }

    // MARK: Files

    /// Has a folder for each device. In that, base has what setting it up made, and changes what the device saved.
    nonisolated private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Devices", isDirectory: true)
    }

    nonisolated private static func folder(of id: String) -> URL {
        folder.appendingPathComponent(id, isDirectory: true)
    }

    /// What the device writes to its serial port, from its last start
    nonisolated private static func console(of id: String) -> URL {
        folder(of: id).appendingPathComponent("console.log")
    }

    /// Hidden, and on the same volume as the devices. What is in there is worthless once nothing uses it.
    nonisolated private static var workFolder: URL { folder.appendingPathComponent(".work", isDirectory: true) }

    /// Hidden as well. Keeps firmware from its download until the device is ready, in case that something goes wrong.
    nonisolated private static var downloadFolder: URL { folder.appendingPathComponent(".downloads", isDirectory: true) }

    nonisolated private static func download(of id: String) -> URL {
        downloadFolder.appendingPathComponent("\(id).ipsw")
    }

    nonisolated private static var bootROMFolder: URL { folder.appendingPathComponent("BootROMs", isDirectory: true) }
    nonisolated private static var jailbreakFolder: URL { folder.appendingPathComponent("Jailbreak", isDirectory: true) }

    /// Not with the devices, as it holds a private key.
    nonisolated private static func authority() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("devices-authority.key")
    }

    nonisolated private static func hasDevice(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(of: id).appendingPathComponent("base/device.lock.json").path)
    }

    private func reload() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []
        installed = Set(names.filter { Self.hasDevice($0) })
        jailbroken = installed.filter { LightTouchDevices.isJailbroken(base: Self.folder(of: $0).appendingPathComponent("base")) }
    }

    // MARK: Setting up

    /// Downloads the firmware of a device, or takes it from a file, and sets the device up.
    func setUp(_ version: SupportedDevice.Version, from file: URL?, store: QEMUFileStore) {
        guard task == nil, let id = version.id else { return }
        store.refreshJITStatus()
        do {
            guard let catalog = Bundle.main.url(forResource: "firmware-catalog", withExtension: "json"),
                  let tools = Bundle.main.url(forResource: "guest-tools", withExtension: "json") else {
                throw LightTouchDevices.Failure("This build of the app is incomplete. Install it again.")
            }
            let entry = try LightTouchDevices.entry(id, in: catalog)
            try Self.check(board: entry.board)
            // Say so before a download of several hundred megabytes, not after it.
            if LightTouchDevices.startsDuringSetup(entry), !store.jitAvailable {
                throw LightTouchDevices.Failure("\(version.name) starts once while it is set up, so enable JIT first.")
            }
            try Self.useMachines()
            let installsCydia = store.installsCydia && LightTouchDevices.canInstallCydia(entry)
            let showsSetupAssistant = store.showsSetupAssistant
            message = nil
            job = Job(id: id, step: "Starting", fraction: 0)
            UIApplication.shared.isIdleTimerDisabled = true
            task = Task { [weak self] in
                let result = await Self.run { report in
                    try await Self.setUp(
                        entry, catalog: catalog, tools: tools, from: file, installsCydia: installsCydia,
                        showsSetupAssistant: showsSetupAssistant, report: report)
                } report: { step, fraction in
                    Task { @MainActor in self?.report(id, step, fraction) }
                }
                self?.finished(id, result)
            }
        } catch {
            message = (id, error.localizedDescription)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func report(_ id: String, _ step: String, _ fraction: Double) {
        // These arrive in no particular order.
        guard let job, job.id == id, fraction >= job.fraction else { return }
        let new = Job(id: id, step: step, fraction: fraction)
        self.job = new
        noteJob(new)
    }

    private func finished(_ id: String, _ result: Result<Void, Error>) {
        task = nil
        job = nil
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        UIApplication.shared.isIdleTimerDisabled = false
        reload()
        switch result {
        case .success:
            message = (id, "Ready to start.")
        case let .failure(error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                try? LightTouchDevices.remove(Self.downloadFolder)
                message = nil
            } else {
                let keepsDownload = FileManager.default.fileExists(atPath: Self.download(of: id).path)
                message = (id, Self.describe(error) + (keepsDownload ? " The next try does not need to download it again." : ""))
            }
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if case let .error(_, message, _) = Preparer.errorEvent(error) { return message }
        return error.localizedDescription
    }

    nonisolated private static func run(
        _ body: @escaping @Sendable (@escaping @Sendable (String, Double) -> Void) async throws -> Void,
        report: @escaping @Sendable (String, Double) -> Void
    ) async -> Result<Void, Error> {
        do {
            try await body(report)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func setUp(
        _ entry: FirmwareEntry, catalog: URL, tools: URL, from file: URL?, installsCydia: Bool, showsSetupAssistant: Bool,
        report: @escaping @Sendable (String, Double) -> Void
    ) async throws {
        let manager = FileManager.default
        try LightTouchDevices.remove(workFolder)
        try manager.createDirectory(at: workFolder, withIntermediateDirectories: true)
        defer { try? LightTouchDevices.remove(workFolder) }
        try excludeFromBackup(folder)
        let siblingID = LightTouchDevices.siblingID(of: entry)
        try keepDownloads(of: [file == nil ? entry.id : nil, siblingID].compactMap { $0 })
        try checkFreeSpace(for: entry, downloads: file == nil && !manager.fileExists(atPath: download(of: entry.id).path))

        // The download takes about as long as the rest.
        let share = 0.5
        let firmware = try await firmware(entry, from: file) { report($0, $1 * share) }
        var sibling: URL?
        if let id = siblingID {
            sibling = try await Self.firmware(LightTouchDevices.entry(id, in: catalog), from: nil) { step, _ in
                report("\(step) (second file)", share)
            }
        }
        try await getBootROM(for: entry)
        try unpackTools(tools)
        if installsCydia { try await getJailbreak(for: entry) { report("Downloading Cydia", share) } }
        let authority = try authority()
        guard lighttouch_prepare_authority(authority.path) else {
            throw LightTouchDevices.Failure("The certificate for secure connections could not be created.")
        }

        let destination = folder(of: entry.id)
        try LightTouchDevices.remove(destination)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            let converter = workFolder.appendingPathComponent("converter", isDirectory: true)
            try manager.createDirectory(at: converter, withIntermediateDirectories: true)
            try await LightTouchDevices.setUp(
                .init(catalog: catalog, id: entry.id, ipsw: firmware, sibling: sibling, bootroms: bootROMFolder,
                      guestTools: toolsFolder, jailbreak: installsCydia ? jailbreakFolder : nil,
                      showsSetupAssistant: showsSetupAssistant, authority: authority),
                at: destination.appendingPathComponent("base", isDirectory: true), work: converter,
                progress: { report($0, share + (1 - share) * $1) }, boot: boot)
        } catch {
            try? LightTouchDevices.remove(destination)
            throw error
        }
        try? LightTouchDevices.remove(downloadFolder)
    }

    /// Deletes what was downloaded for anything else.
    nonisolated private static func keepDownloads(of ids: [String]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: downloadFolder, withIntermediateDirectories: true)
        let wanted = Set(ids.map { download(of: $0).lastPathComponent })
        for name in try manager.contentsOfDirectory(atPath: downloadFolder.path) where !wanted.contains(name) {
            try manager.removeItem(at: downloadFolder.appendingPathComponent(name))
        }
    }

    nonisolated private static func excludeFromBackup(_ folder: URL) throws {
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    nonisolated private static func checkFreeSpace(for entry: FirmwareEntry, downloads: Bool) throws {
        let needed = entry.estimates.peakBytes + (downloads ? entry.source.bytes ?? 0 : 0)
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free >= needed else {
            let sizes = [needed, free].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            throw LightTouchDevices.Failure("Setting this up needs \(sizes[0]), and only \(sizes[1]) are free.")
        }
    }

    /// Returns the checked firmware file.
    nonisolated private static func firmware(
        _ entry: FirmwareEntry, from file: URL?, progress: @escaping @Sendable (String, Double) -> Void
    ) async throws -> URL {
        let copy = file == nil ? download(of: entry.id) : workFolder.appendingPathComponent("\(entry.id).ipsw")
        if FileManager.default.fileExists(atPath: copy.path) {
            progress("Checking the firmware", 0)
            if let expected = entry.source.sha1, try sha1(of: copy) == expected.lowercased() { return copy }
            try FileManager.default.removeItem(at: copy)
        }
        if let file {
            progress("Copying the firmware", 0)
            let hasAccess = file.startAccessingSecurityScopedResource()
            defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: file, to: copy)
        } else {
            guard let url = entry.source.url else { throw LightTouchDevices.Failure("Nobody offers this firmware.") }
            let size = max(entry.source.bytes ?? 0, 1)
            try await FileDownload.run(url, to: copy) {
                progress("Downloading the firmware", 0.95 * min(1, Double($0) / Double(size)))
            }
        }
        progress("Checking the firmware", 0.95)
        guard let expected = entry.source.sha1, try sha1(of: copy) == expected.lowercased() else {
            try? FileManager.default.removeItem(at: copy)
            throw LightTouchDevices.Failure(
                file == nil ? "The firmware did not arrive intact. Try again."
                    : "This is not the firmware file of version \(entry.version) (\(entry.build)) for this device.")
        }
        try Task.checkCancellation()
        return copy
    }

    nonisolated private static func sha1(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = Insecure.SHA1()
        while try autoreleasepool(invoking: {
            let chunk = try file.read(upToCount: 4 * 1024 * 1024) ?? Data()
            hash.update(data: chunk)
            return !chunk.isEmpty
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The oldest devices start from the code in their chip. It is not in the firmware, so it comes separately.
    nonisolated private static func getBootROM(for entry: FirmwareEntry) async throws {
        guard let board = Board(rawValue: entry.board), !board.isKBoot,
              let file = FirmwareFile.bootROMs.first(where: { $0.name == board.bootrom }) else { return }
        let destination = bootROMFolder.appendingPathComponent(file.name)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        try FileManager.default.createDirectory(at: bootROMFolder, withIntermediateDirectories: true)
        try await FirmwareInstaller.install(file, in: bootROMFolder) { _, _ in }
    }

    /// Gets what the jailbreak of this version installs. It stays there for the next device.
    nonisolated private static func getJailbreak(for entry: FirmwareEntry, downloads: () -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: jailbreakFolder, withIntermediateDirectories: true)
        for file in LightTouchDevices.jailbreakFiles(for: entry) {
            let destination = jailbreakFolder.appendingPathComponent(file.name)
            if manager.fileExists(atPath: destination.path) {
                if try sha1(of: destination) == file.sha1 { continue }
                try manager.removeItem(at: destination)
            }
            downloads()
            let download = workFolder.appendingPathComponent(file.name)
            try await FileDownload.run(file.url, to: download) { _ in }
            guard try sha1(of: download) == file.sha1 else {
                throw LightTouchDevices.Failure("\(file.name) did not arrive intact. Try again.")
            }
            try manager.moveItem(at: download, to: destination)
        }
    }

    nonisolated private static var toolsFolder: URL { workFolder.appendingPathComponent("tools", isDirectory: true) }

    /// The app carries the programs for the guest as text, since what signs the app must not take them for its own.
    nonisolated private static func unpackTools(_ file: URL) throws {
        let tools = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: file))
        try FileManager.default.createDirectory(at: toolsFolder, withIntermediateDirectories: true)
        for (name, contents) in tools {
            try contents.write(to: toolsFolder.appendingPathComponent(name))
        }
    }

    /// Runs the device while it is being set up, until it stops or its log has the text.
    @Sendable nonisolated private static func boot(_ run: LightTouchDevices.Run) throws -> (exited: Bool, sawMarker: Bool) {
        try start(run.arguments, log: folder.appendingPathComponent("setup.log"))
        let isFinished = { lighttouch_state() == Int32(QEMU_IOS_STATE_FINISHED.rawValue) }
        let end = Date().addingTimeInterval(run.timeout)
        var sawStop = false
        var powerdown: Date?
        while !isFinished(), !sawStop, Date() < end {
            Thread.sleep(forTimeInterval: 0.3)
            guard run.stop != nil || run.powerdown != nil,
                  let log = try? String(contentsOf: run.serial, encoding: .isoLatin1) else { continue }
            sawStop = run.stop.map(log.contains) ?? false
            if let request = run.powerdown, powerdown == nil, log.contains(request.marker) || lighttouch_has_home_screen() {
                powerdown = Date().addingTimeInterval(request.delay)
            }
            if let time = powerdown, Date() >= time {
                powerdown = .distantFuture // Asking once is enough.
                lighttouch_request_powerdown()
            }
        }
        // When its time is up, a device that should turn itself off still does so, which leaves its flash in order.
        if run.powerdown != nil, powerdown == nil, !isFinished() {
            lighttouch_request_powerdown()
            let end = Date().addingTimeInterval(60)
            while !isFinished(), Date() < end { Thread.sleep(forTimeInterval: 0.3) }
        }
        let exited = isFinished()
        // Nothing may write to the files of the device once this returns.
        let deadline = Date().addingTimeInterval(30)
        while !isFinished() {
            lighttouch_request_stop()
            guard Date() < deadline else { throw LightTouchDevices.Failure("The emulator did not stop. Reopen the app.") }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return (exited, sawStop || powerdown != nil)
    }

    // MARK: Starting

    /// Tells the converter about the machines, which only the engine knows.
    nonisolated private static func useMachines() throws {
        try LightTouchDevices.use(machines())
    }

    nonisolated private static func machines() throws -> [DeviceInfo] {
        var message = [CChar](repeating: 0, count: 512)
        guard lighttouch_load(&message, message.count) else {
            throw LightTouchDevices.Failure(String(cString: message))
        }
        var machines: [DeviceInfo] = []
        while let machine = lighttouch_machine_at(Int32(machines.count))?.pointee {
            machines.append(DeviceInfo(
                machine: String(cString: machine.machine), board: String(cString: machine.board),
                screenWidth: Int(machine.screen_width), screenHeight: Int(machine.screen_height),
                screenScale: Int(machine.screen_scale), defaultOrientation: Int(machine.default_orientation),
                hasCellular: machine.has_cellular, hasUSBHost: machine.has_usb_host, hasCompass: machine.has_compass,
                panelMin: Int(machine.panel_min), panelMaxWidth: Int(machine.panel_max_width),
                panelMaxHeight: Int(machine.panel_max_height), panelWidthStep: Int(machine.panel_width_step),
                panelMaxPixels: Int(machine.panel_max_pixels)))
        }
        return machines
    }

    nonisolated private static func start(_ arguments: [String], log: URL) throws {
        var message = [CChar](repeating: 0, count: 512)
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        guard lighttouch_start(Int32(arguments.count), &pointers, log.path, &message, message.count) == 0 else {
            throw LightTouchDevices.Failure(String(cString: message))
        }
    }

    func start(_ id: String, board: String, store: QEMUFileStore) {
        guard task == nil, !store.isRunning else { return }
        store.refreshJITStatus()
        do {
            try Self.check(board: board)
            guard store.jitAvailable else { throw LightTouchDevices.Failure(store.jitDescription) }
            let machines = try Self.machines()
            LightTouchDevices.use(machines)
            guard let machine = machines.first(where: { $0.board == board }) else {
                throw LightTouchDevices.Failure("The emulator does not have this device.")
            }
            guard let roots = Bundle.main.url(forResource: "cacert", withExtension: "pem") else {
                throw LightTouchDevices.Failure("This build of the app is incomplete. Install it again.")
            }
            let folder = Self.folder(of: id)
            let base = folder.appendingPathComponent("base", isDirectory: true)
            if LightTouchDevices.hasWaitingPackages(base: base, serial: Self.console(of: id)) {
                return installPackages(id) { [weak self] in self?.start(id, board: board, store: store) }
            }
            if LightTouchDevices.needsForcedWiFi(base: base) {
                unsetenv("IT_WIFI_AUTOJOIN")
            } else {
                setenv("IT_WIFI_AUTOJOIN", "0", 1)
            }
            let arguments = try LightTouchDevices.arguments(
                base: base,
                changes: folder.appendingPathComponent("changes", isDirectory: true),
                bootroms: Self.bootROMFolder, serial: Self.console(of: id),
                https: (roots, Self.authority()))
            try Self.start(arguments, log: folder.appendingPathComponent("emulator.log"))
            message = nil
            let engine = LightTouchGuestEngine(panelSize: machine.screenPixels)
            engine.startAudio()
            // Cydia offers to restart the device, which ends here with one that gets its packages before it starts.
            store.show(engine) { [weak self, weak store] in
                guard let self, let store,
                      LightTouchDevices.hasWaitingPackages(base: base, serial: Self.console(of: id)) else { return }
                start(id, board: board, store: store)
            }
        } catch {
            message = (id, Self.describe(error))
        }
    }

    /// Finishes what Cydia was asked for on iOS 9, then starts the device.
    private func installPackages(_ id: String, then start: @escaping @MainActor () -> Void) {
        message = nil
        job = Job(id: id, step: "Installing packages", fraction: 0)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            let result = await Self.run { _ in
                let folder = Self.folder(of: id)
                let serial = folder.appendingPathComponent("packages.log")
                try? FileManager.default.removeItem(at: serial)
                // It only tries once. What fails stays in the log, and Cydia can be asked again.
                defer { try? FileManager.default.removeItem(at: Self.console(of: id)) }
                try LightTouchDevices.installPackages(
                    base: folder.appendingPathComponent("base", isDirectory: true),
                    changes: folder.appendingPathComponent("changes", isDirectory: true),
                    bootroms: Self.bootROMFolder, serial: serial, boot: Self.boot)
            } report: { _, _ in }
            guard let self else { return }
            finished(id, result)
            if case .success = result { start() }
        }
    }

    // MARK: Removing

    /// Takes back everything that the device has saved.
    func erase(_ id: String) {
        remove(Self.folder(of: id).appendingPathComponent("changes"), of: id, done: "It is as new again.")
    }

    func delete(_ id: String) {
        remove(Self.folder(of: id), of: id, done: "Deleted.")
        if task == nil { try? LightTouchDevices.remove(Self.downloadFolder) }
        reload()
    }

    private func remove(_ url: URL, of id: String, done: String) {
        guard task == nil, lighttouch_state() != Int32(QEMU_IOS_STATE_RUNNING.rawValue) else { return }
        do {
            try LightTouchDevices.remove(url)
            message = (id, done)
        } catch {
            message = (id, error.localizedDescription)
        }
    }
}
