import SwiftUI
import UIKit

/// Shows the guest's 320×480 panel and forwards touches to it.
struct GuestScreen: UIViewRepresentable {
    /// Called once, on the main thread, when the first frame is on screen.
    var onFirstFrame: () -> Void = {}

    func makeUIView(context: Context) -> GuestScreenView {
        let view = GuestScreenView()
        view.onFirstFrame = onFirstFrame
        return view
    }

    func updateUIView(_ view: GuestScreenView, context: Context) {
        view.onFirstFrame = onFirstFrame
    }

    static func dismantleUIView(_ view: GuestScreenView, coordinator: ()) {
        view.stop()
    }
}

/// QEMU keeps the newest picture in a mailbox (see engine/ios-bridge.c). This
/// view checks it on every screen refresh and only redraws if it has changed.
final class GuestScreenView: UIView {
    var onFirstFrame: () -> Void = {}

    private var displayLink: CADisplayLink?
    private var shownSequence: UInt64 = 0
    private var guestSize = CGSize(width: Int(QEMU_IOS_DISPLAY_WIDTH), height: Int(QEMU_IOS_DISPLAY_HEIGHT))
    private let screenLayer = CALayer()
    /// The finger that acts as the guest's touch; the device model has only one.
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Emulated iPod touch display"
        accessibilityTraits = .allowsDirectInteraction
        screenLayer.isOpaque = true
        screenLayer.contentsGravity = .resize
        screenLayer.magnificationFilter = .linear
        screenLayer.minificationFilter = .trilinear
        // A new picture must replace the old one at once, without a crossfade.
        screenLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.addSublayer(screenLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Drawing

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
        } else if displayLink == nil {
            // The proxy keeps the display link from retaining this view.
            let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        releaseTouch()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        screenLayer.frame = guestRect
    }

    /// The guest picture, centred and as large as fits without distortion.
    private var guestRect: CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / guestSize.width, bounds.height / guestSize.height)
        let size = CGSize(width: guestSize.width * scale, height: guestSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    fileprivate func refresh() {
        guard qemu_ios_display_sequence() != shownSequence, let image = copyFrame() else { return }
        let isFirst = shownSequence == 0
        shownSequence = image.sequence
        let size = CGSize(width: image.image.width, height: image.image.height)
        if size != guestSize {
            guestSize = size
            setNeedsLayout()
        }
        screenLayer.contents = image.image
        if isFirst { onFirstFrame() }
    }

    private func copyFrame() -> (image: CGImage, sequence: UInt64)? {
        var info = qemu_ios_frame_info()
        var capacity = Int(guestSize.width) * Int(guestSize.height) * 4
        // The second attempt is for when the guest has changed resolution.
        for _ in 0..<2 {
            guard capacity > 0, let pixels = malloc(capacity) else { return nil }
            if qemu_ios_display_copy(pixels, capacity, &info) {
                let size = Int(info.stride) * Int(info.height)
                let data = Data(bytesNoCopy: pixels, count: size, deallocator: .free)
                return makeImage(data, info).map { ($0, info.sequence) }
            }
            free(pixels)
            capacity = Int(info.stride) * Int(info.height)
        }
        return nil
    }

    private func makeImage(_ data: Data, _ info: qemu_ios_frame_info) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        // Little-endian 32-bit words of the form 0x00RRGGBB.
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: Int(info.width), height: Int(info.height),
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(info.stride),
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: format, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first,
              guestRect.contains(touch.location(in: self)) else { return }
        activeTouch = touch
        send(touch, down: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        send(touch, down: true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        send(touch, down: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func releaseTouch() {
        guard let touch = activeTouch else { return }
        activeTouch = nil
        send(touch, down: false)
    }

    private func send(_ touch: UITouch, down: Bool) {
        let rect = guestRect
        guard rect.width > 0, rect.height > 0 else { return }
        let point = touch.location(in: self)
        // The bridge clamps to the panel, so drags may run past the edge.
        qemu_ios_send_touch(Float((point.x - rect.minX) / rect.width),
                            Float((point.y - rect.minY) / rect.height), down)
    }
}

private final class DisplayLinkProxy: NSObject {
    private weak var view: GuestScreenView?
    init(_ view: GuestScreenView) { self.view = view }
    @objc func tick() { view?.refresh() }
}

/// A hardware button which stays pressed for as long as the finger is down, so
/// that long presses (power off, icon rearranging) work as on the device.
struct HardwareButton<Label: View>: View {
    let button: qemu_ios_button
    let name: String
    @ViewBuilder let label: () -> Label
    @State private var isPressed = false

    var body: some View {
        label()
            .opacity(isPressed ? 0.55 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in setPressed(true) }
                .onEnded { _ in setPressed(false) })
            .onDisappear { setPressed(false) }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                qemu_ios_send_button(button, true)
                qemu_ios_send_button(button, false)
            }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        qemu_ios_send_button(button, pressed)
    }
}

/// The running iPod: full screen, with its hardware buttons.
struct EmulatorScreen: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var hasPicture = false
    @State private var confirmingStop = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HardwareButton(button: QEMU_IOS_BUTTON_POWER, name: "Sleep/Wake") { icon("power") }
                HardwareButton(button: QEMU_IOS_BUTTON_VOLUME_DOWN, name: "Volume down") { icon("speaker.minus.fill") }
                HardwareButton(button: QEMU_IOS_BUTTON_VOLUME_UP, name: "Volume up") { icon("speaker.plus.fill") }
                Spacer()
                Button { fileStore.setPaused(!fileStore.isPaused) } label: {
                    icon(fileStore.isPaused ? "play.fill" : "pause.fill")
                }
                .accessibilityLabel(fileStore.isPaused ? "Resume" : "Pause")
                Button { confirmingStop = true } label: { icon("xmark") }
                    .accessibilityLabel("Stop the iPod")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)

            GuestScreen { hasPicture = true }
                .overlay {
                    if !hasPicture {
                        VStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("Starting the iPod…").font(.footnote).foregroundStyle(.white.opacity(0.7))
                        }
                    } else if fileStore.isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(.black.opacity(0.7), in: Capsule())
                    }
                }

            HardwareButton(button: QEMU_IOS_BUTTON_HOME, name: "Home") {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(white: 0.05), Color(white: 0.2)],
                                                 startPoint: .top, endPoint: .bottom))
                    Circle().stroke(.white.opacity(0.18), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 5).stroke(.white.opacity(0.7), lineWidth: 2)
                        .frame(width: 20, height: 20)
                }
                .frame(width: 60, height: 60)
                .padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
        .confirmationDialog("Stop the iPod?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { fileStore.stopBoot() }
        } message: {
            Text("Changes from the last half minute may be lost. You will need to reopen this app to boot again.")
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 48, height: 44)
            .contentShape(Rectangle())
    }
}
