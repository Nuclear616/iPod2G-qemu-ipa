import SwiftUI
import UniformTypeIdentifiers

@main
struct iPod2GQEMUApp: App {
    @StateObject private var fileStore = QEMUFileStore()

    var body: some Scene {
        WindowGroup {
            ClassicRootView()
                .environmentObject(fileStore)
                .preferredColorScheme(.dark)
        }
    }
}

final class QEMUFileStore: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published var status = "Engine not connected"
    @Published private(set) var availableStorage = "Checking…"
    @Published private(set) var isRunning = false
    @Published private(set) var jitAvailable = false

    private var storageDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEMUFiles", isDirectory: true)
    }

    private let rawNANDCapacity = Int64(8) * 1024 * 1024 * 1024
    private let storageHeadroom = Int64(512) * 1024 * 1024

    var bootAssetStatus: [(name: String, found: Bool)] {
        [
            ("BootROM", locateAsset(["bootrom", "s5l8720"]) != nil),
            ("NOR", locateAsset(["nor", "n72apnor"]) != nil),
            ("NAND", locateAsset(["nand", "n72apnand"]) != nil)
        ]
    }

    var canBoot: Bool {
        qemu_ios_runtime_available() && jitAvailable && bootAssetStatus.allSatisfy(\.found)
    }

    func refreshJITStatus() {
        jitAvailable = qemu_ios_jit_available()
        if !jitAvailable && !isRunning && qemu_ios_runtime_available() {
            status = "Enable JIT for iPod2GQEMU in SideStore, then return here."
        }
    }

    func startBoot() {
        refreshJITStatus()
        guard jitAvailable else {
            status = "Enable JIT for iPod2GQEMU in SideStore, then return here."
            return
        }
        guard let bootrom = locateAsset(["bootrom", "s5l8720"]),
              let nand = locateAsset(["nand", "n72apnand"]),
              let nor = locateAsset(["nor", "n72apnor"]) else {
            status = "Import the matching BootROM, NOR, and NAND images first."
            return
        }

        var errorBuffer = [CChar](repeating: 0, count: 512)
        let result = bootrom.path.withCString { bootromPath in
            nand.path.withCString { nandPath in
                nor.path.withCString { norPath in
                    errorBuffer.withUnsafeMutableBufferPointer { buffer in
                        qemu_ios_start(bootromPath, nandPath, norPath, buffer.baseAddress, UInt(buffer.count))
                    }
                }
            }
        }
        status = String(cString: errorBuffer)
        if result == 0 { isRunning = true }
    }

    func stopBoot() {
        DispatchQueue.global(qos: .userInitiated).async {
            var errorBuffer = [CChar](repeating: 0, count: 512)
            let result = errorBuffer.withUnsafeMutableBufferPointer { buffer in
                qemu_ios_stop(buffer.baseAddress, UInt(buffer.count))
            }
            let message = String(cString: errorBuffer)
            DispatchQueue.main.async {
                self.status = result == 0 ? message : "Stop failed: \(message)"
                self.isRunning = false
            }
        }
    }

    private func locateAsset(_ hints: [String]) -> URL? {
        for root in files {
            var candidates = [root]
            if let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                candidates.append(contentsOf: enumerator.compactMap { $0 as? URL })
            }
            for candidate in candidates {
                let normalizedName = candidate.lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber }
                if hints.contains(where: { hint in
                    let normalizedHint = hint.filter { $0.isLetter || $0.isNumber }
                    return normalizedName == normalizedHint || normalizedName.contains(normalizedHint)
                }) {
                    return candidate
                }
            }
        }
        return nil
    }

    init() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        reloadFiles()
        refreshAvailableStorage()
    }

    func importFiles(_ sources: [URL]) {
        DispatchQueue.main.async { self.status = "Checking available storage…" }
        DispatchQueue.global(qos: .userInitiated).async {
            let fileManager = FileManager.default
            var imported: [URL] = []
            var failures: [String] = []

            for source in sources {
                let hasScopedAccess = source.startAccessingSecurityScopedResource()
                defer {
                    if hasScopedAccess {
                        source.stopAccessingSecurityScopedResource()
                    }
                }

                do {
                    let sourceSize = try Self.sizeOfItem(at: source, fileManager: fileManager)
                    let freeSpace = try Self.freeSpace(at: self.storageDirectory, fileManager: fileManager)
                    let required = sourceSize + self.rawNANDCapacity + self.storageHeadroom
                    guard freeSpace >= required else {
                        let needed = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                        let available = ByteCountFormatter.string(fromByteCount: freeSpace, countStyle: .file)
                        throw StorageError.insufficientSpace(needed: needed, available: available)
                    }

                    let destination = self.storageDirectory.appendingPathComponent(source.lastPathComponent, isDirectory: false)
                    guard !fileManager.fileExists(atPath: destination.path) else {
                        throw StorageError.duplicateFile(source.lastPathComponent)
                    }
                    try fileManager.copyItem(at: source, to: destination)
                    imported.append(destination)
                } catch {
                    failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                }
            }

            DispatchQueue.main.async {
                self.files.append(contentsOf: imported)
                self.files.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
                self.status = failures.isEmpty
                    ? "\(imported.count) file(s) copied into app storage"
                    : "\(imported.count) imported; " + failures.joined(separator: " • ")
                self.refreshAvailableStorage()
            }
        }
    }

    func removeFile(at index: Int) {
        guard files.indices.contains(index) else { return }
        let file = files[index]
        do {
            try FileManager.default.removeItem(at: file)
            files.remove(at: index)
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
        ))?.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending } ?? []
    }

    private func refreshAvailableStorage() {
        DispatchQueue.global(qos: .utility).async {
            let free = (try? Self.freeSpace(at: self.storageDirectory, fileManager: .default)) ?? 0
            let formatted = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            DispatchQueue.main.async { self.availableStorage = formatted }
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
                return "Need at least \(needed) free, including 8 GB for NAND growth and 512 MB headroom; \(available) is available."
            case let .duplicateFile(name):
                return "\(name) is already in the library."
            case let .cannotReadSize(name):
                return "Could not estimate the size of \(name)."
            }
        }
    }
}

