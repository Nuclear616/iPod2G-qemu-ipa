import Foundation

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
}

/// An iOS version for one of the models that have it: what the user gets and starts.
struct Release: Identifiable {
    let device: SupportedDevice
    let version: SupportedDevice.Version

    var id: String { device.board + version.listID }
    /// The first number of the version
    var major: Int { Int(version.version.prefix { $0 != "." }) ?? 0 }
    /// Whether the engine in the app itself runs it, see QEMUFileStore. DeviceLibrary has all others.
    var isBuiltIn: Bool { device.board == "n72ap" && version.build == "5F138" }

    static let all = SupportedDevice.all.flatMap { device in
        device.versions.map { Release(device: device, version: $0) }
    }
}
