import Foundation

/// What the app asks of its helper, and what it gets back. In both of them.
struct JITRequest: Codable {
    enum Action: String, Codable {
        /// Attaches a debugger to the app, and stays until the app has its memory.
        case enable
        /// Forgets Apple's developer files, to download them again the next time.
        case reset
    }

    var action: Action
    /// The process ID of the app
    var process: Int32 = 0
    /// What makes the iPhone trust the helper. It has no access to the files of the app.
    var pairing = Data()

    /// Where it is in the message that starts the helper, and the answer in the one that ends it
    static let key = "request", answerKey = "answer"

    struct Answer: Codable {
        /// Why it did not work
        var problem: Problem?
        /// What happened, for JITPage's log file
        var log: [String] = []
    }

    struct Problem: Codable, Error {
        enum Kind: String, Codable {
            /// Nothing answers at the address that LocalDevVPN gives to this iPhone.
            case unreachable
            /// It answers, but does not know this pairing, or could not get ready.
            case refused
            case other
        }

        var kind = Kind.other
        var text: String
    }
}

/// How far the helper is. It cannot send messages before its answer, so it posts these as notifications of the system.
enum JITStage: String, CaseIterable {
    case starting, connecting, checking, downloading, installing, attaching

    var notification: String { "com.nuclear616.ipod2gqemu.jit." + rawValue }

    var text: String {
        switch self {
        case .starting: return "Starting…"
        case .connecting: return "Connecting through LocalDevVPN…"
        case .checking: return "Checking Apple’s developer files…"
        case .downloading: return "Downloading Apple’s developer files. This is only needed once…"
        case .installing: return "Installing Apple’s developer files…"
        case .attaching: return "Getting JIT ready…"
        }
    }
}
