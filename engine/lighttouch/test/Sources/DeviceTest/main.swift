// Does what the app does with a device, but on a computer.
//
// DeviceTest setup <catalog> <id> <ipsw> <boot ROMs> <guest tools> <engine> <machines.json> <new device>
//     Sets a device up. engine is a qemu-system-arm of Light Touch's engine, and machines.json the list of its
//     machines as LightTouchDevice prints it. It gets Cydia or Installer from the folder
//     JAILBREAK, and it trusts the certificate authority of the engine in the file AUTHORITY.
// DeviceTest arguments <device> <boot ROMs> <serial log> <machines.json> <root certificates> <authority>
//     Prints the arguments to start it with, one per line.
// DeviceTest repair <the nand folder in a device's changes>
//     Puts the flash of a stopped iPhone or iPod touch 1G in order, as starting it does.
// DeviceTest volumes <device> <new folder>
//     Writes the volumes of a stopped device (2.0 or later) as HFS+ images, to look at its logs and files.

import FirmwareKit
import Foundation
import HostRuntime

let command = Array(CommandLine.arguments.dropFirst())
func url(_ index: Int) -> URL { URL(fileURLWithPath: command[index]) }

func useMachines(_ file: URL) throws {
    struct List: Decodable { var machines: [DeviceInfo] }
    LightTouchDevices.use(try JSONDecoder().decode(List.self, from: Data(contentsOf: file)).machines)
}

switch command.first {
case "setup" where command.count == 9:
    try useMachines(url(7))
    let engine = url(6)
    let device = url(8)
    let work = device.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try await LightTouchDevices.setUp(
        .init(catalog: url(1), id: command[2], ipsw: url(3), bootroms: url(4), guestTools: url(5),
              jailbreak: ProcessInfo.processInfo.environment["JAILBREAK"].map(URL.init(fileURLWithPath:)),
              authority: ProcessInfo.processInfo.environment["AUTHORITY"].map(URL.init(fileURLWithPath:))),
        at: device.appendingPathComponent("base", isDirectory: true), work: work,
        progress: { print(String(format: "%3.0f%% %@", $1 * 100, $0 as NSString)) },
        boot: { run in
            print("boot: \(run.arguments.joined(separator: " "))")
            let process = Process()
            process.executableURL = engine
            // The app calls functions of the engine instead.
            process.arguments = run.arguments.dropFirst() + ["-qmp", "stdio"]
            let commands = Pipe()
            process.standardInput = commands
            try process.run()
            let end = Date().addingTimeInterval(run.timeout)
            var sawStop = false
            var powerdown: Date?
            while process.isRunning, !sawStop, Date() < end {
                Thread.sleep(forTimeInterval: 0.3)
                let log = (try? String(contentsOf: run.serial, encoding: .isoLatin1)) ?? ""
                sawStop = run.stop.map(log.contains) ?? false
                if let request = run.powerdown, powerdown == nil, log.contains(request.marker) {
                    powerdown = Date().addingTimeInterval(request.delay)
                }
                if let time = powerdown, Date() >= time {
                    powerdown = .distantFuture
                    print("boot: asking the device to turn itself off")
                    commands.fileHandleForWriting.write(
                        Data(#"{"execute":"qmp_capabilities"}{"execute":"system_powerdown"}"#.utf8))
                }
            }
            let exited = !process.isRunning
            if !exited { process.terminate() }
            process.waitUntilExit()
            return (exited, sawStop)
        })
    try FileManager.default.removeItem(at: work)
case "arguments" where command.count == 7:
    try useMachines(url(4))
    let arguments = try LightTouchDevices.arguments(
        base: url(1).appendingPathComponent("base", isDirectory: true),
        changes: url(1).appendingPathComponent("changes", isDirectory: true), bootroms: url(2), serial: url(3),
        https: (url(5), url(6)))
    print(arguments.joined(separator: "\n"))
case "repair" where command.count == 2:
    let start = Date()
    print(try N45FTL.repair(nand: url(1)) ? "repaired" : "nothing to do", String(format: "in %.2f s", -start.timeIntervalSinceNow))
case "volumes" where command.count == 3:
    try FileManager.default.createDirectory(at: url(2), withIntermediateDirectories: false)
    for volume in try VolumeRebuild.rebuild(base: url(1).appendingPathComponent("base/nand", isDirectory: true),
                                            overlay: url(1).appendingPathComponent("changes", isDirectory: true),
                                            into: url(2)) {
        print(volume)
    }
default:
    print("See main.swift for the arguments.")
    exit(2)
}