struct ClassicRootView: View {
    @State private var selectedTab = 0
    private let pageWidth: CGFloat = 460

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case 1: QEMUFilesPage()
                case 2: QEMUSettingsPage()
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
    @Environment(\.scenePhase) private var scenePhase
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "apple.logo")
                            .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.58)], startPoint: .top, endPoint: .bottom))
                        Text("iPod touch 2G")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.8), radius: 2, y: 2)
                    }
                    Text("N72AP • 320×480 • iOS 2.1.1")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(Color(red: 0.20, green: 0.24, blue: 0.29))
                }
                .padding(.top, 12)

                devicePreview

                VStack(alignment: .leading, spacing: 12) {
                    panelHeader("EMULATION STATUS", icon: "cpu.fill")
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.circle.fill").font(.system(size: 25)).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("QEMU ARM engine").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            Text(qemu_ios_runtime_available() ? "N72AP runtime linked" : "QEMU runtime archive is not linked").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        Text(fileStore.isRunning ? "RUNNING" : "OFFLINE")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundStyle(fileStore.isRunning ? .green : .orange)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background((fileStore.isRunning ? Color.green : Color.orange).opacity(0.12), in: Capsule())
                    }
                    HStack(spacing: 10) {
                        Image(systemName: fileStore.jitAvailable ? "checkmark.circle.fill" : "bolt.slash.circle")
                            .font(.system(size: 22)).foregroundStyle(fileStore.jitAvailable ? .green : .orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("StikJIT").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            Text(fileStore.jitAvailable ? "SideStore debugger and JIT mapping detected" : "Enable JIT for this app in SideStore")
                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        Text(fileStore.jitAvailable ? "READY" : "NEEDED")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundStyle(fileStore.jitAvailable ? .green : .orange)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<fileStore.bootAssetStatus.count, id: \.self) { index in
                            let item = fileStore.bootAssetStatus[index]
                            HStack {
                                Image(systemName: item.found ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.found ? .green : .white.opacity(0.35))
                                Text(item.name).foregroundStyle(.white.opacity(0.75))
                                Spacer()
                                Text(item.found ? "IMPORTED" : "NEEDED")
                                    .foregroundStyle(item.found ? .green : .white.opacity(0.4))
                            }
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                        }
                        Text("For iOS 27, enable this app’s JIT in your SideStore fork, then return here. QEMU uses StikJIT to prepare its translated code.")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Button {
                        if fileStore.isRunning { fileStore.stopBoot() }
                        else { fileStore.startBoot() }
                    } label: {
                        Label(fileStore.isRunning ? "Stop iPod" : "Boot iPod", systemImage: fileStore.isRunning ? "stop.fill" : "power")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                             .foregroundStyle(.white.opacity(fileStore.canBoot || fileStore.isRunning ? 1 : 0.42))
                            .background(LinearGradient(
                                colors: fileStore.canBoot || fileStore.isRunning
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
                    .buttonStyle(.plain).disabled(!fileStore.canBoot && !fileStore.isRunning)
                    Text(fileStore.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(16).background(ClassicPanel())

                Text("320×480 SCREEN • CLASSIC UI")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.2).foregroundStyle(Color(red: 0.30, green: 0.24, blue: 0.17).opacity(0.72))
            }
            .padding(.horizontal, 14).padding(.bottom, 18)
        }
        .onAppear { fileStore.refreshJITStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { fileStore.refreshJITStatus() }
        }
    }

    private var devicePreview: some View {
        GeometryReader { geometry in
            let deviceWidth = min(geometry.size.width - 20, 260)
            let screenWidth = deviceWidth * 0.77
            let screenHeight = screenWidth * 1.5

            ZStack {
                RoundedRectangle(cornerRadius: 37)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.91), Color(white: 0.48), Color(white: 0.82), Color(white: 0.32)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .shadow(color: .black.opacity(0.42), radius: 12, y: 8)
                RoundedRectangle(cornerRadius: 34)
                    .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.025), Color(white: 0.13)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .padding(3)
                VStack(spacing: 9) {
                    Capsule()
                        .fill(LinearGradient(colors: [Color.black, Color(white: 0.32), Color.black], startPoint: .top, endPoint: .bottom))
                        .frame(width: 43, height: 5)
                    Circle()
                        .fill(Color(red: 0.025, green: 0.08, blue: 0.14))
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(.white.opacity(0.2), lineWidth: 0.6))
                    springboardScreen
                        .frame(width: screenWidth, height: screenHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.7), lineWidth: 1))
                        .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [Color(white: 0.64), Color(white: 0.12), Color(white: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 54, height: 54)
                            .shadow(color: .black.opacity(0.7), radius: 3, y: 2)
                        Circle().stroke(.white.opacity(0.28), lineWidth: 1).frame(width: 47, height: 47)
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(.white.opacity(0.7), lineWidth: 2)
                            .frame(width: 14, height: 14)
                            .shadow(color: .black.opacity(0.45), radius: 1, y: 1)
                    }
                }
                .padding(.vertical, 12)
            }
            .frame(width: deviceWidth, height: deviceWidth * 1.58)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 415)
    }

    private var springboardScreen: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text("9:41").font(.system(size: 8, weight: .bold))
                    Spacer()
                    Image(systemName: "wifi").font(.system(size: 8, weight: .bold))
                    Image(systemName: "battery.100").font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(height: 17)
                .background(Color.black.opacity(0.18))

                Text("iPod").font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 7) {
                    tile("Messages", "message.fill", [.green, Color(red: 0.05, green: 0.48, blue: 0.12)])
                    tile("Calendar", "calendar", [.white, Color(red: 0.77, green: 0.14, blue: 0.12)])
                    tile("Photos", "sun.max.fill", [.yellow, .orange])
                    tile("YouTube", "play.rectangle.fill", [.red, Color(red: 0.48, green: 0.04, blue: 0.04)])
                    tile("Stocks", "chart.xyaxis.line", [.blue, .black])
                    tile("Maps", "map.fill", [.green, .blue])
                    tile("Weather", "sun.max.fill", [.cyan, .blue])
                    tile("Clock", "clock.fill", [.white, Color(white: 0.72)])
                }
                .padding(.horizontal, 8)
                .padding(.top, 9)

                Spacer(minLength: 2)

                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle().fill(index == 0 ? .white : .white.opacity(0.46)).frame(width: 3, height: 3)
                    }
                }
                .padding(.bottom, 5)

                HStack(spacing: 7) {
                    tile("Safari", "safari.fill", [.cyan, .blue])
                    tile("Mail", "envelope.fill", [.blue, Color(red: 0.03, green: 0.2, blue: 0.55)])
                    tile("Music", "music.note", [.pink, .red])
                    tile("Videos", "play.fill", [.indigo, .purple])
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(LinearGradient(colors: [.white.opacity(0.36), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom))
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(LinearGradient(
                colors: [Color(red: 0.12, green: 0.35, blue: 0.64), Color(red: 0.27, green: 0.60, blue: 0.79), Color(red: 0.06, green: 0.17, blue: 0.38)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
        }
    }

    private func tile(_ title: String, _ icon: String, _ colors: [Color]) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 31, height: 31)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 7))
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 7).fill(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)).frame(height: 13)
                }
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.62), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.48), radius: 2, y: 2)
            Text(title).font(.system(size: 6, weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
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

struct QEMUFilesPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var showingImporter = false
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("QEMU Files", subtitle: "FIRMWARE • DISKS • MACHINE IMAGES")
                VStack(alignment: .leading, spacing: 8) {
                    panelTitle("ON-DEVICE STORAGE", icon: "internaldrive.fill")
                    infoRow("Available space", fileStore.availableStorage)
                    infoRow("N72AP raw NAND", "8 GiB • about 7 GB usable")
                    Text("Imported images are copied into the app. Keep at least 8 GB free for NAND writes.")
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
                            Text("Import firmware, NAND/NOR, BootROM, or disk files here.")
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
                    Button { showingImporter = true } label: {
                        Label("Add files to library", systemImage: "folder.badge.plus")
                            .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: [Color(red: 0.24, green: 0.48, blue: 0.72), Color(red: 0.10, green: 0.25, blue: 0.44)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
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
    @State private var firmwareVersion = "iPhone OS 2.1.1"
    @State private var displayScale = 2.0
    @State private var audioEnabled = true
    @State private var bootFromDisk = false
    @State private var showAdvanced = false
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("Settings", subtitle: "EMULATOR CONFIGURATION")
                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("DEVICE PROFILE", icon: "iphone")
                    settingsRow("Target device", value: "iPod touch 2G (N72AP)")
                    settingsRow("CPU architecture", value: "ARMv6")
                    settingsRow("Machine", value: "iPod touch 2G")
                    Divider().overlay(.white.opacity(0.1))
                    Text("Firmware preset").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    Picker("Firmware preset", selection: $firmwareVersion) {
                        Text("iPhone OS 2.1.1").tag("iPhone OS 2.1.1")
                        Text("iPhone OS 3.1.3").tag("iPhone OS 3.1.3")
                        Text("Custom image").tag("Custom image")
                    }.pickerStyle(.menu).tint(brass)
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("DISPLAY & AUDIO", icon: "display")
                    HStack {
                        Text("Display scale").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        Spacer()
                        Text(String(format: "%.1fx", displayScale)).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(brass)
                    }
                    Slider(value: $displayScale, in: 1...4, step: 0.5).tint(brass)
                    Toggle("Enable audio", isOn: $audioEnabled).tint(brass).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("BOOT OPTIONS", icon: "power")
                    Toggle("Prefer disk boot", isOn: $bootFromDisk).tint(brass).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    Toggle("Show advanced options", isOn: $showAdvanced).tint(brass).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    if showAdvanced {
                        Divider().overlay(.white.opacity(0.1))
                        settingsRow("CPU model", value: "ARM1176JZF-S (planned)")
                        settingsRow("Acceleration", value: "Software emulation")
                        Text("These are configuration UI placeholders until the iOS QEMU backend is connected.")
                            .font(.system(size: 10)).foregroundStyle(.orange.opacity(0.8))
                    }
                }.padding(16).background(ClassicPanel())

                Text("SETTINGS PREVIEW • VALUES NOT YET APPLIED TO QEMU")
                    .font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1)
                    .foregroundStyle(.white.opacity(0.35))
            }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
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
