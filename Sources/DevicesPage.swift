import SwiftUI

/// A device in SupportedDevices.json, which guest/make-device-list.py makes from Light Touch's catalog.
struct SupportedDevice: Decodable, Identifiable {
    struct Version: Decodable {
        enum Status: String, Decodable {
            /// Light Touch's emulator runs it.
            case runs
            /// It is in the catalog, but nobody tried it.
            case untested
            /// The emulator cannot run it yet.
            case planned
        }

        /// How the app gets the firmware file
        enum Setup: String, Decodable {
            /// Apple offers it for download.
            case download
            /// Apple does not, so the user needs to have it.
            case file
        }

        let version: String
        let build: String
        let status: Status
        let prerelease: String?
        /// The name of the device with this version in the catalog. Without one, the app cannot set it up.
        let id: String?
        let setup: Setup?
        /// Of the firmware file
        let size: Int64?
        /// Whether it was tried with this app's engine
        let tried: Bool?

        var listID: String { build + (prerelease ?? "") }

        /// Apple changed the name with version 4.
        var name: String {
            let system = version.compare("4.0", options: .numeric) == .orderedAscending ? "iPhone OS" : "iOS"
            return "\(system) \(version)" + (prerelease.map { " \($0)" } ?? "")
        }
    }

    let board: String
    let name: String
    let versions: [Version]

    var id: String { board }

    static let all: [SupportedDevice] = {
        guard let url = Bundle.main.url(forResource: "SupportedDevices", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SupportedDevice].self, from: data)) ?? []
    }()

    /// Whether it is the one on the first page, which runs in the other engine.
    func isBuiltIn(_ version: Version) -> Bool {
        board == "n72ap" && version.build == "5F138"
    }
}

