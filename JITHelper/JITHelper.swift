import Foundation
import JavaScriptCore

/// Gets JIT for the app, which starts this extension for that. A process stands still while a debugger attaches to it,
/// so the app cannot do it by itself. The files of StikJIT, which are part of this extension, do the actual work: they
/// connect to the developer services of the iPhone, as Xcode would, over the address that LocalDevVPN gives to it.
///
/// Leviidev's Husk and XeniOS start their helpers in the same way.
@objc(HelperHandler)
final class HelperHandler: NSObject, NSExtensionRequestHandling {
    /// StikJIT's calls wait for what they do, and must not overlap.
    private static let queue = DispatchQueue(label: "jit", qos: .userInitiated)

    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[JITRequest.key] as? Data
        Self.queue.async {
            let work = JITWork()
            var answer = JITRequest.Answer()
            do {
                guard let message else { throw JITRequest.Problem(text: "The helper got no message from the app.") }
                try work.run(JSONDecoder().decode(JITRequest.self, from: message))
            } catch {
                answer.problem = error as? JITRequest.Problem ?? .init(text: error.localizedDescription)
            }
            answer.log = work.log
            let item = NSExtensionItem()
            item.userInfo = [JITRequest.answerKey: (try? JSONEncoder().encode(answer)) ?? Data()]
            context.completeRequest(returningItems: [item], completionHandler: nil)
        }
    }
}

private final class JITWork {
    private(set) var log: [String] = []
    /// Why the script has to end
    private var failure: String?
    private var emptyReplies = 0

    func run(_ request: JITRequest) throws {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT", isDirectory: true)
        let paths = DDIPaths.default(in: folder)
        guard request.action == .enable else { return try StikJIT.resetCachedDDI(at: paths) }

        // StikJIT wants a file.
        let pairing = FileManager.default.temporaryDirectory.appendingPathComponent("pairing.plist")
        try request.pairing.write(to: pairing, options: [.atomic, .completeFileProtectionUnlessOpen])
        defer { try? FileManager.default.removeItem(at: pairing) }

        report(.connecting)
        // Looks up the port, which changes with every restart of the iPhone.
        let configuration = StikJIT.Configuration.default.resolved()
        note("port \(configuration.rsdPort)")
        switch StikJIT.prepareDevice(pairingFile: pairing, paths: paths, configuration: configuration, progress: report) {
        case .ready(let state): note("ready, TXM: \(state.isTXMPresent.map(String.init) ?? "unknown")")
        case .unreachable(let reason): throw JITRequest.Problem(kind: .unreachable, text: reason)
        case .preparationFailed(let reason): throw JITRequest.Problem(kind: .refused, text: reason)
        }

        report(.attaching)
        do {
            // The script always has to run, as the app does not look for TXM either, see needs_debugger() in JIT.c.
            try JITSession(pairingFilePath: pairing.path, configuration: configuration).enableJIT(
                targetPID: request.process, script: Self.script, forceScript: true, txmPresence: .unknown,
                progress: follow)
        } catch {
            throw JITRequest.Problem(text: failure ?? error.localizedDescription)
        }
    }

    /// From iOS 26 on, the app asks the script for its memory with breakpoints, and then to leave. Before that, it is
    /// enough that a debugger was there, and the app would not ask anything.
    private static var script: StikJIT.Script {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 { return .universal }
        return .customBase64(Data("""
            const reply = send_command(`vAttach;${get_pid().toString(16)}`);
            log(`attach_response = ${reply}`);
            send_command("D");
            """.utf8).base64EncodedString())
    }

    /// Reads what the script says. It does not notice when it could not attach, or lost the connection, and would go on
    /// forever. This is called from within the script, so an exception ends it.
    private func follow(_ line: String) {
        note(line)
        if line.hasPrefix("attach_response = E") || line == "attach_response = " {
            failure = "iOS did not let the helper attach to the app (\(line.dropFirst(18)))."
        } else if line.hasPrefix("Failed to extract registers") {
            emptyReplies += 1
            if emptyReplies > 2 { failure = "The connection was lost while getting JIT ready." }
        } else if line.hasPrefix("instruction at pc") {
            emptyReplies = 0
        }
        if let failure, let context = JSContext.current() {
            context.exception = JSValue(newErrorFromMessage: failure, in: context)
        }
    }

    private func report(_ stage: StikJIT.PreparationStage) {
        switch stage {
        case .checkingReachability: report(.connecting)
        case .checkingDDI, .verifyingDDI: report(.checking)
        case .downloadingDDI: report(.downloading)
        case .mountingDDI: report(.installing)
        case .ready: break
        }
    }

    private var stage: JITStage?

    private func report(_ stage: JITStage) {
        guard stage != self.stage else { return }
        self.stage = stage
        note(stage.rawValue)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(stage.notification as CFString), nil, nil, true)
    }

    private func note(_ line: String) {
        if log.count < 200 { log.append(String(line.prefix(300))) }
    }
}
