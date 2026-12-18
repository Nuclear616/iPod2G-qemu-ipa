import SwiftUI
import UniformTypeIdentifiers

@main
struct iPod2GQEMUApp: App {
    var body: some Scene {
        WindowGroup { EmulatorHomeView() }
    }
}

struct EmulatorHomeView: View {
    @State private var showingImporter = false
    @State private var selectedFiles: [URL] = []
    @State private var status = "QEMU backend not integrated"

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Image(systemName: "device.phone.portrait")
                    .font(.system(size: 64))
                    .foregroundStyle(.red)
                Text("iPod touch 2G").font(.largeTitle.bold())
                Text("N72AP • ARMv6").font(.headline).foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 12) {
                    Label("Firmware & storage files", systemImage: "externaldrive").font(.headline)
                    if selectedFiles.isEmpty {
                        Text("Import your NAND, NOR, BootROM, or disk image files.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(selectedFiles, id: \.lastPathComponent) { file in
                            Label(file.lastPathComponent, systemImage: "doc")
                                .lineLimit(1)
                        }
                    }
                    Button("Import files") { showingImporter = true }
                        .buttonStyle(.borderedProminent).tint(.red)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

                Button {
                    status = "QEMU engine integration is still pending."
                } label: {
                    Label("Start emulation", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(true)

                Text(status).font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .navigationTitle("iPod2G QEMU")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.data, .item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    selectedFiles.append(contentsOf: urls)
                    status = "\(selectedFiles.count) file(s) selected"
                case .failure(let error):
                    status = "Import error: \(error.localizedDescription)"
                }
            }
        }
    }
}
