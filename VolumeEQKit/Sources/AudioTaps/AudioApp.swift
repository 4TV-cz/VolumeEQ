import AppKit
import CoreAudio

/// One user-facing application and all the audio client processes that belong to it
/// (browsers and Electron apps play audio from helper processes, WebKit apps from WebKit's GPU process).
public struct AudioApp: Identifiable, Hashable, Sendable {
    public var id: String { bundleID }
    /// Bundle identifier of the owning application (or a synthetic `pid.<n>` key for bundle-less tools).
    public let bundleID: String
    public let name: String
    /// PID of the owning application — use it for icons and activation.
    public let pid: pid_t
    public let processes: [AudioProcess]

    public init(bundleID: String, name: String, pid: pid_t, processes: [AudioProcess]) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
        self.processes = processes
    }

    public var isPlaying: Bool { processes.contains(where: \.isRunningOutput) }
    public var isRecording: Bool { processes.contains(where: \.isRunningInput) }
    public var processObjectIDs: [AudioObjectID] { processes.map(\.id).sorted() }
    /// The devices its processes play to (empty while none plays).
    public var outputDeviceIDs: Set<AudioObjectID> { Set(processes.flatMap(\.outputDeviceIDs)) }

    /// The device to name in `ProcessTap.Target.processes(_:playingTo:)`: the default output if it has more than two
    /// channels and the app plays nowhere else (an app that doesn't play yet is expected there).
    ///
    /// Otherwise nil, for a tap that follows the app to any device. That includes the moment the default output
    /// changes: the app is still on the old device, and a tap bound to one device would lose it on the way.
    public func multichannelSource(defaultOutput: AudioObjectID, uid: String, channelCount: Int) -> String? {
        channelCount > 2 && outputDeviceIDs.isSubset(of: [defaultOutput]) ? uid : nil
    }
}

@MainActor
public enum AudioAppResolver {
    /// The application a process is attributed to.
    struct Owner: Equatable {
        let bundleID: String
        let name: String
        let pid: pid_t
    }

    /// Groups audio processes by the application that owns them. The current process is excluded.
    public static func group(_ processes: [AudioProcess], excludingPID ownPID: pid_t = getpid()) -> [AudioApp] {
        let running = NSWorkspace.shared.runningApplications
        var groups: [String: (name: String, pid: pid_t, processes: [AudioProcess])] = [:]

        for process in processes where process.pid != ownPID {
            let owner = owner(of: process, running: running)
            if owner?.pid == ownPID { continue }
            let key = owner?.bundleID ?? process.bundleID ?? "pid.\(process.pid)"
            let name = (owner?.name
                ?? process.bundleID?.split(separator: ".").last.map(String.init)
                ?? process.executableName)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) // e.g. U+200E marks
            groups[key, default: (name, owner?.pid ?? process.pid, [])].processes.append(process)
        }

        return groups
            .map { AudioApp(bundleID: $0.key, name: $0.value.name, pid: $0.value.pid, processes: $0.value.processes) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func owner(of process: AudioProcess, running: [NSRunningApplication]) -> Owner? {
        let direct = NSRunningApplication(processIdentifier: process.pid)

        // 1. A regular (Dock) app playing audio itself.
        if let direct, direct.activationPolicy == .regular, let owner = Owner(direct) {
            return owner
        }
        // 2. Helpers / XPC services (e.g. com.apple.WebKit.GPU) belong to the app responsible for them.
        //    Background agents such as Google Drive are not NSRunningApplications, so fall back to the
        //    .app bundle that contains the responsible process's executable.
        if let responsible = responsiblePID(for: process.pid), responsible != process.pid {
            if let app = NSRunningApplication(processIdentifier: responsible), let owner = Owner(app) {
                return owner
            }
            if let owner = bundleOwner(pid: responsible) {
                return owner
            }
        }
        // 3. Bundle ID prefix, e.g. com.google.Chrome.helper → com.google.Chrome.
        if let bundleID = process.bundleID {
            let match = running
                .filter { app in
                    guard let id = app.bundleIdentifier, app.activationPolicy == .regular else { return false }
                    return bundleID.hasPrefix(id + ".")
                }
                .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
            if let match, let owner = Owner(match) { return owner }
        }
        // 4. A helper inside another app's bundle (…/Foo.app/Contents/Frameworks/Foo Helper.app/…).
        if let owner = bundleOwner(pid: process.pid), owner.bundleID != process.bundleID {
            return owner
        }
        // 5. Accessory / background apps with a bundle.
        if let direct, let owner = Owner(direct) { return owner }
        return nil
    }

    /// The outermost `.app` bundle containing the process's executable, if any.
    static func bundleOwner(pid: pid_t) -> Owner? {
        guard let path = executablePath(pid: pid), let url = outermostAppBundle(forExecutable: path),
              let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier
        else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return Owner(bundleID: bundleID, name: name, pid: pid)
    }

    /// `/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B` → `/Applications/A.app`.
    nonisolated static func outermostAppBundle(forExecutable path: String) -> URL? {
        guard let range = path.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app", isDirectory: true)
    }

    static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `responsibility_get_pid_responsible_for_pid` is private libsystem SPI, looked up at runtime.
    /// Returns nil if the symbol is unavailable. Not suitable for Mac App Store builds.
    static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let function = responsibilityFunction else { return nil }
        let result = function(pid)
        return result > 0 ? result : nil
    }

    private typealias ResponsibilityFunction = @convention(c) (pid_t) -> pid_t
    private static let responsibilityFunction: ResponsibilityFunction? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
    }()
}

extension AudioAppResolver.Owner {
    @MainActor
    init?(_ app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return nil }
        self.init(bundleID: bundleID, name: app.localizedName ?? bundleID, pid: app.processIdentifier)
    }
}
