import Foundation
import HostRuntime

/// Sets a device up as the app does, but from files on the computer that runs the simulator, see setup.sh.
@_cdecl("ui_test_setup")
func uiTestSetup(_: UnsafeMutableRawPointer?) {
    struct List: Decodable { var machines: [DeviceInfo] }
    let environment = ProcessInfo.processInfo.environment
    func file(_ name: String) -> URL { URL(fileURLWithPath: environment[name] ?? "") }
    let device = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SetupTest", isDirectory: true)
    Task.detached {
        do {
            let machines = Bundle.main.url(forResource: "machines", withExtension: "json")!
            LightTouchDevices.use(try JSONDecoder().decode(List.self, from: Data(contentsOf: machines)).machines)
            try? FileManager.default.removeItem(at: device)
            let work = device.appendingPathComponent("work", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let base = device.appendingPathComponent("base", isDirectory: true)
            try await LightTouchDevices.setUp(
                .init(catalog: file("UI_TEST_CATALOG"), id: environment["UI_TEST_SETUP"] ?? "",
                      ipsw: file("UI_TEST_IPSW"), bootroms: file("UI_TEST_BOOTROMS"), guestTools: work),
                at: base, work: work, progress: { step, fraction in print("\(Int(fraction * 100))% \(step)") },
                boot: { _, _, _, _ in throw LightTouchDevices.Failure("The simulator has no engine.") })
            let arguments = try LightTouchDevices.arguments(
                base: base, changes: device.appendingPathComponent("changes", isDirectory: true),
                bootroms: file("UI_TEST_BOOTROMS"), serial: device.appendingPathComponent("console.log"))
            print("SETUP_TEST ready to start with \(arguments.joined(separator: " "))")
        } catch {
            print("SETUP_TEST failed: \(error)")
        }
        try? FileManager.default.removeItem(at: device)
        exit(0)
    }
}
