import SwiftUI

/// All iOS versions that there are, sorted by version or by device
struct VersionsPage: View {
    private enum Order: String { case version, device }

    private struct Group: Identifiable {
        let id: String
        let title: String
        let icon: String
        let releases: [Release]
    }

    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @AppStorage("order") private var order = Order.version
    @AppStorage("showsAllVersions") private var showsAll = false
    /// Also a launch argument, for test/ui
    @State private var expanded = Set([UserDefaults.standard.string(forKey: "expanded")].compactMap { $0 })

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                pageHeader("iOS Versions", subtitle: "GET THEM AND START THEM")
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Sort", selection: $order) {
                        Text("By iOS version").tag(Order.version)
                        Text("By device").tag(Order.device)
                    }
                    .pickerStyle(.segmented)
                    note("“Get” downloads the version from Apple and sets it up. That takes a few minutes, so keep the app open. “Open…” asks for the firmware file, as Apple does not offer that version.")
                    Toggle(isOn: $showsAll) {
                        Text("Show betas and untested versions")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                }.padding(16).background(ClassicPanel())

                ForEach(groups) { panel(for: $0) }

                VStack(alignment: .leading, spacing: 9) {
                    legend(.tested, "Was started in tests of this app.")
                    legend(.new, "Should work, but was not tried in this app.")
                    if showsAll {
                        legend(.untested, "Nobody tried it.")
                        legend(.planned, "Does not work yet.")
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(ClassicPanel())
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
        }
    }

    private var groups: [Group] {
        let releases = Release.all.filter { release in
            showsAll || (release.version.status == .runs && release.version.prerelease == nil)
                || library.has(release, store: fileStore)
        }
        switch order {
        case .device:
            return SupportedDevice.all.compactMap { device in
                let releases = releases.filter { $0.device.board == device.board }
                return releases.isEmpty ? nil
                    : Group(id: device.board, title: device.name, icon: device.icon, releases: releases)
            }
        case .version:
            // On an iPhone, those for the iPad would only be in the way here.
            let majors = Dictionary(grouping: releases.filter { DeviceLibrary.canRun(board: $0.device.board) }, by: \.major)
            return majors.keys.sorted().map { major in
                Group(id: String(major), title: "\(major < 4 ? "iPhone OS" : "iOS") \(major)", icon: "\(major).circle.fill",
                      releases: majors[major, default: []].sorted {
                          $0.version.version.compare($1.version.version, options: .numeric) == .orderedAscending
                      })
            }
        }
    }

    private func panel(for group: Group) -> some View {
        let isExpanded = expanded.contains(group.id)
        return VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded { expanded.remove(group.id) } else { expanded.insert(group.id) }
                }
            } label: {
                HStack(spacing: 11) {
                    Image(systemName: group.icon)
                        .font(.system(size: 23)).foregroundStyle(Color(red: 0.77, green: 0.65, blue: 0.39))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        Text(summary(of: group)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the versions" : "Shows the versions")

            if isExpanded {
                LazyVStack(spacing: 14) {
                    ForEach(group.releases) {
                        ReleaseRow(release: $0, place: order == .version ? .versionList : .deviceList)
                    }
                }
            }
        }.padding(16).background(ClassicPanel())
    }

    private func summary(of group: Group) -> String {
        let versions = group.releases.map(\.version.version)
        guard let first = versions.first, let last = versions.last else { return "" }
        let range = first == last ? first : "\(first) to \(last)"
        guard order == .version else {
            return DeviceLibrary.canRun(board: group.id) ? range : "\(range), only on an iPad"
        }
        let devices = Set(group.releases.map(\.device.board)).count
        return "\(range), for \(devices) device\(devices == 1 ? "" : "s")"
    }

    private func legend(_ badge: ReleaseRow.Badge, _ text: String) -> some View {
        HStack(spacing: 8) {
            badge.label.frame(width: 72, alignment: .leading)
            note(text)
        }
    }
}
