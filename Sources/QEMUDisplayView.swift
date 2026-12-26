import SwiftUI
import UIKit

/// Shows the guest's panel and forwards touches to it.
struct GuestScreen: UIViewRepresentable {
    let engine: GuestEngine
    /// Called once, on the main thread, when the first frame is on screen.
    var onFirstFrame: () -> Void = {}

    func makeUIView(context: Context) -> GuestScreenView {
        let view = GuestScreenView(engine: engine)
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

/// The engine keeps the newest picture. This view checks it on every screen
/// refresh and only redraws if it has changed.
final class GuestScreenView: UIView {
    var onFirstFrame: () -> Void = {}

    private var displayLink: CADisplayLink?
    private var shownSequence: UInt64 = 0
    private let engine: GuestEngine
    private var guestSize: CGSize
    /// The iPad's panel is mounted on its side, with the top of the device at its left edge.
    private let isTurned: Bool
    private let screenLayer = CALayer()
    /// The fingers that the guest knows of, at most as many as the engine can follow.
    private var fingers: [UITouch?]

    init(engine: GuestEngine) {
        self.engine = engine
        guestSize = engine.panelSize
        isTurned = guestSize.width > guestSize.height
        fingers = Array(repeating: nil, count: engine.fingers)
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = engine.fingers > 1
        isAccessibilityElement = true
        accessibilityLabel = "Emulated display"
        accessibilityTraits = .allowsDirectInteraction
        screenLayer.isOpaque = true
        screenLayer.contentsGravity = .resize
        screenLayer.magnificationFilter = .linear
        screenLayer.minificationFilter = .trilinear
        // A new picture must replace the old one at once, without a crossfade.
        screenLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        if isTurned { screenLayer.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2)) }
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
        for finger in fingers.indices { end(finger) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = guestRect
        screenLayer.position = CGPoint(x: rect.midX, y: rect.midY)
        screenLayer.bounds.size = isTurned ? CGSize(width: rect.height, height: rect.width) : rect.size
    }

    /// The guest picture, centred and as large as fits without distortion.
    private var guestRect: CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let upright = isTurned ? CGSize(width: guestSize.height, height: guestSize.width) : guestSize
        let scale = min(bounds.width / upright.width, bounds.height / upright.height)
        let size = CGSize(width: upright.width * scale, height: upright.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    fileprivate func refresh() {
        guard let frame = engine.frame(after: shownSequence) else { return }
        let isFirst = shownSequence == 0
        shownSequence = frame.sequence
        let size = CGSize(width: frame.image.width, height: frame.image.height)
        if size != guestSize {
            guestSize = size
            setNeedsLayout()
        }
        screenLayer.contents = frame.image
        if isFirst { onFirstFrame() }
    }

    // MARK: Touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where guestRect.contains(touch.location(in: self)) {
            guard let finger = fingers.firstIndex(where: { $0 == nil }) else { return }
            fingers[finger] = touch
            send(finger, LIGHTTOUCH_TOUCH_BEGAN)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for (finger, touch) in fingers.enumerated() {
            if let touch, touches.contains(touch) { send(finger, LIGHTTOUCH_TOUCH_MOVED) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for (finger, touch) in fingers.enumerated() {
            if let touch, touches.contains(touch) { end(finger) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func end(_ finger: Int) {
        guard fingers[finger] != nil else { return }
        send(finger, LIGHTTOUCH_TOUCH_ENDED)
        fingers[finger] = nil
    }

    private func send(_ finger: Int, _ phase: lighttouch_touch_phase) {
        let rect = guestRect
        guard let touch = fingers[finger], rect.width > 0, rect.height > 0 else { return }
        let point = touch.location(in: self)
        // Drags may run past the edge of the panel.
        let x = min(max((point.x - rect.minX) / rect.width, 0), 1)
        let y = min(max((point.y - rect.minY) / rect.height, 0), 1)
        engine.send(phase, finger: finger, x: isTurned ? y : x, y: isTurned ? 1 - x : y)
    }
}

private final class DisplayLinkProxy: NSObject {
    private weak var view: GuestScreenView?
    init(_ view: GuestScreenView) { self.view = view }
    @objc func tick() { view?.refresh() }
}

/// The click of a real button, made by the phone's haptic engine: one when it goes down and a lighter one when it
/// comes back up. A device without that engine, such as an iPad, does nothing.
@MainActor
private enum ButtonClick {
    private static let engine = UIImpactFeedbackGenerator(style: .rigid)

    /// Wakes the haptic engine, so that the next click comes without a delay.
    static func prepare() { engine.prepare() }

    static func play(down: Bool) {
        engine.impactOccurred(intensity: down ? 1 : 0.6)
        engine.prepare()
    }
}

/// A hardware button which stays pressed for as long as the finger is down, so
/// that long presses (power off, icon rearranging) work as on the device.
@MainActor
struct HardwareButton<Label: View>: View {
    let engine: GuestEngine
    let button: qemu_ios_button
    let name: String
    /// Whether it can be felt.
    var clicks = false
    @ViewBuilder let label: () -> Label
    @State private var isPressed = false

    var body: some View {
        label()
            .opacity(isPressed ? 0.55 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in setPressed(true) }
                .onEnded { _ in setPressed(false) })
            .onAppear { if clicks { ButtonClick.prepare() } }
            .onDisappear { setPressed(false) }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                engine.send(button, down: true)
                engine.send(button, down: false)
            }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        engine.send(button, down: pressed)
        if clicks { ButtonClick.play(down: pressed) }
    }
}

/// The running device: full screen, with its hardware buttons.
struct EmulatorScreen: View {
    let engine: GuestEngine
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var hasPicture = false
    @State private var confirmingStop = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_POWER, name: "Sleep/Wake") { icon("power") }
                HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_VOLUME_DOWN, name: "Volume down") { icon("speaker.minus.fill") }
                HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_VOLUME_UP, name: "Volume up") { icon("speaker.plus.fill") }
                Spacer()
                Button { fileStore.setPaused(!fileStore.isPaused) } label: {
                    icon(fileStore.isPaused ? "play.fill" : "pause.fill")
                }
                .accessibilityLabel(fileStore.isPaused ? "Resume" : "Pause")
                Button { confirmingStop = true } label: { icon("xmark") }
                    .accessibilityLabel("Stop the device")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)

            GuestScreen(engine: engine) { hasPicture = true }
                .overlay {
                    if !hasPicture {
                        VStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("Starting…").font(.footnote).foregroundStyle(.white.opacity(0.7))
                        }
                    } else if fileStore.isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(.black.opacity(0.7), in: Capsule())
                    }
                }

            HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_HOME, name: "Home", clicks: true) {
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
        .confirmationDialog("Stop the device?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { fileStore.stopBoot() }
        } message: {
            Text("Changes from the last half minute may be lost.")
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
