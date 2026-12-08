import Foundation

/// Version, build number and release date of the running app, from its Info.plist.
///
/// `scripts/bundle-app.sh` stamps the build number (the git commit count) into `CFBundleVersion` and the build time
/// into `VolumeEQReleaseDate` (ISO 8601, UTC). Unbundled `swift run` builds carry neither, so they fall back to
/// the executable's modification date.
struct BuildInfo: Equatable {
    static let releaseDateKey = "VolumeEQReleaseDate"

    var version: String
    var build: String
    /// When this app bundle was built and signed (stamped by bundle-app.sh).
    var releaseDate: Date?
    /// When the executable was last written: the fallback for unbundled builds.
    var executableDate: Date?

    static let current = BuildInfo(bundle: .main)

    init(info: [String: Any], executableDate: Date?) {
        version = info["CFBundleShortVersionString"] as? String ?? "dev"
        build = info["CFBundleVersion"] as? String ?? "0"
        releaseDate = (info[Self.releaseDateKey] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        self.executableDate = executableDate
    }

    init(bundle: Bundle) {
        let executableDate = bundle.executableURL.flatMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        self.init(info: bundle.infoDictionary ?? [:], executableDate: executableDate)
    }
}
