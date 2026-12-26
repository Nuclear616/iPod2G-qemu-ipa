import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct iPod2GQEMUApp: App {
    @StateObject private var fileStore = QEMUFileStore()
    @StateObject private var library = DeviceLibrary()

    var body: some Scene {
        WindowGroup {
            ClassicRootView()
                .environmentObject(fileStore)
                .environmentObject(library)
                .preferredColorScheme(.dark)
        }
    }
}

final class QEMUFileStore: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published var status = "Engine not connected"
    @Published var importProgress: Double? = nil
    @Published private(set) var availableStorage = "Checking…"
    /// The one that runs, if any
    @Published private(set) var engine: GuestEngine?
    var isRunning: Bool { engine != nil }
    @Published private(set) var isPaused = false
    /// QEMU can only be initialized once per process.
    @Published var needsRelaunch = false
    @Published private(set) var jitStatus = QEMU_IOS_JIT_NOT_ENABLED
    @Published private(set) var isDownloading = false
    /// Whether to put Cydia on the iPod the next time that it starts.
    @Published var installsCydia = UserDefaults.standard.object(forKey: "installsCydia") as? Bool ?? true {
        didSet { UserDefaults.standard.set(installsCydia, forKey: "installsCydia") }
    }
    private var stateTimer: Timer?
    private var downloadTask: Task<Void, Never>?

    var jitAvailable: Bool { jitStatus == QEMU_IOS_JIT_READY }

    private var storageDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEMUFiles", isDirectory: true)
    }

    private static let logName = "qemu.log"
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

    var canBoot: Bool {
        !needsRelaunch && jitAvailable && bootAssetStatus.allSatisfy(\.found)
    }

    var jitDescription: String {
        switch jitStatus {
        case QEMU_IOS_JIT_READY: return "JIT is enabled for this app"
        case QEMU_IOS_JIT_HELPER_DETACHED: return "The debugger has detached; enable JIT again"
        case QEMU_IOS_JIT_REFUSED: return "iOS refused executable memory; enable JIT again"
        default: return "Tap Enable, or use SideStore, then return here"
        }
    }

    func refreshJITStatus() {
        // Once the engine has its memory, the helper detaches; that is fine.
        guard !isRunning, !needsRelaunch else { return }
        jitStatus = qemu_ios_jit_check()
        if !jitAvailable { status = jitDescription }
    }

    /// Asks StikDebug to attach to this running app. An app cannot do that to
    /// itself, since a process stands still while a debugger attaches to it.
    func enableJIT() {
        // The second one is what older versions of StikDebug respond to.
        openEnableJIT(schemes: ["stikdebug", "stikjit"])
    }

    private func openEnableJIT(schemes: [String]) {
        guard let scheme = schemes.first else {
            status = "StikDebug is not installed. Install it, or enable JIT in SideStore."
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
        guard jitAvailable else { return }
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
        status = "The iPod is starting."
        show(BuiltInEngine())
    }

    /// Shows the screen of an engine that has been started.
    func show(_ engine: GuestEngine) {
        isPaused = false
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
        needsRelaunch = true
        status = "The device has stopped. Close and reopen the app to start one again."
    }

    /// Forgets everything that the guest has saved since its NAND was imported.
    func eraseGuest() {
        guard !isRunning, let nand = Self.locateBootAssets(in: files).nand else { return }
        let changes = nand.appendingPathComponent(Self.changesName)
        do {
            if FileManager.default.fileExists(atPath: changes.path) {
                try FileManager.default.removeItem(at: changes)
            }
            status = "The iPod is back to its imported state."
        } catch {
            status = "Could not erase the iPod: \(error.localizedDescription)"
        }
        refreshAvailableStorage()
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
        status = "Stopping the device…"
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
        refreshAvailableStorage()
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

    /// Gets the images that are not here yet from the developer of the emulated iPod.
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
            var message = "The iPod is ready to boot."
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
            try FileManager.default.removeItem(at: file)
            files.remove(at: index)
            refreshBootAssetStatus()
            status = "Removed \(file.lastPathComponent)"
            refreshAvailableStorage()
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

    private func refreshAvailableStorage() {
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
                return "Need at least \(needed) free, including 512 MB for what the iPod saves; \(available) is available."
            case let .duplicateFile(name):
                return "\(name) is already in the library."
            case let .cannotReadSize(name):
                return "Could not estimate the size of \(name)."
            }
        }
    }
}

