import Foundation
import Combine

/// Lifecycle facade for the iPod touch 2G QEMU engine.
/// Native QEMU linkage and machine/display callbacks are required to activate boot.
@MainActor
final class QEMURuntime: ObservableObject {
    enum State: Equatable { case unavailable, ready, starting, running, paused, stopped, failed(String) }
    @Published private(set) var state: State = .unavailable
    @Published private(set) var status = "Native QEMU engine is not linked."

    func configure(engineLinked: Bool) {
        state = engineLinked ? .ready : .unavailable
        status = engineLinked ? "Engine ready for machine setup." : "This IPA lacks an iOS-built QEMU core."
    }

    func boot() {
        guard state == .ready || state == .stopped else {
            status = "Boot unavailable: QEMU engine is missing or already active."
            return
        }
        state = .starting
        // TODO: call the iOS-target QEMU entry point after linking the upstream core.
        state = .failed("QEMU entry point not connected")
        status = "Boot blocked until ARM machine initialization, firmware mapping, and framebuffer callbacks are wired."
    }

    func pause() {
        guard state == .running else { return }
        // TODO: connect to QEMU VM stop/resume API.
        state = .paused
        status = "Paused (backend pause API pending)."
    }

    func resume() {
        guard state == .paused else { return }
        // TODO: connect to QEMU VM resume API.
        state = .running
        status = "Running (backend resume API pending)."
    }

    func stop() {
        guard state == .running || state == .paused || state == .starting else { return }
        // TODO: cleanly terminate QEMU and release device resources.
        state = .stopped
        status = "Stopped (backend shutdown API pending)."
    }
}
