import SwiftUI

@main
struct EmulatorApp: App {
    @StateObject private var fileStore = QEMUFileStore()
    @StateObject private var library = DeviceLibrary()
    @StateObject private var builtInJIT = BuiltInJIT.shared

    var body: some Scene {
        WindowGroup {
            ClassicRootView()
                .environmentObject(fileStore)
                .environmentObject(library)
                .environmentObject(builtInJIT)
                .preferredColorScheme(.dark)
        }
    }
}

/// The pages, or the screen of the device while one runs.
struct ClassicRootView: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @Environment(\.scenePhase) private var scenePhase
    /// Pages can be chosen with the launch argument -page, for test/ui.
    @State private var selectedTab = UserDefaults.standard.integer(forKey: "page")
    private let pageWidth: CGFloat = 560

    var body: some View {
        Group {
            if let engine = fileStore.engine {
                EmulatorScreen(engine: engine)
            } else {
                pages
            }
        }
        .onAppear { fileStore.waitForJIT() }
        .onChange(of: scenePhase) { _, phase in
            fileStore.setInBackground(phase == .background)
            if phase == .active {
                fileStore.waitForJIT()
            } else {
                fileStore.stopWaitingForJIT()
            }
        }
    }

    private var pages: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case 1: VersionsPage()
                case 2: SettingsPage()
                default: HomePage { selectedTab = 1 }
                }
            }
            .frame(maxWidth: pageWidth, maxHeight: .infinity)

            ClassicTabBar(selection: $selectedTab)
                .frame(maxWidth: pageWidth)
        }
        .frame(maxWidth: pageWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClassicBackground().ignoresSafeArea())
        .tint(Color(red: 0.16, green: 0.43, blue: 0.77))
    }
}

struct ClassicBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.84, green: 0.81, blue: 0.73)
            Canvas { context, size in
                for y in stride(from: CGFloat.zero, through: size.height, by: 4) {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(.white.opacity(0.14)), lineWidth: 0.6)
                }
                for x in stride(from: CGFloat.zero, through: size.width, by: 4) {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: .color(Color.black.opacity(0.025)), lineWidth: 0.5)
                }
            }
        }
        .ignoresSafeArea()
    }
}

struct ClassicTabBar: View {
    @Binding var selection: Int
    private let items = [
        ("Home", "house.fill"),
        ("iOS Versions", "square.stack.3d.up.fill"),
        ("Settings", "gearshape.fill")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                Button {
                    selection = index
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: items[index].1)
                            .font(.system(size: 18, weight: .semibold))
                            .symbolVariant(selection == index ? .fill : .none)
                        Text(items[index].0)
                            .font(.system(size: 10, weight: selection == index ? .bold : .medium))
                    }
                    .foregroundStyle(selection == index ? Color.white : Color.white.opacity(0.62))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .background {
            LinearGradient(
                colors: [Color(red: 0.27, green: 0.29, blue: 0.32),
                         Color(red: 0.08, green: 0.09, blue: 0.11),
                         Color(red: 0.02, green: 0.025, blue: 0.035)],
                startPoint: .top, endPoint: .bottom
            )
            .overlay(alignment: .top) {
                Rectangle().fill(LinearGradient(colors: [.white.opacity(0.58), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                    .frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1)
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }
}

/// A big blue button in the style of old iOS versions
struct GlossyButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(LinearGradient(
                    colors: [Color(red: 0.36, green: 0.67, blue: 0.94), Color(red: 0.13, green: 0.42, blue: 0.78),
                             Color(red: 0.06, green: 0.26, blue: 0.57)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 16)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
        }
        .buttonStyle(.plain)
    }
}

struct ClassicPanel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(
                colors: [Color(red: 0.34, green: 0.23, blue: 0.17), Color(red: 0.19, green: 0.12, blue: 0.085), Color(red: 0.27, green: 0.18, blue: 0.13)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay {
                RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0.67, green: 0.48, blue: 0.28).opacity(0.72), lineWidth: 1)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 0.6).padding(4))
            }
            .shadow(color: .black.opacity(0.24), radius: 3, y: 2)
    }
}

struct ClassicPageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 1, y: 1)
            Text(subtitle)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(.white.opacity(0.84))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background {
            LinearGradient(
                colors: [Color(red: 0.39, green: 0.68, blue: 0.91),
                         Color(red: 0.14, green: 0.42, blue: 0.75),
                         Color(red: 0.07, green: 0.27, blue: 0.57)],
                startPoint: .top, endPoint: .bottom
            )
            .overlay {
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { _ in
                        Rectangle().fill(.white.opacity(0.05)).frame(height: 0.5)
                    }
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.7)).frame(height: 0.8) }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.4)).frame(height: 1) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black.opacity(0.28), lineWidth: 1))
        .shadow(color: .black.opacity(0.2), radius: 2, y: 2)
    }
}

extension View {
    func pageHeader(_ title: String, subtitle: String) -> some View {
        ClassicPageHeader(title: title, subtitle: subtitle).padding(.bottom, 4)
    }

    func panelTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Color(red: 0.77, green: 0.65, blue: 0.39))
            Text(title).font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1.6)
                .foregroundStyle(Color(red: 0.83, green: 0.76, blue: 0.59))
            Spacer()
        }
    }

    /// A small explanation below what it is about
    func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One of the things to do, in their order
    func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(number)").font(.system(size: 13, weight: .heavy)).foregroundStyle(.orange)
            Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func settingsRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Text(value).font(.system(size: 11)).foregroundStyle(.white.opacity(0.48)).multilineTextAlignment(.trailing)
        }
    }
}
