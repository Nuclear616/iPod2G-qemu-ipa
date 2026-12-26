import SwiftUI

/// The iOS versions that the user has, and whether they can start.
struct HomePage: View {
    /// Goes to the page with all versions.
    let browse: () -> Void
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary

    private var releases: [Release] {
        Release.all.filter {
            library.has($0, store: fileStore) || library.progress(of: $0, store: fileStore) != nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                pageHeader("iOS QEMU", subtitle: "RUN CLASSIC IOS VERSIONS")
                if fileStore.needsRelaunch {
                    VStack(alignment: .leading, spacing: 10) {
                        panelTitle("REOPEN THE APP", icon: "arrow.clockwise")
                        note("iOS lets the app start one device each time it is opened. Close the app in the app switcher, open it again, and enable JIT.")
                    }.padding(16).background(ClassicPanel())
                } else {
                    jit
                }

                VStack(alignment: .leading, spacing: 16) {
                    panelTitle("MY IOS VERSIONS", icon: "square.stack.3d.up.fill")
                    if releases.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "iphone.gen1").font(.system(size: 38)).foregroundStyle(.white.opacity(0.35))
                            Text("No iOS versions yet").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            Text("Choose one, and the app downloads it and sets it up.")
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    ForEach(releases) { ReleaseRow(release: $0, place: .home) }
                    GlossyButton(title: releases.isEmpty ? "Choose an iOS version" : "Add an iOS version",
                                 icon: "plus.circle.fill", action: browse)
                }.padding(16).background(ClassicPanel())

                VStack(alignment: .leading, spacing: 10) {
                    panelTitle("HOW IT WORKS", icon: "questionmark.circle.fill")
                    step(1, "Get an iOS version. It becomes a device of its own, with its own apps and settings.")
                    step(2, "Enable JIT. The app needs that each time it is opened.")
                    step(3, "Tap Start. For another version, close and reopen the app first.")
                }.padding(16).background(ClassicPanel())
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
        }
    }

    private var jit: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("JIT", icon: "bolt.fill")
            HStack(spacing: 10) {
                Image(systemName: fileStore.jitAvailable ? "checkmark.circle.fill" : "bolt.slash.circle")
                    .font(.system(size: 24)).foregroundStyle(fileStore.jitAvailable ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(fileStore.jitAvailable ? "Ready to start" : "Needed to start a device")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    note(fileStore.jitDescription)
                }
                Spacer(minLength: 4)
                if !fileStore.jitAvailable {
                    Button("Enable") { fileStore.enableJIT() }
                        .font(.system(size: 13, weight: .bold))
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(.orange)
                }
            }
        }.padding(16).background(ClassicPanel())
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(number)").font(.system(size: 13, weight: .heavy)).foregroundStyle(.orange)
            Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