struct ClassicRootView: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = 0
    private let pageWidth: CGFloat = 560

    var body: some View {
        Group {
            if let engine = fileStore.engine {
                EmulatorScreen(engine: engine)
            } else {
                pages
            }
        }
        .onAppear { fileStore.refreshJITStatus() }
        .onChange(of: scenePhase) { _, phase in
            fileStore.setInBackground(phase == .background)
            if phase == .active { fileStore.refreshJITStatus() }
        }
    }

    private var pages: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case 1: DevicesPage()
                case 2: QEMUFilesPage()
                case 3: QEMUSettingsPage()
                default: BootQEMUPage()
                }
            }
            .frame(maxWidth: pageWidth, maxHeight: .infinity)

            ClassicTabBar(selection: $selectedTab)
                .frame(maxWidth: pageWidth)
        }
        .frame(maxWidth: pageWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClassicBackground().ignoresSafeArea())
        .tint(Color(red: 0.16, green: 0.43, blue: 0.77))
    }
}

struct ClassicBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.84, green: 0.81, blue: 0.73)
            Canvas { context, size in
                for y in stride(from: CGFloat.zero, through: size.height, by: 4) {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(.white.opacity(0.14)), lineWidth: 0.6)
                }
                for x in stride(from: CGFloat.zero, through: size.width, by: 4) {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: .color(Color.black.opacity(0.025)), lineWidth: 0.5)
                }
            }
        }
        .ignoresSafeArea()
    }
}

struct ClassicTabBar: View {
    @Binding var selection: Int
    private let items = [
        ("Boot", "power"),
        ("Devices", "ipad.and.iphone"),
        ("Files", "folder.fill"),
        ("Settings", "gearshape.fill")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                Button {
                    selection = index
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: items[index].1)
                            .font(.system(size: 18, weight: .semibold))
                            .symbolVariant(selection == index ? .fill : .none)
                        Text(items[index].0)
                            .font(.system(size: 10, weight: selection == index ? .bold : .medium))
                    }
                    .foregroundStyle(selection == index ? Color.white : Color.white.opacity(0.62))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .background {
            LinearGradient(
                colors: [Color(red: 0.27, green: 0.29, blue: 0.32),
                         Color(red: 0.08, green: 0.09, blue: 0.11),
                         Color(red: 0.02, green: 0.025, blue: 0.035)],
                startPoint: .top, endPoint: .bottom
            )
            .overlay(alignment: .top) {
                Rectangle().fill(LinearGradient(colors: [.white.opacity(0.58), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                    .frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1)
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }
}

struct BootQEMUPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                pageHeader("iPod touch 2G", subtitle: "N72AP • 320×480 • iOS 2.1.1")

                VStack(alignment: .leading, spacing: 12) {
                    panelHeader("EMULATION STATUS", icon: "cpu.fill")
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.circle.fill").font(.system(size: 25)).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("QEMU ARM engine").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            Text("N72AP machine built in").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        Text(fileStore.needsRelaunch ? "STOPPED" : "OFFLINE")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                    HStack(spacing: 10) {
                        Image(systemName: fileStore.jitAvailable ? "checkmark.circle.fill" : "bolt.slash.circle")
                            .font(.system(size: 22)).foregroundStyle(fileStore.jitAvailable ? .green : .orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("StikJIT").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            Text(fileStore.jitDescription)
                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        if fileStore.jitAvailable {
                            Text("READY")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundStyle(.green)
                        } else {
                            Button("Enable") { fileStore.enableJIT() }
                                .font(.system(size: 12, weight: .bold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(.orange)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<fileStore.bootAssetStatus.count, id: \.self) { index in
                            let item = fileStore.bootAssetStatus[index]
                            HStack {
                                Image(systemName: item.found ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.found ? .green : .white.opacity(0.35))
                                Text(item.name).foregroundStyle(.white.opacity(0.75))
                                Spacer()
                                Text(item.found ? "READY" : "NEEDED")
                                    .foregroundStyle(item.found ? .green : .white.opacity(0.4))
                            }
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                        }
                        if !fileStore.bootAssetStatus.allSatisfy(\.found) || fileStore.isDownloading {
                            DownloadControls().padding(.vertical, 4)
                        }
                        Text("The universal JIT26 protocol prepares QEMU’s code cache as the guest starts.")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Button { fileStore.startBoot() } label: {
                        Label("Boot iPod", systemImage: "power")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                             .foregroundStyle(.white.opacity(fileStore.canBoot ? 1 : 0.42))
                            .background(LinearGradient(
                                colors: fileStore.canBoot
                                    ? [Color(red: 0.36, green: 0.67, blue: 0.94), Color(red: 0.13, green: 0.42, blue: 0.78), Color(red: 0.06, green: 0.26, blue: 0.57)]
                                    : [Color(white: 0.42), Color(white: 0.22)],
                                startPoint: .top, endPoint: .bottom
                            ))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(alignment: .top) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                                    .frame(height: 16)
                                    .padding(.horizontal, 1)
                                    .padding(.top, 1)
                            }
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.35), lineWidth: 1))
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
                    }
                    .buttonStyle(.plain).disabled(!fileStore.canBoot)
                    Text(fileStore.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(16).background(ClassicPanel())

                Text("320×480 SCREEN • CLASSIC UI")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.2).foregroundStyle(Color(red: 0.30, green: 0.24, blue: 0.17).opacity(0.72))
            }
            .padding(.horizontal, 14).padding(.bottom, 18)
        }
    }

    private func panelHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(brass)
            Text(title).font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1.6)
                .foregroundStyle(Color(red: 0.83, green: 0.76, blue: 0.59))
            Spacer()
        }
    }
}