/// All devices and versions, to set them up and to start them.
struct DevicesPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @State private var expanded: Set<String> = ["n72ap"]
    @State private var showsAll = false
    /// The version that the user is choosing the firmware file for
    @State private var choosing: SupportedDevice.Version?
    @State private var isChoosing = false
    @State private var deleting: SupportedDevice.Version?
    @State private var isDeleting = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("Devices", subtitle: "MODELS AND IOS VERSIONS")
                VStack(alignment: .leading, spacing: 11) {
                    panelTitle("HOW IT WORKS", icon: "checklist")
                    step(1, "Tap a model to see its iOS versions.")
                    step(2, "“Get” downloads a version from Apple and sets it up. That takes a few minutes, so keep the app open. “Open” asks for the firmware file, as Apple does not offer that version.")
                    step(3, "Enable JIT, then tap “Start”. For another version, close and reopen the app first.")
                    legend(.tried, "Started in tests of this app’s emulator.")
                    legend(.new, "Runs in Light Touch, but was not tried here.")
                    if showsAll {
                        legend(.untested, "Listed by Light Touch, but nobody tried it.")
                        legend(.planned, "Does not run in Light Touch yet either.")
                    }
                    if !fileStore.jitAvailable {
                        Label(fileStore.jitDescription, systemImage: "bolt.slash.circle")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                    }
                    Toggle(isOn: $showsAll) {
                        Text("Show betas and untested versions")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    }
                }.padding(16).background(ClassicPanel())

                ForEach(SupportedDevice.all) { device in
                    panel(for: device)
                }

                Text("Devices, emulator and setup by Light Touch, from Sam Henri Gold")
                    .font(.system(size: 10)).foregroundStyle(Color(red: 0.30, green: 0.24, blue: 0.17).opacity(0.72))
            }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { result in
            if let choosing, case let .success(file) = result {
                library.setUp(choosing, from: file, store: fileStore)
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "the device")?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let id = deleting?.id { library.delete(id) } }
            Button("Only erase what it saved", role: .destructive) { if let id = deleting?.id { library.erase(id) } }
        }
    }

    private enum Badge {
        case tried, new, untested, planned

        var title: String {
            switch self {
            case .tried: "TRIED"
            case .new: "NEW"
            case .untested: "UNTESTED"
            case .planned: "PLANNED"
            }
        }

        var color: Color {
            switch self {
            case .tried: .green
            case .new: .orange
            case .untested, .planned: .white.opacity(0.45)
            }
        }
    }

    private func badge(for version: SupportedDevice.Version, of device: SupportedDevice) -> Badge {
        if version.tried == true || device.isBuiltIn(version) { return .tried }
        switch version.status {
        case .runs: return .new
        case .untested: return .untested
        case .planned: return .planned
        }
    }

    private func versions(of device: SupportedDevice) -> [SupportedDevice.Version] {
        device.versions.filter { version in
            showsAll || (version.status == .runs && version.prerelease == nil)
                || version.id.map(library.installed.contains) ?? false
        }
    }

    private func panel(for device: SupportedDevice) -> some View {
        let versions = versions(of: device)
        let isExpanded = expanded.contains(device.id)
        return VStack(alignment: .leading, spacing: 11) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded { expanded.remove(device.id) } else { expanded.insert(device.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: device.board == "k48ap" ? "ipad" : "iphone")
                        .font(.system(size: 20)).foregroundStyle(Color(red: 0.77, green: 0.65, blue: 0.39))
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        Text(DeviceLibrary.canRun(board: device.board) ? summary(of: versions) : "Only runs on an iPad")
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the versions" : "Shows the versions")

            if isExpanded {
                LazyVStack(spacing: 12) {
                    ForEach(versions, id: \.listID) { version in
                        row(for: version, of: device)
                    }
                }
            }
        }.padding(16).background(ClassicPanel())
    }

    private func row(for version: SupportedDevice.Version, of device: SupportedDevice) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(version.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    HStack(spacing: 6) {
                        label(badge(for: version, of: device))
                        Text(details(of: version)).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                Spacer()
                action(for: version, of: device)
            }
            if let job = library.job, job.id == version.id {
                HStack(spacing: 10) {
                    ProgressView(value: job.fraction).tint(.orange)
                    Text("\(Int(job.fraction * 100))%").font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Text(job.step).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
            } else if let message = library.message, message.id == version.id {
                Text(message.text).font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func action(for version: SupportedDevice.Version, of device: SupportedDevice) -> some View {
        if let id = version.id, let setup = version.setup {
            let canRun = DeviceLibrary.canRun(board: device.board)
            if library.job?.id == id {
                button("Cancel", color: .gray) { library.cancel() }
            } else if library.installed.contains(id) {
                Button { deleting = version; isDeleting = true } label: {
                    Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Delete or erase \(version.name)")
                .disabled(library.job != nil)
                button("Start", color: .green) { library.start(id, board: device.board, store: fileStore) }
                    .disabled(library.job != nil || !canRun)
            } else if canRun {
                button(setup == .download ? "Get" : "Open", color: .blue) {
                    if setup == .download {
                        library.setUp(version, from: nil, store: fileStore)
                    } else {
                        choosing = version
                        isChoosing = true
                    }
                }
                .disabled(library.job != nil)
            }
        } else if device.isBuiltIn(version) {
            Text("On the Boot page").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
        } else if version.status != .planned {
            Text("Not in this app yet").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
        }
    }

    private func button(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .bold))
            .buttonStyle(.borderedProminent).controlSize(.small).tint(color)
    }

    private func details(of version: SupportedDevice.Version) -> String {
        guard let size = version.size else { return version.build }
        return "\(version.build) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    private func summary(of versions: [SupportedDevice.Version]) -> String {
        guard let first = versions.first, let last = versions.last else { return "No versions" }
        return versions.count == 1 ? first.name : "\(versions.count) versions, \(first.version) to \(last.version)"
    }

    private func label(_ badge: Badge) -> some View {
        Text(badge.title).font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundStyle(badge.color)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundStyle(.orange)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func legend(_ badge: Badge, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(badge).frame(width: 62, alignment: .leading)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
        }
    }
}
