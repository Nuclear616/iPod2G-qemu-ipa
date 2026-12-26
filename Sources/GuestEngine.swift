import CoreGraphics
import Foundation

/// One of the two emulators in this app, for the screen that shows the running device.
protocol GuestEngine: AnyObject {
    /// The size of the panel before the guest has drawn anything.
    var panelSize: CGSize { get }
    var state: qemu_ios_engine_state { get }
    /// The newest picture, if there is one after the given one.
    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)?
    /// The most fingers that it can follow.
    var fingers: Int { get }
    /// x and y are fractions of the panel.
    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double)
    func send(_ button: qemu_ios_button, down: Bool)
    func setPaused(_ paused: Bool)
    func requestStop()
}

/// Copies pictures of an engine, which come as 32-bit words of the form 0xXXRRGGBB.
final class FrameCopier {
    private var capacity: Int

    init(panelSize: CGSize) {
        capacity = Int(panelSize.width) * Int(panelSize.height) * 4
    }

    /// Calls copy with a buffer for the pixels. It fails if there is no new picture, or if the buffer is too small.
    func frame(after sequence: UInt64, copy: (UnsafeMutableRawPointer, Int, inout qemu_ios_frame_info) -> Bool)
        -> (image: CGImage, sequence: UInt64)? {
        // The second attempt is for when the guest has changed resolution.
        for _ in 0..<2 {
            var info = qemu_ios_frame_info()
            info.sequence = sequence
            guard capacity > 0, let pixels = malloc(capacity) else { return nil }
            if copy(pixels, capacity, &info) {
                let size = Int(info.stride) * Int(info.height)
                let data = Data(bytesNoCopy: pixels, count: size, deallocator: .free)
                return Self.image(data, info).map { ($0, info.sequence) }
            }
            free(pixels)
            let needed = Int(info.stride) * Int(info.height)
            guard needed > capacity else { return nil }
            capacity = needed
        }
        return nil
    }

    private static func image(_ data: Data, _ info: qemu_ios_frame_info) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: Int(info.width), height: Int(info.height),
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(info.stride),
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: format, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The engine that is linked into the app, see engine/ios-bridge.c. It runs the iPod touch 2G with version 2.1.1.
final class BuiltInEngine: GuestEngine {
    let panelSize = CGSize(width: Int(QEMU_IOS_DISPLAY_WIDTH), height: Int(QEMU_IOS_DISPLAY_HEIGHT))
    let fingers = 1
    private lazy var copier = FrameCopier(panelSize: panelSize)

    var state: qemu_ios_engine_state { qemu_ios_state() }

    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)? {
        guard qemu_ios_display_sequence() != sequence else { return nil }
        return copier.frame(after: sequence) { qemu_ios_display_copy($0, $1, &$2) }
    }

    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double) {
        qemu_ios_send_touch(Float(x), Float(y), phase != LIGHTTOUCH_TOUCH_ENDED)
    }

    func send(_ button: qemu_ios_button, down: Bool) { qemu_ios_send_button(button, down) }
    func setPaused(_ paused: Bool) { qemu_ios_set_paused(paused) }
    func requestStop() { qemu_ios_request_stop() }
}

/// Light Touch's engine, which runs the other devices.
final class LightTouchGuestEngine: GuestEngine {
    let panelSize: CGSize
    let fingers = 2
    private lazy var copier = FrameCopier(panelSize: panelSize)
    private var audio: GuestAudio?

    init(panelSize: CGSize) { self.panelSize = panelSize }

    var state: qemu_ios_engine_state { qemu_ios_engine_state(UInt32(lighttouch_state())) }

    func startAudio() {
        audio = GuestAudio()
    }

    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)? {
        copier.frame(after: sequence) { lighttouch_copy_frame($0, $1, &$2) }
    }

    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double) {
        lighttouch_send_touch(Int32(finger), phase, x, y)
    }

    func send(_ button: qemu_ios_button, down: Bool) { lighttouch_send_button(button, down) }

    func setPaused(_ paused: Bool) {
        lighttouch_set_paused(paused)
        audio?.setPaused(paused)
    }

    func requestStop() {
        audio?.stop()
        audio = nil
        lighttouch_request_stop()
    }
}