/// Gets the files for the iPod, or shows how far that is.
struct DownloadControls: View {
    @EnvironmentObject private var fileStore: QEMUFileStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if fileStore.isDownloading {
                let progress = fileStore.importProgress ?? 0
                HStack {
                    Text(fileStore.status).lineLimit(1)
                    Spacer()
                    Text("\(Int(progress * 100))%").monospacedDigit()
                }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                ProgressView(value: progress).tint(Color(red: 0.40, green: 0.72, blue: 0.96))
                Button("Cancel") { fileStore.cancelDownload() }
                    .font(.system(size: 12, weight: .bold)).buttonStyle(.bordered).controlSize(.small)
            } else {
                Button { fileStore.downloadFiles() } label: {
                    Label("Download the files", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .disabled(fileStore.importProgress != nil)
                Text("260 MB from the qemu-ios project on GitHub. Takes up 1.1 GB. Keep the app open.")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

struct QEMUFilesPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var showingImporter = false
    @State private var showingFolderImporter = false
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("QEMU Files", subtitle: "FIRMWARE • DISKS • MACHINE IMAGES")
                VStack(alignment: .leading, spacing: 8) {
                    panelTitle("ON-DEVICE STORAGE", icon: "internaldrive.fill")
                    infoRow("Available space", fileStore.availableStorage)
                    infoRow("N72AP raw NAND", "7.9 GB • grows as it fills up")
                    Text("Imported images are copied into the app. What the iPod saves is stored next to its NAND image, which itself stays unchanged.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }.padding(16).background(ClassicPanel())
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        panelTitle("IMPORTED FILES", icon: "externaldrive.fill")
                        Spacer()
                        Text("\(fileStore.files.count)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(brass)
                    }
                    if fileStore.files.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(.white.opacity(0.3))
                            Text("Your QEMU image library is empty.")
                                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                            Text("Download the files for the iPod, or import your own.")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4)).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 22)
                    } else {
                        ForEach(Array(fileStore.files.enumerated()), id: \.offset) { index, url in
                            HStack(spacing: 10) {
                                Image(systemName: fileIcon(for: url)).font(.system(size: 21)).foregroundStyle(brass)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url.lastPathComponent).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                                    Text(url.pathExtension.isEmpty ? "FILE" : url.pathExtension.uppercased())
                                        .font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.4))
                                }
                                Spacer()
                                Button {
                                    fileStore.removeFile(at: index)
                                } label: {
                                    Image(systemName: "trash.fill").font(.system(size: 12)).foregroundStyle(.red.opacity(0.8)).padding(8)
                                }.buttonStyle(.plain)
                            }
                            if index != fileStore.files.count - 1 { Divider().overlay(.white.opacity(0.08)) }
                        }
                    }
                    if fileStore.isDownloading || !fileStore.bootAssetStatus.allSatisfy(\.found) {
                        DownloadControls()
                    }
                    if let progress = fileStore.importProgress, !fileStore.isDownloading {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("IMPORT PROGRESS").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(brass)
                                Spacer()
                                Text("\(Int(progress * 100))%").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                            }
                            ProgressView(value: progress).tint(Color(red: 0.40, green: 0.72, blue: 0.96))
                        }
                        .padding(.vertical, 5)
                    }
                    Button { showingImporter = true } label: {
                        Label("Add files to library", systemImage: "folder.badge.plus")
                            .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: [Color(red: 0.24, green: 0.48, blue: 0.72), Color(red: 0.10, green: 0.25, blue: 0.44)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.25), lineWidth: 1))
                    }.buttonStyle(.plain)
                    Button { showingFolderImporter = true } label: {
                        Label("Add NAND folder", systemImage: "folder.badge.plus")
                            .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: [Color(red: 0.42, green: 0.48, blue: 0.34), Color(red: 0.18, green: 0.29, blue: 0.17)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.25), lineWidth: 1))
                    }.buttonStyle(.plain)
                }.padding(16).background(ClassicPanel())
                VStack(alignment: .leading, spacing: 8) {
                    panelTitle("SUPPORTED PURPOSES", icon: "info.circle.fill")
                    infoRow("BootROM", "Boot-stage firmware")
                    infoRow("NOR / NAND", "Device firmware and flash images")
                    infoRow("Disk images", "Storage media for emulated system")
                    infoRow("Other files", "Imported and listed; engine support depends on format")
                }.padding(16).background(ClassicPanel())
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 16)
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.data, .item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                fileStore.importFiles(urls)
            case .failure(let error):
                fileStore.status = "Import error: \(error.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                fileStore.importFiles(urls)
            case .failure(let error):
                fileStore.status = "Folder import error: \(error.localizedDescription)"
            }
        }
    }

    private func fileIcon(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ["img", "iso", "dmg"].contains(ext) { return "opticaldisc.fill" }
        if ["bin", "rom", "ipsw"].contains(ext) { return "cpu.fill" }
        return "doc.fill"
    }

    private func infoRow(_ name: String, _ detail: String) -> some View {
        HStack {
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Text(detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
        }.padding(.vertical, 4)
    }
}

