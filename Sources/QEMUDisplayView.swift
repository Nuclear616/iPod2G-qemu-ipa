import SwiftUI
import UIKit

/// Native 320×480 guest display surface. QEMU's display backend must call
/// qemu_ios_display_frame() with tightly packed 32-bit BGRA pixels.
@MainActor
final class QEMUDisplayModel: ObservableObject {
    static let shared = QEMUDisplayModel()

    @Published private(set) var image: UIImage?
    @Published private(set) var guestWidth = 320
    @Published private(set) var guestHeight = 480
    @Published private(set) var frameCount: UInt64 = 0

    private init() {}

    func presentBGRA(_ bytes: Data, width: Int, height: Int, bytesPerRow: Int) {
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              bytes.count >= bytesPerRow * height else { return }
        let provider = CGDataProvider(data: bytes as CFData)
        guard let provider,
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)
                    .union(.byteOrder32Little),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return }
        guestWidth = width
        guestHeight = height
        image = UIImage(cgImage: cgImage)
        frameCount &+= 1
    }
}

/// C/QEMU display glue can forward framebuffer snapshots through this stable
/// symbol. The producer must pass BGRA pixels and keep the buffer alive for
/// the duration of the call; this function copies them before returning.
@_cdecl("qemu_ios_display_frame")
public func qemuIOSDisplayFrame(_ pixels: UnsafePointer<UInt8>?,
                                _ width: Int32,
                                _ height: Int32,
                                _ bytesPerRow: Int32) {
    guard let pixels, width > 0, height > 0, bytesPerRow >= width * 4 else { return }
    let size = Int(bytesPerRow) * Int(height)
    let frame = Data(bytes: pixels, count: size)
    Task { @MainActor in
        QEMUDisplayModel.shared.presentBGRA(
            frame,
            width: Int(width),
            height: Int(height),
            bytesPerRow: Int(bytesPerRow)
        )
    }
}

struct QEMUDisplayView: View {
    @ObservedObject private var display = QEMUDisplayModel.shared
    let isRunning: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let image = display.image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "display")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(isRunning ? "Waiting for QEMU framebuffer" : "Guest display offline")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("320 × 480 • BGRA")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .frame(maxWidth: 240)
            .overlay(Rectangle().stroke(Color.black.opacity(0.75), lineWidth: 5))
            .shadow(color: .black.opacity(0.3), radius: 5, y: 3)

            HStack {
                Text("\(display.guestWidth)×\(display.guestHeight)")
                Spacer()
                Text("FRAME \(display.frameCount)")
            }
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Emulated iPod touch display")
    }
}
