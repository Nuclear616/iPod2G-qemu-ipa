import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

/// Enables JIT without another app. That takes a second process, the extension in JITHelper, and LocalDevVPN, which
/// lets it reach the developer services of this iPhone. Those only talk to a computer that the iPhone was paired with,
/// so the helper needs the file from such a pairing.
@MainActor
final class BuiltInJIT: ObservableObject {
    static let shared = BuiltInJIT()

    /// Who enables JIT
    enum Method: String { case builtIn, stikDebug }

    enum Pairing: Equatable {
        case none
        /// iOS is about to show the app in Settings.
        case starting
        /// The user has to choose the app in Settings,
        case waiting
        /// and to enter this there.
        case code(String)
    }

    @Published var method = Method(rawValue: UserDefaults.standard.string(forKey: "jitMethod") ?? "") ?? .builtIn {
        didSet { UserDefaults.standard.set(method.rawValue, forKey: "jitMethod") }
    }
    /// What the helper does at the moment, if it runs
    @Published private(set) var stage: JITStage?
    /// Why JIT could not be enabled the last time
    @Published private(set) var problem: String?
    @Published private(set) var isPaired = false
    @Published private(set) var pairing = Pairing.none
    @Published private(set) var pairingProblem: String?
    /// Whether iOS lets the app wait in the background for as long as pairing takes, and not just for half a minute
    @Published private(set) var canWait = false

    private var launcher: HelperLauncher?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var waitingTask: BGTask?
    private var pairingCount = 0
    private static let helperName = "JITHelper"

    private init() {
        lookForPairing()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for stage in JITStage.allCases {
            CFNotificationCenterAddObserver(center, nil, { _, _, name, _, _ in
                let name = name.map { $0.rawValue as String }
                guard let stage = JITStage.allCases.first(where: { $0.notification == name }) else { return }
                Task { @MainActor in BuiltInJIT.shared.reached(stage) }
            }, stage.notification as CFString, nil, .deliverImmediately)
        }
    }

    // MARK: Enabling

    /// Why this way does not work here, whatever the user does in the app
    var obstacle: String? {
        guard #available(iOS 17.4, *) else { return "This needs iOS 17.4 or later. Use StikDebug instead." }
        if getenv("LC_HOME_PATH") != nil { return "This does not work in LiveContainer. Use StikDebug instead." }
        if HelperLauncher.identifier(ofHelper: Self.helperName) == nil {
            return "The JIT helper was left out when the app was installed. Install the app again, and choose to keep app extensions."
        }
        return nil
    }

    /// Attaches the helper to this process. The app notices that by itself, see QEMUFileStore.refreshJITStatus().
    func enable() {
        guard let file = try? Data(contentsOf: Self.pairingFile) else { return problem = "Pair this \(Self.device) first." }
        ask(JITRequest(action: .enable, process: getpid(), pairing: file))
    }

    /// For when the developer files are broken, or from before an update of iOS
    func resetDeveloperFiles() { ask(JITRequest(action: .reset)) }

    func stop() {
        launcher?.stop()
        launcher = nil
        stage = nil
    }

    private func ask(_ request: JITRequest) {
        guard stage == nil else { return }
        problem = obstacle
        guard problem == nil, let helper = HelperLauncher.identifier(ofHelper: Self.helperName),
              let message = try? JSONEncoder().encode(request) else { return }
        stage = .starting
        launcher = HelperLauncher(helper: helper, message: [JITRequest.key: message]) { [weak self] answer, failure in
            guard let self else { return }
            launcher = nil
            stage = nil
            let answer = (answer?[JITRequest.answerKey] as? Data)
                .flatMap { try? JSONDecoder().decode(JITRequest.Answer.self, from: $0) }
            problem = answer == nil ? failure ?? "The helper gave no answer." : answer?.problem.map(explain)
            keepLog((answer?.log ?? []) + [answer?.problem?.text ?? problem ?? "done"])
        }
    }

    private func reached(_ stage: JITStage) {
        if self.stage != nil { self.stage = stage }
    }

    private func explain(_ problem: JITRequest.Problem) -> String {
        switch problem.kind {
        case .unreachable:
            return "The app cannot reach this \(Self.device). Turn LocalDevVPN on, and Wi-Fi or Airplane Mode, and try again."
        case .refused:
            return "\(problem.text)\n\nIf this happens again, pair this \(Self.device) again, or restart it."
        case .other where !qemu_ios_jit_is_allowed():
            return "\(problem.text)\n\nThe app was signed without “get-task-allow”, which JIT needs. Install it with SideStore, for example."
        case .other:
            return problem.text
        }
    }

    /// For the user to send, if it does not work. There is nothing secret in it.
    private func keepLog(_ lines: [String]) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let system = "iOS \(UIDevice.current.systemVersion), allowed: \(qemu_ios_jit_is_allowed())"
        try? ([system] + lines).joined(separator: "\n").write(
            to: Self.folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: The pairing file

    /// Tools on a computer, like idevice_pair, put the file there as well.
    private static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("StikJIT", isDirectory: true)
    private static let pairingFile = folder.appendingPathComponent("pairingFile.plist")

    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    func lookForPairing() {
        isPaired = (try? Data(contentsOf: Self.pairingFile)).map { Self.complaint(about: $0) == nil } ?? false
    }

    func importPairing(from file: URL) {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        do {
            // These are tiny, and the user may have picked anything.
            guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 < 1 << 20 else {
                return pairingProblem = "That is not a pairing file."
            }
            let data = try Data(contentsOf: file)
            pairingProblem = Self.complaint(about: data)
            if pairingProblem == nil { try keepPairing(data) }
        } catch {
            pairingProblem = "Could not open it: \(error.localizedDescription)"
        }
    }

    func forgetPairing() {
        try? FileManager.default.removeItem(at: Self.pairingFile)
        problem = nil
        lookForPairing()
    }

    private func keepPairing(_ data: Data) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try data.write(to: Self.pairingFile, options: .atomic)
        pairingProblem = nil
        problem = nil
        lookForPairing()
    }

