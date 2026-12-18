import SwiftUI
import UniformTypeIdentifiers

@main
struct iPod2GQEMUApp: App {
    var body: some Scene {
        WindowGroup {
            EmulatorHomeView()
                .preferredColorScheme(.dark)
        }
    }
}

struct EmulatorHomeView: View {
    @State private var showingImporter = false
    @State private var selectedFiles: [URL] = []
    @State private var status = "Engine not connected"

    private let brass = Color(red: 0.77, green: 0.65, blue: 0.39)

    var body: some View {
        ZStack {
            // Warm, textured-looking charcoal backdrop inspired by early iOS hardware.
            LinearGradient(
                colors: [Color(red: 0.19, green: 0.20, blue: 0.22),
                         Color(red: 0.07, green: 0.08, blue: 0.09),
                         Color(red: 0.13, green: 0.14, blue: 0.15)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    header
                    devicePreview
                    firmwarePanel
                    enginePanel
                    footer
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                selectedFiles.append(contentsOf: urls)
                status = "\(selectedFiles.count) file(s) imported"
            case .failure(let error):
                status = "Import error: \(error.localizedDescription)"
            }
        }
    }

    private var header: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "apple.logo")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(
                        LinearGradient(colors: [.white, Color(white: 0.58)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                Text("iPod touch 2G")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2, y: 2)
            }
            Text("N72AP  •  ARMv6  •  CLASSIC MODE")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Color(red: 0.78, green: 0.69, blue: 0.48))
        }
        .padding(.top, 8)
    }

    private var devicePreview: some View {
        VStack(spacing: 0) {
            // Polished black glass bezel with silver rim.
            ZStack {
                RoundedRectangle(cornerRadius: 38)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.72), Color(white: 0.22), Color(white: 0.62)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .shadow(color: .black.opacity(0.75), radius: 14, y: 10)

                RoundedRectangle(cornerRadius: 35)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.12), Color(white: 0.025), Color(white: 0.16)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .padding(3)

                VStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [Color(white: 0.04), Color(white: 0.32), Color(white: 0.04)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 48, height: 5)
                        .padding(.top, 18)

                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LinearGradient(
                                colors: [Color(red: 0.10, green: 0.28, blue: 0.56),
                                         Color(red: 0.18, green: 0.53, blue: 0.77),
                                         Color(red: 0.04, green: 0.16, blue: 0.38)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                        VStack(spacing: 13) {
                            HStack {
                                Text("iPod")
                                    .font(.system(size: 12, weight: .bold))
                                Spacer()
                                Image(systemName: "wifi")
                                Image(systemName: "battery.100")
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.top, 8)

                            Text("Welcome")
                                .font(.system(size: 22, weight: .light, design: .rounded))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                                appTile("Music", icon: "music.note", colors: [.pink, .red])
                                appTile("Photos", icon: "photo", colors: [.yellow, .orange])
                                appTile("Safari", icon: "safari", colors: [.cyan, .blue])
                                appTile("Videos", icon: "play.rectangle.fill", colors: [.indigo, .purple])
                                appTile("Settings", icon: "gearshape.fill", colors: [Color(white: 0.65), Color(white: 0.28)])
                                appTile("Notes", icon: "note.text", colors: [.yellow, .orange])
                                appTile("Clock", icon: "clock.fill", colors: [.white, Color(white: 0.7)])
                                appTile("More", icon: "ellipsis", colors: [.gray, Color(white: 0.25)])
                            }
                            .padding(.horizontal, 14)

                            Spacer(minLength: 0)
                            HStack(spacing: 5) {
                                ForEach(0..<4, id: \.self) { index in
                                    Circle().fill(index == 0 ? .white : .white.opacity(0.35)).frame(width: 4, height: 4)
                                }
                            }
                            .padding(.bottom, 9)
                        }
                    }
                    .frame(height: 260)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.4), lineWidth: 1))
                    .shadow(color: .black.opacity(0.6), radius: 4, y: 3)
                    .padding(.horizontal, 18)

                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [Color(white: 0.48), Color(white: 0.08), Color(white: 0.34)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 66, height: 66)
                            .shadow(color: .black.opacity(0.7), radius: 4, y: 3)
                        Circle()
                            .stroke(Color.white.opacity(0.2), lineWidth: 1)
                            .frame(width: 58, height: 58)
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.white.opacity(0.55), lineWidth: 2)
                            .frame(width: 16, height: 16)
                    }
                    .padding(.bottom, 16)
                }
            }
            .frame(maxWidth: 290)
            .frame(height: 390)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func appTile(_ title: String, icon: String, colors: [Color]) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 39, height: 39)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                           in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 2, y: 2)
            Text(title)
                .font(.system(size: 7, weight: .medium))
                .foregroundStyle(.white)
        }
    }

    private var firmwarePanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            panelHeader("FIRMWARE & STORAGE", icon: "externaldrive.fill")

            if selectedFiles.isEmpty {
                Text("Add the device images needed for a boot attempt.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.65))
            } else {
                ForEach(selectedFiles, id: \.lastPathComponent) { file in
                    HStack(spacing: 9) {
                        Image(systemName: "doc.zipper")
                            .foregroundStyle(brass)
                        Text(file.lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }

            Button { showingImporter = true } label: {
                HStack {
                    Image(systemName: "folder.badge.plus")
                    Text("Import image files")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(glossyButtonGradient)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(panelBackground)
    }

    private var enginePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelHeader("EMULATION", icon: "cpu.fill")

            HStack(spacing: 10) {
                Image(systemName: "bolt.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("QEMU ARM engine")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                    Text("Awaiting iOS bridge and display/input integration")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Text("OFFLINE")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.orange.opacity(0.12), in: Capsule())
            }

            Button {} label: {
                Label("Boot iPod", systemImage: "power")
                    .font(.system(size: 15, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(Color.white.opacity(0.45))
                    .background(LinearGradient(colors: [Color(white: 0.28), Color(white: 0.13)],
                                               startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(true)

            Text(status)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.45))
        }
        .padding(16)
        .background(panelBackground)
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "hammer.fill")
            Text("SKEUOMORPHIC UI • PREVIEW BUILD")
        }
        .font(.system(size: 9, weight: .bold, design: .monospaced))
        .tracking(1.2)
        .foregroundStyle(Color.white.opacity(0.35))
        .padding(.top, 2)
    }

    private func panelHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(brass)
            Text(title)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(1.6)
                .foregroundStyle(Color(red: 0.83, green: 0.76, blue: 0.59))
            Spacer()
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.105)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 6, y: 4)
    }

    private var glossyButtonGradient: LinearGradient {
        LinearGradient(colors: [Color(red: 0.24, green: 0.48, blue: 0.72),
                                Color(red: 0.10, green: 0.25, blue: 0.44)],
                           startPoint: .top, endPoint: .bottom)
    }
}
