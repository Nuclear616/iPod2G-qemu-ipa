import SwiftUI
import UniformTypeIdentifiers

/// An iOS version, with the buttons to get it, to start it, and to delete it.
struct ReleaseRow: View {
    /// What the row leaves out, since the user sees it already
    enum Place { case home, versionList, deviceList }

    let release: Release
    let place: Place
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @State private var isChoosing = false
    @State private var isDeleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if place == .home {
                    Image(systemName: release.device.icon)
                        .font(.system(size: 24)).foregroundStyle(Color(red: 0.77, green: 0.65, blue: 0.39))
                        .frame(width: 28)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(release.version.name)
                            .font(.system(size: place == .home ? 16 : 14, weight: .bold)).foregroundStyle(.white)
                        if place != .home { Badge(of: release).label }
                        if release.isBuiltIn || release.version.id.map(library.jailbroken.contains) == true {
                            Badge.cydia.label
                        }
                    }
                    Text(details).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                buttons
            }
            if let progress = library.progress(of: release, store: fileStore) {
                HStack(spacing: 10) {
                    ProgressView(value: progress.fraction).tint(.orange)
                    Text("\(Int(progress.fraction * 100))%").font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                }
                note(progress.step)
            } else if let message = library.message(for: release, store: fileStore) {
                Text(message).font(.system(size: 12)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { result in
            if case let .success(file) = result {
                library.setUp(release.version, from: file, store: fileStore)
            }
        }
    }

    private var details: String {
        let size = release.version.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch place {
        case .home: return release.device.name
        case .versionList: return [release.device.name, size].compactMap { $0 }.joined(separator: " · ")
        case .deviceList: return [release.version.build, size].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if library.progress(of: release, store: fileStore) != nil {
            button("Cancel", color: .gray) {
                if release.isBuiltIn { fileStore.cancelDownload() } else { library.cancel() }
            }
        } else if library.has(release, store: fileStore) {
            Button { isDeleting = true } label: {
                Image(systemName: "trash").font(.system(size: 15)).foregroundStyle(.white.opacity(0.6))
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Delete or erase \(release.version.name)")
            .confirmationDialog("Delete \(release.version.name)?", isPresented: $isDeleting, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if release.isBuiltIn { fileStore.deleteGuest() } else if let id = release.version.id { library.delete(id) }
                }
                Button("Only erase what it saved", role: .destructive) {
                    if release.isBuiltIn { fileStore.eraseGuest() } else if let id = release.version.id { library.erase(id) }
                }
            }
            .disabled(isBusy)
            button("Start", color: .green) {
                if release.isBuiltIn {
                    fileStore.startBoot()
                } else if let id = release.version.id {
                    library.start(id, board: release.device.board, store: fileStore)
                }
            }
            .disabled(isBusy || !canRun)
        } else if !canRun {
            Text("iPad only").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        } else if release.isBuiltIn {
            button("Get", color: .blue) { fileStore.downloadFiles() }.disabled(isBusy)
        } else if let setup = release.version.setup {
            button(setup == .download ? "Get" : "Open…", color: .blue) {
                if setup == .download {
                    library.setUp(release.version, from: nil, store: fileStore)
                } else {
                    isChoosing = true
                }
            }
            .disabled(isBusy)
        } else if release.version.status != .planned {
            Text("Not in this app yet").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
    }

    private var isBusy: Bool { library.job != nil || fileStore.importProgress != nil }
    private var canRun: Bool { DeviceLibrary.canRun(board: release.device.board) }

    private func button(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 13, weight: .bold))
            .buttonStyle(.borderedProminent).controlSize(.small).tint(color)
    }

    /// How sure it is that a version works
    enum Badge {
        case tested, new, untested, planned, cydia

        init(of release: Release) {
            if release.version.tried == true || release.isBuiltIn {
                self = .tested
            } else {
                switch release.version.status {
                case .runs: self = .new
                case .untested: self = .untested
                case .planned: self = .planned
                }
            }
        }

        private var title: String {
            switch self {
            case .tested: "TESTED"
            case .new: "NEW"
            case .untested: "UNTESTED"
            case .planned: "PLANNED"
            case .cydia: "CYDIA"
            }
        }

        private var color: Color {
            switch self {
            case .tested: .green
            case .new: .orange
            case .cydia: Color(red: 0.85, green: 0.68, blue: 0.42)
            case .untested, .planned: .white.opacity(0.6)
            }
        }

        var label: some View {
            Text(title).font(.system(size: 9, weight: .heavy)).foregroundStyle(color)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

extension SupportedDevice {
    var icon: String { board == "k48ap" ? "ipad" : "iphone" }
}

/// What the rows need to know, whichever of the two has the version
extension DeviceLibrary {
    func has(_ release: Release, store: QEMUFileStore) -> Bool {
        release.isBuiltIn ? store.hasGuest : release.version.id.map(installed.contains) ?? false
    }

    func progress(of release: Release, store: QEMUFileStore) -> (step: String, fraction: Double)? {
        if release.isBuiltIn {
            return store.isDownloading ? (store.status, store.importProgress ?? 0) : nil
        }
        guard let job, job.id == release.version.id else { return nil }
        return (job.step, job.fraction)
    }

    func message(for release: Release, store: QEMUFileStore) -> String? {
        if release.isBuiltIn { return store.status.isEmpty ? nil : store.status }
        guard let message, message.id == release.version.id else { return nil }
        return message.text
    }
}
