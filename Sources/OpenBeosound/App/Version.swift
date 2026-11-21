import Foundation

/// Version, build number, commit and build time, read from the app bundle's Info.plist.
/// scripts/build-app.sh writes them there; a binary run outside a bundle (tests, `swift run`)
/// reports itself as a development build.
enum Version {
    static let short = value("CFBundleShortVersionString") ?? "dev"
    static let build = value("CFBundleVersion") ?? "0"
    static let commit = value("OBSCommit") ?? "local"
    static let builtAt = value("OBSBuiltAt") ?? ""

    static var stamp: String {
        builtAt.isEmpty ? "v\(short) · build \(build) (\(commit))"
                        : "v\(short) · build \(build) (\(commit)) · \(builtAt)"
    }

    private static func value(_ key: String) -> String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: key) as? String, !s.isEmpty else { return nil }
        return s
    }
}
