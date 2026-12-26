import SwiftUI
import UniformTypeIdentifiers

/// Chooses who enables JIT, and sets that up.
struct JITPage: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var jit: BuiltInJIT
    @State private var isChoosing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("JIT", subtitle: "LETS THE EMULATORS RUN AT FULL SPEED")
                Picker("Who enables it", selection: $jit.method) {
                    Text("Built in").tag(BuiltInJIT.Method.builtIn)
                    Text("StikDebug").tag(BuiltInJIT.Method.stikDebug)
                }
                .pickerStyle(.segmented)
                .padding(4).background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.75)))

                if jit.method == .stikDebug {
                    stikDebug
                } else if let obstacle = jit.obstacle {
                    VStack(alignment: .leading, spacing: 12) {
                        panelTitle("NOT HERE", icon: "exclamationmark.triangle.fill")
                        warning(obstacle)
                    }.padding(16).background(ClassicPanel())
                } else {
                    pairing
                    vpn
                    enabling
                }
                GlossyButton(title: "Done", icon: "checkmark") { dismiss() }
            }.padding(16)
        }
        .background(ClassicBackground().ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { jit.lookForPairing() }
    }

    private var stikDebug: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("STIKDEBUG", icon: "bolt.fill")
            note("StikDebug is another app, which has to be installed and set up. Enable opens it. Come straight back to this app afterwards.")
            if fileStore.jitAvailable {
                done("JIT is on until you close the app")
            } else {
                Button("Enable") { fileStore.enableJIT() }.buttonStyle(.borderedProminent).tint(.orange)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(ClassicPanel())
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("1. PAIR THIS \(BuiltInJIT.device.uppercased())", icon: "link")
            switch jit.pairing {
            case .none:
                if jit.isPaired {
                    done("Paired")
                } else {
                    note("This is needed only once. It makes this \(BuiltInJIT.device) trust the app as if it was a computer. The file for that stays in the app.")
                }
                if let problem = jit.pairingProblem { warning(problem) }
                if BuiltInJIT.canPairHere && !jit.isPaired {
                    GlossyButton(title: "Pair this \(BuiltInJIT.device)", icon: "link") { jit.pair() }
                }
                HStack {
                    if BuiltInJIT.canPairHere && jit.isPaired { Button("Pair again") { jit.pair() } }
                    Button("Choose a pairing file") { isChoosing = true }
                        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.propertyList, .data, .item]) { result in
                            if case let .success(file) = result { jit.importPairing(from: file) }
                        }
                    if jit.isPaired {
                        Button(role: .destructive) { jit.forgetPairing() } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Forget the pairing")
                    }
                }.buttonStyle(.bordered)
                if !jit.isPaired {
                    note(BuiltInJIT.canPairHere
                        ? "If you have a pairing file already, for example from StikDebug, choose it instead."
                        : "Before iOS 27, this takes a computer once: connect the \(BuiltInJIT.device), and make a “remote pairing” file (RPPairing) with idevice_pair. If StikDebug works for you, choose the file that you gave to it.")
                }
            case .starting:
                HStack(spacing: 10) { ProgressView(); note("Starting. Allow the app to use the local network if iOS asks.") }
                stopButton
            case .waiting:
                step(1, "Open Settings → Privacy & Security → Developer Mode, and scroll down.")
                step(2, "Tap “Pair with iOS QEMU”.")
                step(3, "Enter the code that comes as a notification. It is shown here, too.")
                if !jit.canWait {
                    warning("Go there right away: iOS pauses this app about half a minute after you leave it.")
                }
                HStack {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: "App-prefs:")!) }
                        .buttonStyle(.borderedProminent).tint(.orange)
                    stopButton
                }
            case let .code(code):
                note("Enter this code in Settings:")
                Text(code).font(.system(size: 38, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                stopButton
            }
        }
        .font(.system(size: 13, weight: .semibold)).padding(16).background(ClassicPanel())
    }

    private var stopButton: some View {
        Button("Stop") { jit.stopPairing() }.buttonStyle(.bordered)
    }

    private var vpn: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("2. TURN LOCALDEVVPN ON", icon: "network")
            note("This free app lets apps reach the \(BuiltInJIT.device) that they run on. Nothing goes to a server. It has to be on whenever you enable JIT, and you can turn it off afterwards.")
            Button(LocalDevVPN.isInstalled ? "Turn it on" : "Get it from the App Store") { LocalDevVPN.open() }
                .buttonStyle(.bordered)
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(ClassicPanel())
    }

    private var enabling: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("3. ENABLE JIT", icon: "bolt.fill")
            if let stage = jit.stage {
                HStack(spacing: 10) { ProgressView(); note(stage.text) }
                Button("Stop") { jit.stop() }.buttonStyle(.bordered)
            } else if fileStore.jitAvailable {
                done("JIT is on until you close the app")
            } else {
                note("Do this each time that you open the app. The first time, it downloads Apple’s developer files, which takes longer.")
                if let problem = jit.problem { warning(problem) }
                HStack {
                    Button("Enable") { jit.enable() }.buttonStyle(.borderedProminent).tint(.orange).disabled(!jit.isPaired)
                    if jit.problem != nil {
                        Button("Download the files again") { jit.resetDeveloperFiles() }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(ClassicPanel())
    }

    private func done(_ text: String) -> some View {
        Label { Text(text).foregroundStyle(.white) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}
