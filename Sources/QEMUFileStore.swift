import SwiftUI
import UIKit

/// The images of iPhone OS 2.1.1 for the iPod touch 2G, which the engine in the app itself runs. Also knows which
/// engine runs, and whether the app may.
final class QEMUFileStore: ObservableObject {
    @Published private(set) var files: [URL] = []
    /// How the last thing that was done with the images ended, or how far it is
    @Published var status = ""
    @Published var importProgress: Double? = nil
    @Published private(set) var availableStorage = "Checking…"
    /// The one that runs, if any
    @Published private(set) var engine: GuestEngine?
    var isRunning: Bool { engine != nil }
    @Published private(set) var isPaused = false
    @Published private(set) var jitStatus = QEMU_IOS_JIT_NOT_ENABLED
    /// Counts how often a debugger was there in a row.
    private var debuggerSightings = 0
    private var jitTimer: Timer?
    /// Whether the app ended when it asked the debugger for memory the last time
    private var jitEndedTheApp = UserDefaults.standard.bool(forKey: QEMUFileStore.claimKey)
    private static let claimKey = "isClaimingJIT"
    @Published private(set) var isDownloading = false
    @Published private var isMissingStikDebug = false
    /// Whether to put Cydia on the device the next time that it starts.
    @Published var installsCydia = UserDefaults.standard.object(forKey: "installsCydia") as? Bool ?? true {
        didSet { UserDefaults.standard.set(installsCydia, forKey: "installsCydia") }
    }
    /// Whether devices with iOS 7 or later that are set up from now on start with Apple's setup assistant
    @Published var showsSetupAssistant = UserDefaults.standard.bool(forKey: "showsSetupAssistant") {
        didSet { UserDefaults.standard.set(showsSetupAssistant, forKey: "showsSetupAssistant") }
    }
    private var stateTimer: Timer?
    /// What to do when the device stops by itself
    private var stopped: (() -> Void)?
    private var downloadTask: Task<Void, Never>?

    var jitAvailable: Bool { jitStatus == QEMU_IOS_JIT_READY }

