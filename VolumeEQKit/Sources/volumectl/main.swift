import AudioDevices
import AudioDSP
import AudioTaps
import Foundation

// volumectl — exercises VolumeEQKit from the terminal, without the UI.

let usage = """
volumectl — command-line companion for VolumeEQKit

USAGE
  volumectl devices                                List audio devices
  volumectl default [output|input|system] [UID]    Show or set a default device
  volumectl volume [output|input] [0-100]          Show or set the default device's volume
  volumectl mute [output|input] [on|off|toggle]    Show or change the default device's mute
  volumectl processes                              List Core Audio client processes
  volumectl apps                                   List audio processes grouped by application
  volumectl presets                                List built-in EQ presets
  volumectl eq <preset|file.txt> [sample-rate]     Print a preset's or AutoEq profile's frequency response
  volumectl tap <bundle-id|output> [--volume N] [--eq PRESET] [--balance B] [--device UID] [--monitor]
                                                   Route one app (or everything on the output) through the DSP chain
                                                   until Ctrl-C; --monitor only measures (audio stays untouched)
                                                   (needs System Audio Recording permission for your terminal)
"""

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor
enum CLI {
    static func run(_ arguments: [String]) throws {
        guard let command = arguments.first else {
            print(usage)
            return
        }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "devices": listDevices()
        case "default": try defaultDevice(rest)
        case "volume": try volume(rest)
        case "mute": try mute(rest)
        case "processes": listProcesses()
        case "apps": listApps()
        case "presets": EqualizerPreset.builtIn.forEach { print($0.name) }
        case "eq": try printResponse(rest)
        case "tap": try tap(rest)
        case "help", "-h", "--help": print(usage)
        default: throw CLIError("Unknown command '\(command)'.\n\n\(usage)")
        }
    }

    // MARK: Devices

    static func listDevices() {
        let defaults = Dictionary(uniqueKeysWithValues: DefaultDeviceRole.allCases.compactMap { role in
            (try? AudioSystem.defaultDeviceID(role)).map { (role, $0) }
        })
        for device in AudioSystem.devices() {
            var markers: [String] = []
            if defaults[.output] == device.id { markers.append("default output") }
            if defaults[.input] == device.id { markers.append("default input") }
            if defaults[.systemOutput] == device.id { markers.append("alerts") }
            let rate = device.nominalSampleRate.map { "\(Int($0)) Hz" } ?? "?"
            let volume = (device.volume(.output) ?? device.volume(.input)).map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
            print("\(device.name)\(markers.isEmpty ? "" : "  [\(markers.joined(separator: ", "))]")")
            print("    uid: \(device.uid)")
            print("    \(device.transportType.label) · out \(device.outputChannelCount) ch · in \(device.inputChannelCount) ch · \(rate) · volume \(volume)")
        }
    }

    static func role(_ value: String?) throws -> DefaultDeviceRole {
        switch value ?? "output" {
        case "output": .output
        case "input": .input
        case "system", "alerts": .systemOutput
        default: throw CLIError("Expected output, input or system.")
        }
    }

    static func defaultDevice(_ arguments: [String]) throws {
        let role = try role(arguments.first)
        if arguments.count > 1 {
            guard let device = AudioSystem.device(uid: arguments[1]) else { throw CLIError("No device with UID \(arguments[1]).") }
            try AudioSystem.setDefaultDevice(device.id, for: role)
        }
        guard let device = AudioSystem.defaultDevice(role) else { throw CLIError("No default \(role.rawValue) device.") }
        print("\(role.rawValue): \(device.name) (\(device.uid))")
    }

    static func volume(_ arguments: [String]) throws {
        let role = try role(arguments.first)
        guard let device = AudioSystem.defaultDevice(role) else { throw CLIError("No default \(role.rawValue) device.") }
        if arguments.count > 1 {
            guard let percent = Float(arguments[1]), (0...100).contains(percent) else { throw CLIError("Volume must be 0-100.") }
            try device.setVolume(percent / 100, role.direction)
        }
        guard let value = device.volume(role.direction) else { throw CLIError("\(device.name) has no volume control.") }
        var line = "\(device.name): \(Int((value * 100).rounded()))%"
        if role.direction == .output, let gain = device.hardwareOutputGain() {
            let describe = { (g: Float) in g > 0 ? String(format: "%.1f dB", 20 * log10(g)) : "silent" }
            line += "  (device gain L \(describe(gain.left)) / R \(describe(gain.right)))"
        }
        print(line)
    }

    static func mute(_ arguments: [String]) throws {
        let role = try role(arguments.first)
        guard let device = AudioSystem.defaultDevice(role) else { throw CLIError("No default \(role.rawValue) device.") }
        if arguments.count > 1 {
            let current = device.isMuted(role.direction) ?? false
            let muted = switch arguments[1] {
            case "on": true
            case "off": false
            case "toggle": !current
            default: throw CLIError("Expected on, off or toggle.")
            }
            try device.setMuted(muted, role.direction)
        }
        guard let muted = device.isMuted(role.direction) else { throw CLIError("\(device.name) has no mute control.") }
        print("\(device.name): \(muted ? "muted" : "unmuted")")
    }

    // MARK: Processes

    static func listProcesses() {
        for process in AudioProcessList.all().sorted(by: { $0.pid < $1.pid }) {
            let state = [process.isRunningOutput ? "▶︎ output" : nil, process.isRunningInput ? "● input" : nil]
                .compactMap { $0 }.joined(separator: " ")
            print("[\(process.id)] pid \(process.pid)  \(process.bundleID ?? process.executableName)  \(state)")
        }
    }

    static func listApps() {
        for app in AudioAppResolver.group(AudioProcessList.all()) {
            let state = app.isPlaying ? "▶︎ playing" : "idle"
            print("\(app.name)  (\(app.bundleID))  \(state)  processes: \(app.processObjectIDs.map(String.init).joined(separator: ","))")
        }
    }

    // MARK: DSP

    static func printResponse(_ arguments: [String]) throws {
        guard let name = arguments.first else { throw CLIError("Usage: volumectl eq <preset|file.txt> [sample-rate]") }
        let sampleRate = arguments.count > 1 ? Double(arguments[1]) ?? 48_000 : 48_000
        var settings = EqualizerSettings(isEnabled: true)
        if let preset = EqualizerPreset.named(name) {
            settings.apply(preset)
        } else if FileManager.default.fileExists(atPath: name) {
            settings = try AutoEqImport.parse(String(contentsOfFile: name, encoding: .utf8), name: name)
        } else {
            throw CLIError("Unknown preset or file '\(name)'. Run `volumectl presets`.")
        }
        let mode = settings.isAutoPreampEnabled ? "auto" : "manual"
        print("\(settings.presetName ?? name) @ \(Int(sampleRate)) Hz, \(settings.bands.count) bands, preamp \(String(format: "%.1f", settings.effectivePreamp)) dB (\(mode))")
        for frequency in [20.0, 32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000, 20_000] {
            let db = settings.responseDB(at: frequency, sampleRate: sampleRate)
            let bar = String(repeating: db >= 0 ? "+" : "-", count: min(30, Int(abs(db).rounded())))
            print(String(format: "%7.0f Hz  %+6.2f dB  ", frequency, db) + bar)
        }
    }

    // MARK: Tap

    static func tap(_ arguments: [String]) throws {
        guard let bundleID = arguments.first else { throw CLIError("Usage: volumectl tap <bundle-id> [options]") }
        var parameters = ProcessorParameters()
        var deviceUID: String?
        var mode = ProcessTap.Mode.process
        var index = 1
        func value() throws -> String {
            index += 1
            guard index < arguments.count else { throw CLIError("Missing value for \(arguments[index - 1]).") }
            return arguments[index]
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--volume":
                guard let percent = Double(try value()) else { throw CLIError("--volume expects a number (percent).") }
                parameters.volume = percent / 100
            case "--eq":
                let name = try value()
                guard let preset = EqualizerPreset.named(name) else { throw CLIError("Unknown preset '\(name)'.") }
                var equalizer = EqualizerSettings(isEnabled: true)
                equalizer.apply(preset)
                parameters.equalizers = [equalizer]
            case "--balance":
                guard let balance = Double(try value()) else { throw CLIError("--balance expects -1…1.") }
                parameters.balance = balance
            case "--device":
                deviceUID = try value()
            case "--monitor":
                mode = .monitor
            default:
                throw CLIError("Unknown option \(arguments[index]).")
            }
            index += 1
        }

        guard let output = deviceUID ?? AudioSystem.defaultDevice(.output)?.uid else {
            throw CLIError("No output device.")
        }
        let name: String
        let target: ProcessTap.Target
        if bundleID == "output" {
            guard let ownProcess = AudioProcessList.currentProcessObjectID else { throw CLIError("No own audio object.") }
            name = "output"
            target = .outputDevice(uid: output, excluding: [ownProcess])
        } else {
            guard let app = AudioAppResolver.group(AudioProcessList.all()).first(where: { $0.bundleID == bundleID }) else {
                throw CLIError("No audio client with bundle id \(bundleID). Start playback, then run `volumectl apps`.")
            }
            name = app.name
            // volumectl itself belongs to the terminal app that started it: never tap our own output.
            let own = AudioProcessList.currentProcessObjectID
            let processes = app.processObjectIDs.filter { $0 != own }
            guard !processes.isEmpty else { throw CLIError("\(app.name) has no audio processes besides volumectl.") }
            let source = AudioSystem.defaultDevice(.output).flatMap {
                app.multichannelSource(
                    defaultOutput: $0.id, uid: $0.uid, channelCount: AudioDevice.mainOutputStreamChannelCount($0.id)
                )
            }
            target = .processes(processes, playingTo: source)
        }

        let processor = AudioProcessor(parameters: parameters)
        let tap = ProcessTap(
            name: "volumectl \(name)", target: target, outputDeviceUID: output, processor: processor, mode: mode
        )
        try tap.start()
        print("\(mode == .monitor ? "Monitoring" : "Tapping") \(name) (\(target)) → \(output) at \(Int(tap.sampleRate)) Hz.")
        print("volume \(Int(parameters.volume * 100))%, balance \(parameters.balance), EQ \(parameters.equalizers.first?.presetName ?? "off"). Ctrl-C to stop.")

        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler {
            tap.stop()
            print("\nStopped — \(name) plays normally again.")
            exit(0)
        }
        interrupt.resume()

        var silentSeconds = 0
        let meter = DispatchSource.makeTimerSource(queue: .main)
        meter.schedule(deadline: .now() + 1, repeating: 1)
        meter.setEventHandler {
            let meters = processor.consumeMeters()
            let input = Decibels.fromLinear(Double(meters.input))
            let output = Decibels.fromLinear(Double(meters.output))
            silentSeconds = input.isFinite ? 0 : silentSeconds + 1
            print(input.isFinite
                ? String(format: "in %6.1f dBFS → out %6.1f dBFS", input, output)
                : "in  silent")
            if silentSeconds == 5 {
                print("No audio for 5 s. If the app is playing, grant System Audio Recording to your terminal in System Settings → Privacy & Security.")
            }
        }
        meter.resume()

        withExtendedLifetime((tap, interrupt, meter)) {
            // Run the main run loop (not dispatchMain(), which services the main queue off the main thread
            // and would trip Swift's main-actor checks in the handlers above).
            while true { RunLoop.main.run() }
        }
    }
}

do {
    try CLI.run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
