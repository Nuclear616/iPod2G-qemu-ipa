import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var showsImages = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("Settings", subtitle: "FOR ALL IOS VERSIONS")
                VStack(alignment: .leading, spacing: 12) {
                    panelTitle("INTERNET", icon: "wifi")
                    note("The devices use the connection of this one. They join their Wi-Fi network “QEMU” by themselves. Only on iPhone OS 2.1.1, choose it in the Wi-Fi settings there once."
                        + "\n\nThe app makes the secure connections for them, with the certificates of today. Old versions of Safari still show many modern websites wrong, or not at all.")
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 12) {
                    panelTitle("JAILBREAK", icon: "shippingbox.fill")
                    Toggle(isOn: $fileStore.installsCydia) {
                        Text("Install Cydia").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                    note("Every version gets Cydia while it is set up. iPhone OS 1 gets Installer, which is older, and whose packages are no longer online. For a version that you have already, delete it and get it again."
                        + "\n\nOn iPhone OS 2.1.1, Cydia is added the next time that it starts."
                        + "\n\nOn iOS 9, Cydia downloads packages, and the app installs them the next time that you start the device. Tweaks do not work there.")
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 12) {
                    panelTitle("SETUP ASSISTANT", icon: "hand.wave.fill")
                    Toggle(isOn: $fileStore.showsSetupAssistant) {
                        Text("Start with “Hello”").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                    note("iOS 7 and later then begin with Apple’s setup assistant, as a new iPhone does. Otherwise they go straight to the Home screen. This counts for versions that you get from now on.")
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 12) {
                    panelTitle("STORAGE", icon: "internaldrive.fill")
                    settingsRow("Free space", value: fileStore.availableStorage)
                    note("Most iOS versions take up 0.5 to 2 GB, and more as you use them. To delete one, tap the trash next to it.")
                    Button("Use my own images of iPhone OS 2.1.1") { showsImages = true }
                        .font(.system(size: 13, weight: .semibold)).buttonStyle(.bordered)
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 12) {
                    panelTitle("ABOUT", icon: "info.circle.fill")
                    settingsRow("iOS QEMU", value: version)
                    settingsRow("Emulator and setup", value: "Light Touch by Sam Henri Gold")
                    settingsRow("iPhone OS 2.1.1", value: "qemu-ios by Martijn de Vos")
                    settingsRow("JIT", value: "StikJIT by StikDebug, idevice by Jackson Coxson")
                    note("Both emulators are versions of QEMU, under the GNU General Public License. The source of this app is on GitHub, in Nuclear616/iPod2G-qemu-ipa.")
                }.padding(16).background(ClassicPanel())
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
        }
        .onAppear { fileStore.refreshAvailableStorage() }
        .sheet(isPresented: $showsImages) { ImagesPage() }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// For those who have images of iPhone OS 2.1.1 of their own, in place of the ones that the app downloads
struct ImagesPage: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var isAddingFiles = false
    @State private var isAddingFolder = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("My Images", subtitle: "IPHONE OS 2.1.1 FOR THE IPOD TOUCH 2G")
                VStack(alignment: .leading, spacing: 11) {
                    panelTitle("NEEDED", icon: "checklist")
                    ForEach(fileStore.bootAssetStatus, id: \.name) { item in
                        HStack {
                            Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            Spacer()
                            Image(systemName: item.found ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.found ? .green : .white.opacity(0.35))
                        }
                    }
                    note("The app copies what you add. What the device saves stays separate, so your images do not change.")
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 13) {
                    panelTitle("FILES", icon: "folder.fill")
                    if fileStore.files.isEmpty { note("No files yet") }
                    ForEach(Array(fileStore.files.enumerated()), id: \.element) { index, file in
                        HStack(spacing: 10) {
                            Text(file.lastPathComponent).font(.system(size: 13)).foregroundStyle(.white).lineLimit(1)
                            Spacer()
                            Button { fileStore.removeFile(at: index) } label: {
                                Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                                    .frame(width: 34, height: 30).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityLabel("Delete \(file.lastPathComponent)")
                        }
                    }
                    if let progress = fileStore.importProgress { ProgressView(value: progress).tint(.orange) }
                    if !fileStore.status.isEmpty { note(fileStore.status) }
                    HStack {
                        // Each on its own view, since a view can only have one of them.
                        Button("Add files") { isAddingFiles = true }
                            .fileImporter(isPresented: $isAddingFiles, allowedContentTypes: [.data, .item],
                                          allowsMultipleSelection: true, onCompletion: add)
                        Button("Add NAND folder") { isAddingFolder = true }
                            .fileImporter(isPresented: $isAddingFolder, allowedContentTypes: [.folder],
                                          allowsMultipleSelection: false, onCompletion: add)
                    }
                    .font(.system(size: 13, weight: .semibold)).buttonStyle(.bordered)
                    .disabled(fileStore.importProgress != nil)
                }.padding(16).background(ClassicPanel())

                GlossyButton(title: "Done", icon: "checkmark") { dismiss() }
            }.padding(16)
        }
        .background(ClassicBackground().ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func add(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(files): fileStore.importFiles(files)
        case let .failure(error): fileStore.status = "Could not open it: \(error.localizedDescription)"
        }
    }
}