struct QEMUSettingsPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var confirmingErase = false

    private var hasNAND: Bool {
        fileStore.bootAssetStatus.contains { $0.name == "NAND" && $0.found }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("Settings", subtitle: "FOR THE IPOD ON THE BOOT PAGE")
                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("DEVICE", icon: "iphone")
                    settingsRow("Model", value: "iPod touch 2G (N72AP)")
                    settingsRow("Processor", value: "ARMv6, 128 MB of memory")
                    settingsRow("Firmware", value: "iPhone OS 2.1.1")
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("INTERNET", icon: "wifi")
                    settingsRow("Wi-Fi network", value: "QEMU")
                    Text("Choose this network in the iPod’s own Settings. It uses the connection of this device.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("JAILBREAK", icon: "shippingbox.fill")
                    Toggle(isOn: $fileStore.installsCydia) {
                        Text("Install Cydia").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    }
                    Text("Is added the next time that the iPod starts. To remove it, turn this off and erase the iPod’s changes.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("STORAGE", icon: "internaldrive.fill")
                    Text("The iPod keeps its changes between boots. Erasing them returns it to the image that you imported.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                    Button("Erase the iPod’s changes", role: .destructive) { confirmingErase = true }
                        .font(.system(size: 13, weight: .bold))
                        .buttonStyle(.bordered)
                        .disabled(!hasNAND || fileStore.isRunning)
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("CREDITS", icon: "heart.fill")
                    settingsRow("Boot page", value: "QEMU for iPod by Martijn de Vos")
                    settingsRow("Devices page", value: "Light Touch by Sam Henri Gold")
                    settingsRow("JIT", value: "StikDebug")
                    Text("Both emulators are versions of QEMU, under the GNU General Public License. The source of this app is on GitHub, in Nuclear616/iPod2G-qemu-ipa.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }.padding(16).background(ClassicPanel())
            }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
        }
        .confirmationDialog("Erase everything that the iPod has saved?", isPresented: $confirmingErase, titleVisibility: .visible) {
            Button("Erase", role: .destructive) { fileStore.eraseGuest() }
        }
    }
}

struct ClassicPanel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(
                colors: [Color(red: 0.34, green: 0.23, blue: 0.17), Color(red: 0.19, green: 0.12, blue: 0.085), Color(red: 0.27, green: 0.18, blue: 0.13)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay {
                RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0.67, green: 0.48, blue: 0.28).opacity(0.72), lineWidth: 1)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 0.6).padding(4))
            }
            .shadow(color: .black.opacity(0.24), radius: 3, y: 2)
    }
}

struct ClassicPageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 1, y: 1)
            Text(subtitle)
                .font(.system(size: 7, weight: .bold, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(.white.opacity(0.84))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background {
            LinearGradient(
                colors: [Color(red: 0.39, green: 0.68, blue: 0.91),
                         Color(red: 0.14, green: 0.42, blue: 0.75),
                         Color(red: 0.07, green: 0.27, blue: 0.57)],
                startPoint: .top, endPoint: .bottom
            )
            .overlay {
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { _ in
                        Rectangle().fill(.white.opacity(0.05)).frame(height: 0.5)
                    }
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.7)).frame(height: 0.8) }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.4)).frame(height: 1) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black.opacity(0.28), lineWidth: 1))
        .shadow(color: .black.opacity(0.2), radius: 2, y: 2)
    }
}

extension View {
    func pageHeader(_ title: String, subtitle: String) -> some View {
        ClassicPageHeader(title: title, subtitle: subtitle).padding(.bottom, 4)
    }

    func panelTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Color(red: 0.77, green: 0.65, blue: 0.39))
            Text(title).font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1.6)
                .foregroundStyle(Color(red: 0.83, green: 0.76, blue: 0.59))
            Spacer()
        }
    }

    func settingsRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Text(value).font(.system(size: 11)).foregroundStyle(.white.opacity(0.48)).multilineTextAlignment(.trailing)
        }
    }
}
