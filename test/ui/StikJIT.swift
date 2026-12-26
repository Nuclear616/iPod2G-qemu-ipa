import Foundation
import JavaScriptCore

// Stands in for StikJIT, whose library only exists for real devices, so that the rest of JITHelper can run in the
// simulator. Its script is the real one, but talks to a debugger that only pretends. What happens is up to the
// identifier in the pairing file: "works", "unreachable", "refused", "denied" or "lost".

enum StikJIT {
    enum Script { case universal, customBase64(String) }
    struct DeviceSecurityState { var isTXMPresent: Bool? }

    enum PreparationStage {
        case checkingReachability, checkingDDI, downloadingDDI(fraction: Double, status: String)
        case mountingDDI(fraction: Double), verifyingDDI, ready
    }

    enum JITReadiness {
        case unreachable(reason: String), preparationFailed(reason: String), ready(DeviceSecurityState)
    }

    struct Configuration {
        static let `default` = Configuration()
        var rsdPort: UInt16 = 49152
        func resolved() -> Configuration { self }
    }

    static func identifier(in pairingFile: String) -> String {
        NSDictionary(contentsOfFile: pairingFile)?["identifier"] as? String ?? ""
    }

    static func prepareDevice(pairingFile: URL, paths: DDIPaths, configuration: Configuration,
                              progress: (PreparationStage) -> Void) -> JITReadiness {
        progress(.checkingReachability)
        if identifier(in: pairingFile.path) == "unreachable" { return .unreachable(reason: "Timed out") }
        for stage in [PreparationStage.checkingDDI, .downloadingDDI(fraction: 0, status: ""),
                      .downloadingDDI(fraction: 1, status: ""), .mountingDDI(fraction: 1), .verifyingDDI, .ready] {
            usleep(300_000)
            progress(stage)
        }
        if identifier(in: pairingFile.path) == "refused" { return .preparationFailed(reason: "failed to create RSD tunnel") }
        return .ready(.init(isTXMPresent: true))
    }

    static func resetCachedDDI(at paths: DDIPaths) throws {}
}

struct DDIPaths {
    static func `default`(in folder: URL) -> DDIPaths { DDIPaths() }
}

enum TXMPresence { case unknown }

struct JITSession {
    let pairingFilePath: String
    let configuration: StikJIT.Configuration

    func enableJIT(targetPID: Int32, script: StikJIT.Script, forceScript: Bool, txmPresence: TXMPresence,
                   progress: @escaping (String) -> Void) throws {
        let source: String
        switch script {
        case .universal: source = try String(contentsOf: Bundle.main.url(forResource: "universal", withExtension: "js")!)
        case .customBase64(let text): source = String(decoding: Data(base64Encoded: text)!, as: UTF8.self)
        }
        let kind = StikJIT.identifier(in: pairingFilePath)
        // What the app asks for with its breakpoints: first memory, then to be left alone.
        let brk = "a001 3ed4".replacingOccurrences(of: " ", with: "")
        func stop(_ x16: String) -> String {
            "T05thread:103;00:0000000001000000;01:0000000800000000;10:\(x16)00000000000000;20:0040000001000000;"
        }
        var stops = ["T11thread:103;00:0000000000000000;01:0000000000000000;10:0000000000000000;20:0080000001000000;",
                     stop("01"), stop("00")]
        var isAttached = false, prepared = "", failure: String?
        let context = JSContext()!
        context.exceptionHandler = { _, value in failure = failure ?? value?.toString() }
        let send: @convention(block) (String) -> String = { command in
            if command == String(format: "vAttach;%x", targetPID) {
                isAttached = kind != "denied"
                return isAttached ? "T11thread:103;" : "E96;not allowed"
            }
            guard isAttached, kind != "lost" else { return "" }
            switch command {
            case "c": return stops.isEmpty ? "" : stops.removeFirst()
            case "m100004000,4": return brk
            case _ where command.hasPrefix("m"): return "1f2003d5"
            case "D":
                isAttached = false
                return "OK"
            default: return "OK"
            }
        }
        let getPID: @convention(block) () -> Int = { Int(targetPID) }
        let prepare: @convention(block) (Double, Double) -> String = { address, length in
            prepared = String(format: "%llx %llx", UInt64(address), UInt64(length))
            return "OK"
        }
        let log: @convention(block) (JSValue?) -> Void = { progress($0?.toString() ?? "") }
        context.setObject(getPID, forKeyedSubscript: "get_pid" as NSString)
        context.setObject(send, forKeyedSubscript: "send_command" as NSString)
        context.setObject(prepare, forKeyedSubscript: "prepare_memory_region" as NSString)
        context.setObject(log, forKeyedSubscript: "log" as NSString)
        context.evaluateScript(source)
        if let failure { throw NSError(domain: "script", code: 1, userInfo: [NSLocalizedDescriptionKey: failure]) }
        progress("prepared \(prepared), \(isAttached ? "still there" : "left")")
    }
}