    /// There are two kinds of these files. The older one, for SideStore, is not enough here.
    nonisolated static func complaint(about data: Data) -> String? {
        guard let file = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return "That is not a pairing file."
        }
        if file["identifier"] is String, (file["public_key"] as? Data)?.count == 32,
           (file["private_key"] as? Data)?.count == 32 { return nil }
        if file["HostCertificate"] != nil || file["DeviceCertificate"] != nil {
            return "That is a pairing file of the older kind, as SideStore uses. This needs a “remote pairing” file (RPPairing), the kind that StikDebug uses."
        }
        return "That is not a pairing file."
    }

    // MARK: Pairing on the device itself

    /// The launch argument -canPair 1 is for test/ui.
    static var canPairHere: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))
            || UserDefaults.standard.bool(forKey: "canPair")
    }

    func pair() {
        guard pairing == .none else { return }
        pairing = .starting
        pairingProblem = nil
        // The user is in Settings when the code comes.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        stayAwake()
        Thread.detachNewThread {
            var length = 0
            var message = [CChar](repeating: 0, count: 512)
            let file = pairing_host_run("iOS QEMU", 600, { code, _ in
                let code = code.map { String(cString: $0) }
                Task { @MainActor in BuiltInJIT.shared.show(code) }
            }, nil, &length, &message, message.count)
            let data = file.map { Data(bytes: $0, count: length) }
            free(file)
            let problem = String(cString: message)
            Task { @MainActor in BuiltInJIT.shared.finishPairing(data, problem) }
        }
    }

    func stopPairing() {
        if pairing != .none { pairing_host_stop() }
    }

    private func show(_ code: String?) {
        guard pairing != .none else { return }
        guard let code else { return pairing = .waiting }
        pairing = .code(code)
        if #available(iOS 26.0, *), let task = waitingTask as? BGContinuedProcessingTask {
            task.updateTitle("Pairing code: \(code)", subtitle: "Enter it in Settings")
        }
        notify("Pairing code: \(code)", "Enter it in Settings to pair with iOS QEMU.")
    }

    private func finishPairing(_ file: Data?, _ failure: String) {
        pairing = .none
        do {
            if let file {
                try keepPairing(file)
                notify("Paired", "Go back to iOS QEMU to enable JIT.")
            } else if !failure.isEmpty {
                pairingProblem = failure
            }
        } catch {
            pairingProblem = "Could not keep the pairing file: \(error.localizedDescription)"
        }
        waitingTask?.setTaskCompleted(success: file != nil)
        waitingTask = nil
        canWait = false
        endBackgroundTask()
    }

    private func notify(_ title: String, _ text: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        // With the same name, so that the next one replaces it.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pairing", content: content, trigger: nil))
    }

    /// iOS pauses the app soon after the user has left it, and Settings could no longer reach it.
    private func stayAwake() {
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endBackgroundTask() }
        guard #available(iOS 26.0, *), let bundle = Bundle.main.bundleIdentifier else { return }
        pairingCount += 1
        let name = "\(bundle).pairing.\(pairingCount)"
        let request = BGContinuedProcessingTaskRequest(
            identifier: name, title: "Pairing with iOS QEMU", subtitle: "Choose it in Settings → Privacy & Security → Developer Mode")
        request.strategy = .fail
        guard HelperLauncher.registerTask(name, handler: { [weak self] task in
            MainActor.assumeIsolated { self?.keepWaiting(with: task) }
        }) else { return }
        canWait = (try? BGTaskScheduler.shared.submit(request)) != nil
    }

    private func keepWaiting(with task: BGTask) {
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask, pairing != .none else {
            return task.setTaskCompleted(success: false)
        }
        waitingTask = task
        task.expirationHandler = {
            pairing_host_stop()
            Task { @MainActor in BuiltInJIT.shared.pairingProblem = "iOS ended the pairing. Try again." }
        }
        // iOS ends one that does not make progress.
        task.progress.totalUnitCount = 600
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            if task.progress.completedUnitCount < 599 { task.progress.completedUnitCount += 1 }
            MainActor.assumeIsolated { if BuiltInJIT.shared.waitingTask !== task { timer.invalidate() } }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// The VPN that lets apps reach the iPhone that they run on. StikDebug and SideStore use it, too.
enum LocalDevVPN {
    /// It comes back to the app afterwards.
    private static let start = URL(string: "localdevvpn://enable?scheme=iosqemu")!
    private static let store = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!

    @MainActor static var isInstalled: Bool { UIApplication.shared.canOpenURL(start) }
    @MainActor static func open() { UIApplication.shared.open(isInstalled ? start : store) }
}
