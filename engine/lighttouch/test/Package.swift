// swift-tools-version: 6.0
// Runs Sources/LightTouchDevices.swift of the app on a computer, see main.swift. It needs the packages of Light
// Touch in upstream-lighttouchmac, with prepare-converter.sh applied.
import PackageDescription

let packages = "../../../upstream-lighttouchmac/Packages/"
let package = Package(
    name: "DeviceTest",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: packages + "FirmwareKit"), .package(path: packages + "HostRuntime")],
    targets: [
        .executableTarget(
            name: "DeviceTest",
            dependencies: [
                .product(name: "FirmwareKit", package: "FirmwareKit"),
                .product(name: "HostRuntime", package: "HostRuntime")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
