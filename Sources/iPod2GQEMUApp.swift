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
        qemu_ios_runtime_available() && bootAssetStatus.allSatisfy(\.found)
    }

    func startBoot() {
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

    var body: some View {
        ZStack {
            ClassicBackground()
            TabView(selection: $selectedTab) {
                BootQEMUPage()
                    .tabItem { Label("Boot QEMU", systemImage: "power") }
                    .tag(0)
                QEMUFilesPage()
                    .tabItem { Label("QEMU Files", systemImage: "folder.fill") }
                    .tag(1)
                QEMUSettingsPage()
                    .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                    .tag(2)
            }
            .tint(Color(red: 0.83, green: 0.72, blue: 0.48))
        }
    }
}

struct ClassicBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.19, green: 0.20, blue: 0.22),
                     Color(red: 0.07, green: 0.08, blue: 0.09),
                     Color(red: 0.13, green: 0.14, blue: 0.15)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

struct BootQEMUPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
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
                    Text("N72AP • ARMv6 • CLASSIC MODE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(brass)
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
                        Text("Image names are detected in app storage; the engine bridge is still required to start a real boot.")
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
                            .foregroundStyle(.white.opacity(0.4))
                            .background(LinearGradient(colors: [Color(white: 0.28), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain).disabled(!fileStore.canBoot && !fileStore.isRunning)
                    Text(fileStore.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(16).background(ClassicPanel())

                Text("SKEUOMORPHIC UI • PREVIEW BUILD")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.2).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 18).padding(.bottom, 24)
        }
    }

    private var devicePreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 38)
                .fill(LinearGradient(colors: [Color(white: 0.72), Color(white: 0.22), Color(white: 0.62)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.75), radius: 14, y: 10)
            RoundedRectangle(cornerRadius: 35)
                .fill(LinearGradient(colors: [Color(white: 0.12), Color(white: 0.025), Color(white: 0.16)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(3)
            VStack(spacing: 12) {
                Capsule()
                    .fill(LinearGradient(colors: [Color(white: 0.04), Color(white: 0.32), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 48, height: 5).padding(.top, 18)
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.28, blue: 0.56), Color(red: 0.18, green: 0.53, blue: 0.77), Color(red: 0.04, green: 0.16, blue: 0.38)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    VStack(spacing: 13) {
                        HStack {
                            Text("iPod").font(.system(size: 12, weight: .bold))
                            Spacer(); Image(systemName: "wifi"); Image(systemName: "battery.100")
                        }.foregroundStyle(.white).padding(.horizontal, 10).padding(.top, 8)
                        Text("Welcome").font(.system(size: 22, weight: .light, design: .rounded)).foregroundStyle(.white)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                            tile("Music", "music.note", [.pink, .red])
                            tile("Photos", "photo", [.yellow, .orange])
                            tile("Safari", "safari", [.cyan, .blue])
                            tile("Videos", "play.rectangle.fill", [.indigo, .purple])
                            tile("Settings", "gearshape.fill", [Color(white: 0.65), Color(white: 0.28)])
                            tile("Notes", "note.text", [.yellow, .orange])
                            tile("Clock", "clock.fill", [.white, Color(white: 0.7)])
                            tile("More", "ellipsis", [.gray, Color(white: 0.25)])
                        }.padding(.horizontal, 14)
                        Spacer(minLength: 0)
                        HStack(spacing: 5) {
                            ForEach(0..<4, id: \.self) { i in
                                Circle().fill(i == 0 ? .white : .white.opacity(0.35)).frame(width: 4, height: 4)
                            }
                        }.padding(.bottom, 9)
                    }
                }
                .frame(height: 260)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.4), lineWidth: 1))
                .shadow(color: .black.opacity(0.6), radius: 4, y: 3).padding(.horizontal, 18)
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(white: 0.48), Color(white: 0.08), Color(white: 0.34)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 66, height: 66).shadow(color: .black.opacity(0.7), radius: 4, y: 3)
                    Circle().stroke(.white.opacity(0.2), lineWidth: 1).frame(width: 58, height: 58)
                    RoundedRectangle(cornerRadius: 5).stroke(.white.opacity(0.55), lineWidth: 2).frame(width: 16, height: 16)
                }.padding(.bottom, 16)
            }
        }
        .frame(maxWidth: 290).frame(height: 390).frame(maxWidth: .infinity)
    }

    private func tile(_ title: String, _ icon: String, _ colors: [Color]) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 39, height: 39)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 2, y: 2)
            Text(title).font(.system(size: 7, weight: .medium)).foregroundStyle(.white)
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
            }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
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
        RoundedRectangle(cornerRadius: 14)
            .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.105)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 6, y: 4)
    }
}

struct ClassicPageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 2, y: 2)
            Text(subtitle).font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Color(red: 0.78, green: 0.69, blue: 0.48))
        }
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
