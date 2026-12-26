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
    let memory = MemoryPeaks()
    Task.detached {
        do {
            let machines = Bundle.main.url(forResource: "machines", withExtension: "json")!
            LightTouchDevices.use(try JSONDecoder().decode(List.self, from: Data(contentsOf: machines)).machines)
            try LightTouchDevices.remove(device)
            let work = device.appendingPathComponent("work", isDirectory: true)
            let tools = device.appendingPathComponent("tools", isDirectory: true)
            for folder in [work, tools] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let base = device.appendingPathComponent("base", isDirectory: true)
            try await LightTouchDevices.setUp(
                .init(catalog: file("UI_TEST_CATALOG"), id: environment["UI_TEST_SETUP"] ?? "",
                      ipsw: file("UI_TEST_IPSW"), bootroms: file("UI_TEST_BOOTROMS"), guestTools: tools),
                at: base, work: work, progress: { step, fraction in
                    print("\(Int(fraction * 100))% \(step)")
                    memory.step = step
                },
                boot: { _, _, _, _ in throw LightTouchDevices.Failure("The simulator has no engine.") })
            let arguments = try LightTouchDevices.arguments(
                base: base, changes: device.appendingPathComponent("changes", isDirectory: true),
                bootroms: file("UI_TEST_BOOTROMS"), serial: device.appendingPathComponent("console.log"))
            let peak = memory.report()
            // iPhones with 3 GB let an app use about 1.4.
            guard peak < 700 else { throw LightTouchDevices.Failure("It used \(peak) MB of memory.") }
            print("SETUP_TEST ready to start with \(arguments.joined(separator: " "))")
        } catch {
            print("SETUP_TEST failed: \(error)")
        }
        // The app must be able to delete it, too.
        do { try LightTouchDevices.remove(device) } catch { print("SETUP_TEST failed: cannot delete it: \(error)") }
        exit(0)
    }
}

/// How much memory each step used at most, which the simulator does not limit
private final class MemoryPeaks: @unchecked Sendable {
    private let lock = NSLock()
    private var peaks: [(step: String, megabytes: Int64)] = [("Before", 0)]

    /// What the app does now. The time that it takes may follow the name.
    var step = "" {
        didSet {
            let name = step.components(separatedBy: " — ")[0]
            lock.withLock { if peaks.last?.step != name { peaks.append((name, 0)) } }
        }
    }

    init() {
        Thread.detachNewThread { [self] in
            while true {
                let used = AppMemory.used >> 20
                lock.withLock { peaks[peaks.count - 1].megabytes = max(peaks[peaks.count - 1].megabytes, used) }
                usleep(10_000)
            }
        }
    }

    func report() -> Int64 {
        lock.withLock {
            print("SETUP_TEST memory: " + peaks.map { "\($0.step) \($0.megabytes) MB" }.joined(separator: ", "))
            return peaks.map(\.megabytes).max() ?? 0
        }
    }
}
