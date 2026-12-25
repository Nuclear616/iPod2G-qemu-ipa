import SwiftUI

/// A device in SupportedDevices.json, which guest/make-device-list.py makes from Light Touch's catalog.
struct SupportedDevice: Decodable, Identifiable {
    struct Version: Decodable, Identifiable {
        enum Status: String, Decodable {
            /// Light Touch's emulator runs it.
            case runs
            /// It is in the catalog, but nobody tried it.
            case untested
            /// The emulator cannot run it yet.
            case planned
        }

        let version: String
        let build: String
        let status: Status
        let prerelease: String?

        var id: String { build + (prerelease ?? "") }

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

    /// Whether the engine in this app can start it.
    func isReady(_ version: Version) -> Bool {
        board == "n72ap" && version.build == "5F138"
    }
}

/// All devices and versions, and which of them this app can start.
struct DevicesPage: View {
    @State private var expanded: Set<String> = ["n72ap"]
    @State private var showsAll = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("Devices", subtitle: "MODELS AND IOS VERSIONS")
                VStack(alignment: .leading, spacing: 11) {
                    panelTitle("WHAT RUNS", icon: "checklist")
                    legend(.ready, "Starts in this app now.")
                    legend(.soon, "Runs in Light Touch’s emulator, which this app is moving to.")
                    if showsAll {
                        legend(.untested, "Listed by Light Touch, but not tried.")
                        legend(.planned, "Does not run in Light Touch yet either.")
                    }
                    Toggle(isOn: $showsAll) {
                        Text("Show betas and untested versions")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    }
                }.padding(16).background(ClassicPanel())

                ForEach(SupportedDevice.all) { device in
                    panel(for: device)
                }

                Text("Device list from Light Touch by Sam Henri Gold")
                    .font(.system(size: 10)).foregroundStyle(Color(red: 0.30, green: 0.24, blue: 0.17).opacity(0.72))
            }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 24)
        }
    }

    private enum Badge {
        case ready, soon, untested, planned

        var title: String {
            switch self {
            case .ready: "READY"
            case .soon: "COMING"
            case .untested: "UNTESTED"
            case .planned: "PLANNED"
            }
        }

        var color: Color {
            switch self {
            case .ready: .green
            case .soon: .orange
            case .untested, .planned: .white.opacity(0.45)
            }
        }
    }

    private func badge(for version: SupportedDevice.Version, of device: SupportedDevice) -> Badge {
        if device.isReady(version) { return .ready }
        switch version.status {
        case .runs: return .soon
        case .untested: return .untested
        case .planned: return .planned
        }
    }

    private func versions(of device: SupportedDevice) -> [SupportedDevice.Version] {
        showsAll ? device.versions : device.versions.filter { $0.status == .runs && $0.prerelease == nil }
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
                        Text(summary(of: versions)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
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
                LazyVStack(spacing: 9) {
                    ForEach(versions) { version in
                        HStack {
                            Text(version.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            Text(version.build).font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.4))
                            Spacer()
                            label(badge(for: version, of: device))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }.padding(16).background(ClassicPanel())
    }

    private func summary(of versions: [SupportedDevice.Version]) -> String {
        guard let first = versions.first, let last = versions.last else { return "No versions" }
        return versions.count == 1 ? first.name : "\(versions.count) versions, \(first.version) to \(last.version)"
    }

    private func label(_ badge: Badge) -> some View {
        Text(badge.title).font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundStyle(badge.color)
    }

    private func legend(_ badge: Badge, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(badge).frame(width: 62, alignment: .leading)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
        }
    }
}
