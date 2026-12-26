import CryptoKit
import Foundation

/// One of the files which the developer of the emulated iPod publishes.
struct FirmwareFile {
    enum Kind { case bootrom, nor, nand }

    let kind: Kind
    let name: String
    let size: Int64
    let sha256: String
    var release = "n72ap_v1"

    var url: URL {
        URL(string: "https://github.com/devos50/qemu-ios/releases/download/\(release)/\(name)")!
    }

    static let all = [
        FirmwareFile(kind: .bootrom, name: "bootrom_240_4", size: 65_536,
                     sha256: "55f4d8ea2791ba51dd89934168f38f0fb21ce8762ff614c1e742407c0d3ca054"),
        FirmwareFile(kind: .nor, name: "nor_n72ap.bin", size: 1_048_576,
                     sha256: "c2284d53fd45ef430415921cf7017aef03e2352dcd2490cd52799204c252868f"),
        FirmwareFile(kind: .nand, name: "nand_n72ap.zip", size: 259_137_615,
                     sha256: "2dd19b16f8a90e0a333f7ea28311ab4cd64b4f2a122f451ed69ef04e8d441412")
    ]

    /// For the devices of Light Touch's engine
    static let bootROMs = [
        all[0],
        FirmwareFile(kind: .bootrom, name: "bootrom_s5l8900", size: 65_536,
                     sha256: "220027d6f8ea24603f8c5ad5e920ab553d85a9cd809d79c7e6f6f0eefdc2bc95",
                     release: "n45ap_v1")
    ]

    /// The NAND archive has many small files, each of which takes up two blocks.
    static let unpackedNANDSize: Int64 = 128_060 * 8_192
}

enum FirmwareDownloadError: LocalizedError {
    case server(Int)
    case wrongContents(String)
    case archive(String)

    var errorDescription: String? {
        switch self {
        case let .server(code): return "The server answered with error \(code)."
        case let .wrongContents(name): return "\(name) did not arrive intact. Try again."
        case let .archive(message): return message
        }
    }
}

/// Downloads a file and reports how much of it has arrived.
final class FileDownload: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let progress: (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var fileError: Error?

    private init(to destination: URL, progress: @escaping (Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func run(_ url: URL, to destination: URL, progress: @escaping (Int64) -> Void) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        let download = FileDownload(to: destination, progress: progress)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        // The session keeps its delegate until then.
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone once this returns.
        do {
            if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, code != 200 {
                throw FirmwareDownloadError.server(code)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            fileError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? fileError {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

enum FirmwareInstaller {
    /// Downloads a file to the folder, unpacked if it is the NAND. Nothing with the
    /// final name exists there before it is complete.
    static func install(_ file: FirmwareFile, in folder: URL, progress: @escaping (String, Double) -> Void) async throws {
        let manager = FileManager.default
        // Hidden, and on the same volume. What is left of an earlier attempt goes away.
        let work = folder.appendingPathComponent(".download", isDirectory: true)
        try? manager.removeItem(at: work)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }

        let download = work.appendingPathComponent(file.name)
        let isNAND = file.kind == .nand
        let downloadShare = isNAND ? 0.8 : 1
        try await FileDownload.run(file.url, to: download) { received in
            progress("Downloading \(file.name)…", downloadShare * min(1, Double(received) / Double(file.size)))
        }
        progress("Checking \(file.name)…", downloadShare)
        guard try sha256(of: download) == file.sha256 else {
            throw FirmwareDownloadError.wrongContents(file.name)
        }
        try Task.checkCancellation()

        guard isNAND else {
            try manager.moveItem(at: download, to: folder.appendingPathComponent(file.name))
            return
        }
        let unpacked = work.appendingPathComponent("nand", isDirectory: true)
        try unpack(download, to: unpacked) { fraction in
            progress("Unpacking the iPod’s storage…", downloadShare + (1 - downloadShare) * fraction)
        }
        try manager.moveItem(at: unpacked, to: folder.appendingPathComponent("nand", isDirectory: true))
    }

    private static func sha256(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            let chunk = try file.read(upToCount: 4 * 1024 * 1024) ?? Data()
            hash.update(data: chunk)
            return !chunk.isEmpty
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ archive: URL, to folder: URL, progress: @escaping (Double) -> Void) throws {
        final class Box {
            let progress: (Double) -> Void
            init(_ progress: @escaping (Double) -> Void) { self.progress = progress }
        }
        let box = Box(progress)
        var message = [CChar](repeating: 0, count: 256)
        let result = withExtendedLifetime(box) {
            nand_archive_unpack(archive.path, folder.path, { fraction, context in
                Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue().progress(fraction)
                return !Task.isCancelled
            }, Unmanaged.passUnretained(box).toOpaque(), &message, message.count)
        }
        try Task.checkCancellation()
        guard result == 0 else { throw FirmwareDownloadError.archive(String(cString: message)) }
    }
}
