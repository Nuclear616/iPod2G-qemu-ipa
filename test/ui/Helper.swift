import Foundation

/// Starts the JIT helper as the app does, with the stand-in for StikJIT in it, and checks what comes back.
@_cdecl("ui_test_helper")
func uiTestHelper(_: UnsafeMutableRawPointer?) {
    Task { @MainActor in
        let jit = BuiltInJIT.shared
        var failures = 0
        func check(_ name: String, _ isRight: Bool, _ details: String) {
            print("HELPER_TEST \(isRight ? "ok" : "FAILED"): \(name): \(details)")
            if !isRight { failures += 1 }
        }
        func file(_ content: [String: Any]) -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("test.plist")
            try! PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0).write(to: url)
            return url
        }
        let key = Data(repeating: 1, count: 32)

        jit.importPairing(from: file(["HostCertificate": key, "HostID": "1"]))
        check("older kind of file", !jit.isPaired && jit.pairingProblem?.contains("older kind") == true, jit.pairingProblem ?? "")
        jit.enable()
        check("not paired", jit.stage == nil && jit.problem != nil, jit.problem ?? "")

        for (kind, expected) in [("works", nil), ("unreachable", "LocalDevVPN"), ("refused", "RSD tunnel"),
                                 ("denied", "did not let the helper attach"), ("lost", "connection was lost"),
                                 ("works", nil)] as [(String, String?)] {
            jit.importPairing(from: file(["identifier": kind, "public_key": key, "private_key": key]))
            check("\(kind): paired", jit.isPaired && jit.pairingProblem == nil, jit.pairingProblem ?? "")
            var stages: [JITStage] = []
            jit.enable()
            let end = Date(timeIntervalSinceNow: 30)
            while let stage = jit.stage, Date() < end {
                if stages.last != stage { stages.append(stage) }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            check("\(kind): answer", jit.stage == nil && (expected.map { jit.problem?.contains($0) == true } ?? (jit.problem == nil)),
                  jit.problem ?? "no problem")
            print("HELPER_TEST stages: \(stages.map(\.rawValue).joined(separator: " "))")
            let log = (try? String(contentsOf: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("StikJIT/log.txt"), encoding: .utf8)) ?? "no log"
            if kind == "works" {
                check("stages", stages.contains(.downloading) && stages.contains(.installing), "\(stages.count)")
                check("script", log.contains("prepared 100000000 8000000, left"), "")
            }
            if jit.stage != nil || (kind == "works" && failures > 0) { print(log) }
            jit.stop()
        }
        print("HELPER_TEST \(failures == 0 ? "passed" : "failed")")
        exit(failures == 0 ? 0 : 1)
    }
}