    private var storageDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEMUFiles", isDirectory: true)
    }

    private static let logName = "qemu.log"
    /// What is in there is about to be deleted. Hidden, so that it does not count as an image.
    private static let trashName = ".trash"
    /// In the NAND folder, so that it goes away together with the image.
    private static let changesName = "changes.bin"
    private let storageHeadroom = Int64(512) * 1024 * 1024

    @Published private(set) var bootAssetStatus: [(name: String, found: Bool)] = [
        ("BootROM", false), ("NOR", false), ("NAND", false)
    ]

    private struct BootAssets {
        var bootrom: URL?
        var nor: URL?
        var nand: URL?
    }

    private func refreshBootAssetStatus() {
        let roots = files
        DispatchQueue.global(qos: .userInitiated).async {
            let assets = Self.locateBootAssets(in: roots)
            DispatchQueue.main.async {
                self.bootAssetStatus = [
                    ("BootROM", assets.bootrom != nil), ("NOR", assets.nor != nil), ("NAND", assets.nand != nil)
                ]
            }
        }
    }

    /// Whether there is everything to start the device.
    var hasGuest: Bool { bootAssetStatus.allSatisfy(\.found) }

    var jitDescription: String {
        switch jitStatus {
        case QEMU_IOS_JIT_READY: return "JIT is on until you close the app"
        case QEMU_IOS_JIT_HELPER_ATTACHED: return "The debugger is there. Getting JIT ready…"
        case QEMU_IOS_JIT_HELPER_DETACHED: return "The debugger left before JIT was ready. Tap Enable again, and with StikDebug, come straight back here."
        case _ where jitEndedTheApp:
            return "Getting JIT ready closed the app the last time. With StikDebug, use the button here, so that it runs its script “universal”."
        case QEMU_IOS_JIT_REFUSED: return "iOS refused executable memory; enable JIT again"
        default:
            return isMissingStikDebug ? "StikDebug is not installed. Install it, or change to Built in in the JIT settings."
                : "Tap Enable next to JIT on the Home page"
        }
    }

    /// Looks for JIT, and keeps it: since iOS 26, it goes away with the debugger, which does not stay for as long as
    /// a download takes. So this gets the memory for the emulators right away.
    func refreshJITStatus() {
        guard !isRunning, jitStatus != QEMU_IOS_JIT_READY else { return }
        jitStatus = qemu_ios_jit_check()
        switch jitStatus {
        case QEMU_IOS_JIT_READY:
            // Before iOS 26, it needs no debugger.
            if !qemu_ios_jit_claim() { jitStatus = QEMU_IOS_JIT_REFUSED }
        case QEMU_IOS_JIT_HELPER_ATTACHED:
            debuggerSightings += 1
            // Some only come to enable JIT and leave at once. Asking one of those would end the app.
            if debuggerSightings > 4 { claimJIT() }
        default:
            debuggerSightings = 0
        }
        if jitStatus == QEMU_IOS_JIT_READY { stopWaitingForJIT() }
    }

    private func claimJIT() {
        UserDefaults.standard.set(true, forKey: Self.claimKey)
        let isReady = qemu_ios_jit_claim()
        UserDefaults.standard.removeObject(forKey: Self.claimKey)
        jitEndedTheApp = false
        debuggerSightings = 0
        jitStatus = isReady ? QEMU_IOS_JIT_READY : qemu_ios_jit_check()
    }

    /// While the app is in front
    func waitForJIT() {
        stopWaitingForJIT()
        refreshJITStatus()
        guard jitStatus != QEMU_IOS_JIT_READY else { return }
        jitTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refreshJITStatus()
        }
    }

    func stopWaitingForJIT() {
        jitTimer?.invalidate()
        jitTimer = nil
        debuggerSightings = 0
    }

    /// Asks StikDebug to attach to this running app, for those who prefer it to BuiltInJIT.
    func enableJIT() {
        // The second one is what older versions of StikDebug respond to.
        openEnableJIT(schemes: ["stikdebug", "stikjit"])
    }

    private func openEnableJIT(schemes: [String]) {
        guard let scheme = schemes.first else {
            isMissingStikDebug = true
            return
        }
        var link = URLComponents()
        link.scheme = scheme
        link.host = "enable-jit"
        link.queryItems = [
            URLQueryItem(name: "pid", value: String(ProcessInfo.processInfo.processIdentifier)),
            URLQueryItem(name: "bundle-id", value: Bundle.main.bundleIdentifier),
            URLQueryItem(name: "script-name", value: "universal.js")
        ]
        guard let url = link.url else { return }
        UIApplication.shared.open(url) { [weak self] opened in
            if !opened { self?.openEnableJIT(schemes: Array(schemes.dropFirst())) }
        }
    }

    /// The names of the archives that the engine unpacked, which it keeps at the start of the file with the changes.
    private static func installedArchives(in changes: URL) -> [String] {
        guard let file = try? FileHandle(forReadingFrom: changes) else { return [] }
        defer { try? file.close() }
        let header = (try? file.read(upToCount: 4096)) ?? Data()
        return header.dropFirst(8).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    func startBoot() {
        refreshJITStatus()
        guard !isRunning else { return }
        guard jitAvailable else {
            status = "Enable JIT first."
            return
        }
        let assets = Self.locateBootAssets(in: files)
        guard let bootrom = assets.bootrom, let nand = assets.nand, let nor = assets.nor else {
            status = "Download or import the BootROM, NOR, and NAND images first."
            return
        }

        guard let services = Bundle.main.url(forResource: "services-2", withExtension: "tar"),
              let cydia = Bundle.main.url(forResource: "cydia-3", withExtension: "tar"),
              let repair = Bundle.main.url(forResource: "cydia-repair-1", withExtension: "tar"),
              let roots = Bundle.main.url(forResource: "cacert", withExtension: "pem"),
              let support = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            status = "This build of the app is incomplete. Install it again."
            return
        }

        // The engine unpacks each of these only once. Where an earlier version of this app installed
        // Cydia, only replace Cydia itself, to keep the list of the packages that got installed since.
        let changes = nand.appendingPathComponent(Self.changesName)
        let hasOlderCydia = Self.installedArchives(in: changes).contains { ["cydia-1.tar", "cydia-2.tar"].contains($0) }
        let install = installsCydia ? "\(services.path):\((hasOlderCydia ? repair : cydia).path)" : services.path
        let arguments: [String] = [
            bootrom.path, nand.path, nor.path, changes.path,
            storageDirectory.appendingPathComponent(Self.logName).path, install, roots.path,
            // Not with the images, as it holds a private key.
            support.appendingPathComponent("authority.key").path
        ]
        let paths: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        defer { paths.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        var message = [CChar](repeating: 0, count: 512)
        guard qemu_ios_start(
            qemu_ios_paths(bootrom: paths[0], nand: paths[1], nor: paths[2], changes: paths[3], log: paths[4],
                           install: paths[5], roots: paths[6], authority: paths[7]),
            &message, message.count) == 0 else {
            status = String(cString: message)
            return
        }
        status = ""
        show(BuiltInEngine())
    }

    /// Shows the screen of an engine that has been started.
    func show(_ engine: GuestEngine, stopped: (() -> Void)? = nil) {
        isPaused = false
        self.stopped = stopped
        self.engine = engine
        // Keep the host from dimming the screen while the guest is in use.
        UIApplication.shared.isIdleTimerDisabled = true
        stateTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.checkEngineState()
        }
    }

    /// The machine can also stop by itself, for example if the guest powers off.
    private func checkEngineState() {
        guard let engine, engine.state == QEMU_IOS_STATE_FINISHED else { return }
        stateTimer?.invalidate()
        stateTimer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        self.engine = nil
        let stopped = stopped
        self.stopped = nil
        stopped?()
    }

    /// Forgets everything that the guest has saved since its NAND was imported.
    func eraseGuest() {
        guard !isRunning, let nand = Self.locateBootAssets(in: files).nand else { return }
        let changes = nand.appendingPathComponent(Self.changesName)
        do {
            if FileManager.default.fileExists(atPath: changes.path) {
                try FileManager.default.removeItem(at: changes)
            }
            status = "It is as new again."
        } catch {
            status = "Could not erase it: \(error.localizedDescription)"
        }
        refreshAvailableStorage()
    }

    /// Deletes the images, together with everything that the guest has saved.
    func deleteGuest() {
        guard !isRunning, importProgress == nil else { return }
        let assets = Self.locateBootAssets(in: files)
        do {
            try [assets.bootrom, assets.nor, assets.nand].compactMap { $0 }.forEach(moveToTrash)
            status = ""
        } catch {
            status = "Could not delete it: \(error.localizedDescription)"
        }
        reloadFiles()
        refreshBootAssetStatus()
        emptyTrash()
    }

    private func moveToTrash(_ item: URL) throws {
        let folder = storageDirectory.appendingPathComponent(Self.trashName).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
    }

    /// This can take a while, as the NAND has more than a hundred thousand files.
    private func emptyTrash() {
        let trash = storageDirectory.appendingPathComponent(Self.trashName)
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: trash)
            self.refreshAvailableStorage()
        }
    }

    func setPaused(_ paused: Bool) {
        guard let engine else { return }
        isPaused = paused
        engine.setPaused(paused)
    }

    /// iOS suspends the app in the background. Stop the guest's clock as well,
    /// or it would see time jump and run into its watchdogs on return.
    func setInBackground(_ inBackground: Bool) {
        engine?.setPaused(inBackground || isPaused)
    }

    func stopBoot() {
        stopped = nil
        engine?.requestStop()
    }

    /// Finds the images by name. NAND is recognised by its layout, a folder with
    /// one subfolder per chip (cs0…cs3), and is never searched any further since
    /// it holds more than a hundred thousand page files.
    private static func locateBootAssets(in roots: [URL]) -> BootAssets {
        let fileManager = FileManager.default
        var assets = BootAssets()
        var level = roots
        for _ in 0..<4 {
            var next: [URL] = []
            for item in level {
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: item.path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    if fileManager.fileExists(atPath: item.appendingPathComponent("cs0").path) {
                        assets.nand = assets.nand ?? item
                    } else {
                        next += (try? fileManager.contentsOfDirectory(
                            at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    }
                    continue
                }
                let name = item.lastPathComponent.lowercased()
                if ["zip", "log", "txt", "md"].contains(item.pathExtension.lowercased()) { continue }
                if name.contains("bootrom") || name.contains("s5l8720") {
                    assets.bootrom = assets.bootrom ?? item
                } else if name.contains("nor") {
                    assets.nor = assets.nor ?? item
                }
            }
            level = next
        }
        return assets
    }

    init() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        reloadFiles()
        refreshBootAssetStatus()
        emptyTrash()
    }

    func importFiles(_ sources: [URL]) {
        DispatchQueue.main.async { self.status = "Checking available storage…"; self.importProgress = 0 }
        DispatchQueue.global(qos: .utility).async {
            let fileManager = FileManager.default
            var imported: [URL] = []
            var failures: [String] = []

            for source in sources {
                DispatchQueue.main.async { self.status = "Scanning \(source.lastPathComponent)…"; self.importProgress = 0.02 }
                let hasScopedAccess = source.startAccessingSecurityScopedResource()
                defer {
                    if hasScopedAccess {
                        source.stopAccessingSecurityScopedResource()
                    }
                }

                do {
                    let sourceSize = try Self.sizeOfItem(at: source, fileManager: fileManager)
                    let freeSpace = try Self.freeSpace(at: self.storageDirectory, fileManager: fileManager)
                    let required = sourceSize + self.storageHeadroom
                    guard freeSpace >= required else {
                        let needed = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                        let available = ByteCountFormatter.string(fromByteCount: freeSpace, countStyle: .file)
                        throw StorageError.insufficientSpace(needed: needed, available: available)
                    }

                    let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    let destination = self.storageDirectory.appendingPathComponent(source.lastPathComponent, isDirectory: isDirectory)
                    guard !fileManager.fileExists(atPath: destination.path) else {
                        throw StorageError.duplicateFile(source.lastPathComponent)
                    }
                    DispatchQueue.main.async { self.status = "Copying \(source.lastPathComponent)…"; self.importProgress = 0.05 }
                    try Self.copyItemWithProgress(source: source, destination: destination, totalBytes: max(sourceSize, 1), fileManager: fileManager) { copiedBytes in
                        let fraction = min(1, Double(copiedBytes) / Double(max(sourceSize, 1)))
                        DispatchQueue.main.async { self.importProgress = 0.05 + fraction * 0.94 }
                    }
                    imported.append(destination)
                } catch {
                    failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                }
            }

            DispatchQueue.main.async {
                self.files.append(contentsOf: imported)
                self.files.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
                self.refreshBootAssetStatus()
                self.status = failures.isEmpty
                    ? "\(imported.count) item(s) copied into app storage"
                    : "\(imported.count) imported; " + failures.joined(separator: " • ")
                self.importProgress = nil
                self.refreshAvailableStorage()
            }
        }
    }

    /// Gets the images that are not here yet from the developer of the engine.
    func downloadFiles() {
        guard !isDownloading, importProgress == nil, !isRunning else { return }
        isDownloading = true
        importProgress = 0
        status = "Preparing the download…"
        // Unpacking takes a while, and locking the screen would interrupt it.
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.cancelDownload() }
        let roots = files
        let folder = storageDirectory

        downloadTask = Task.detached(priority: .userInitiated) {
            var message = "Ready to start."
            do {
                let assets = Self.locateBootAssets(in: roots)
                let missing = FirmwareFile.all.filter { file in
                    switch file.kind {
                    case .bootrom: return assets.bootrom == nil
                    case .nor: return assets.nor == nil
                    case .nand: return assets.nand == nil
                    }
                }
                var required = missing.reduce(self.storageHeadroom) { $0 + $1.size }
                if missing.contains(where: { $0.kind == .nand }) { required += FirmwareFile.unpackedNANDSize }
                let free = try Self.freeSpace(at: folder, fileManager: .default)
                guard free >= required else {
                    throw StorageError.insufficientSpace(
                        needed: ByteCountFormatter.string(fromByteCount: required, countStyle: .file),
                        available: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                }
                for file in missing {
                    try await FirmwareInstaller.install(file, in: folder) { step, fraction in
                        DispatchQueue.main.async {
                            guard self.isDownloading else { return }
                            if self.status != step { self.status = step }
                            self.importProgress = fraction
                        }
                    }
                }
            } catch {
                message = Task.isCancelled ? "The download was cancelled."
                    : "Download failed: \(error.localizedDescription)"
            }
            let result = message
            await MainActor.run {
                self.isDownloading = false
                self.downloadTask = nil
                self.importProgress = nil
                self.status = result
                UIApplication.shared.isIdleTimerDisabled = false
                self.reloadFiles()
                self.refreshBootAssetStatus()
                self.refreshAvailableStorage()
                UIApplication.shared.endBackgroundTask(background)
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func removeFile(at index: Int) {
        guard files.indices.contains(index) else { return }
        let file = files[index]
        do {
            try moveToTrash(file)
            files.remove(at: index)
            refreshBootAssetStatus()
            status = "Removed \(file.lastPathComponent)"
            emptyTrash()
        } catch {
            status = "Could not remove \(file.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func reloadFiles() {
        files = (try? FileManager.default.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.lastPathComponent != Self.logName }.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending } ?? []
    }

    func refreshAvailableStorage() {
        DispatchQueue.global(qos: .utility).async {
            let free = (try? Self.freeSpace(at: self.storageDirectory, fileManager: .default)) ?? 0
            let formatted = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            DispatchQueue.main.async { self.availableStorage = formatted }
        }
    }

    private static func copyItemWithProgress(source: URL, destination: URL, totalBytes: Int64, fileManager: FileManager, progress: (Int64) -> Void) throws {
        let sourceValues = try source.resourceValues(forKeys: [.isDirectoryKey])
        if sourceValues.isDirectory != true {
            try copyFileInChunks(source: source, destination: destination, fileManager: fileManager) { copied in
                progress(copied)
            }
            return
        }

        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let enumerator = fileManager.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            throw StorageError.cannotReadSize(source.lastPathComponent)
        }
        var copiedBytes: Int64 = 0
        for case let child as URL in enumerator {
            let relativePath = child.path.replacingOccurrences(of: source.path + "/", with: "")
            let target = destination.appendingPathComponent(relativePath)
            let values = try child.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try copyFileInChunks(source: child, destination: target, fileManager: fileManager) { fileCopied in
                    progress(copiedBytes + fileCopied)
                }
                let fileSize = (try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                copiedBytes += fileSize
                progress(copiedBytes)
            }
        }
    }

    private static func copyFileInChunks(source: URL, destination: URL, fileManager: FileManager, progress: (Int64) -> Void) throws {
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer {
            try? input.close()
            try? output.close()
        }
        var copied: Int64 = 0
        while true {
            let chunk = try input.read(upToCount: 8 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
            copied += Int64(chunk.count)
            progress(copied)
        }
    }

    private static func freeSpace(at url: URL, fileManager: FileManager) throws -> Int64 {
        let attributes = try fileManager.attributesOfFileSystem(forPath: url.path)
        return (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }

    private static func sizeOfItem(at url: URL, fileManager: FileManager) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        guard values.isDirectory == true else {
            return Int64(values.fileSize ?? 0)
        }

        var total: Int64 = 0
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw StorageError.cannotReadSize(url.lastPathComponent)
        }
        for case let child as URL in enumerator {
            let childValues = try child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if childValues.isDirectory != true {
                total += Int64(childValues.fileSize ?? 0)
            }
        }
        return total
    }

    private enum StorageError: LocalizedError {
        case insufficientSpace(needed: String, available: String)
        case duplicateFile(String)
        case cannotReadSize(String)

        var errorDescription: String? {
            switch self {
            case let .insufficientSpace(needed, available):
                return "Need at least \(needed) free, including 512 MB for what the device saves; \(available) is available."
            case let .duplicateFile(name):
                return "\(name) is already in the library."
            case let .cannotReadSize(name):
                return "Could not estimate the size of \(name)."
            }
        }
    }
}
