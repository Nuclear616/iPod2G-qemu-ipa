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
    @Published var files: [URL] = []
    @Published var status = "Engine not connected"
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
                            Text("iOS engine bridge and display wiring pending").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        Text("OFFLINE")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.orange.opacity(0.12), in: Capsule())
                    }
                    Button {} label: {
                        Label("Boot iPod", systemImage: "power")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .foregroundStyle(.white.opacity(0.4))
                            .background(LinearGradient(colors: [Color(white: 0.28), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain).disabled(true)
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
    @State private var showingFolderImporter = false
    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("QEMU Files", subtitle: "FIRMWARE • DISKS • MACHINE IMAGES")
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
                                    fileStore.files.remove(at: index)
                                    fileStore.status = "Removed \(url.lastPathComponent)"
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
                    Button { showingFolderImporter = true } label: {
                        Label("Add NAND folder", systemImage: "folder.fill")
                            .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: [Color(red: 0.34, green: 0.38, blue: 0.22), Color(red: 0.16, green: 0.22, blue: 0.12)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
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
                fileStore.files.append(contentsOf: urls)
                fileStore.status = "\(fileStore.files.count) file(s) imported"
            case .failure(let error):
                fileStore.status = "Import error: \(error.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let sourceFolder = urls.first else { return }
                let didAccess = sourceFolder.startAccessingSecurityScopedResource()
                defer { if didAccess { sourceFolder.stopAccessingSecurityScopedResource() } }

                do {
                    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let importsFolder = documents.appendingPathComponent("Imported NAND Folders", isDirectory: true)
                    try FileManager.default.createDirectory(at: importsFolder, withIntermediateDirectories: true)
                    let destination = importsFolder.appendingPathComponent("\(sourceFolder.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.copyItem(at: sourceFolder, to: destination)
                    fileStore.files.append(destination)
                    fileStore.status = "Folder imported: \(sourceFolder.lastPathComponent)"
                } catch {
                    fileStore.status = "Folder import error: \(error.localizedDescription)"
                }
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
