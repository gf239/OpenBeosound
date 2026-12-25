import Foundation

/// How times are shown: local time in the user's own format, or UTC when "Show times in UTC" is on.
/// The log file always uses UTC (`TimeText.logStamp`), so lines from different machines line up.
enum TimeText {
    static var useUTC: Bool {
        #if DEBUG
        if UICheck.wantsPictures { return true }   // a picture for the README does not show its maker's time zone
        #endif
        return UserDefaults.standard.bool(forKey: "showTimesInUTC")
    }

    private static func utcFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }
    private static func localFormatter(date: DateFormatter.Style, time: DateFormatter.Style) -> DateFormatter {
        let f = DateFormatter()
        f.dateStyle = date
        f.timeStyle = time
        f.timeZone = .autoupdatingCurrent       // follows a Mac that travels while the app runs
        return f
    }
    private static let utcTime = utcFormatter("HH:mm:ss' UTC'")
    private static let utcStamp = utcFormatter("yyyy-MM-dd HH:mm:ss' UTC'")
    private static let localTime = localFormatter(date: .none, time: .medium)
    private static let localStamp = localFormatter(date: .medium, time: .medium)

    /// Time of day, for example "14:03:22" or "2:03:22 PM" (local) / "14:03:22 UTC".
    static func time(_ d: Date = Date()) -> String { (useUTC ? utcTime : localTime).string(from: d) }
    /// Date and time.
    static func stamp(_ d: Date = Date()) -> String { (useUTC ? utcStamp : localStamp).string(from: d) }
    /// Time of day when `d` is today, otherwise date and time.
    static func recent(_ d: Date) -> String {
        var calendar = Calendar.current
        if useUTC { calendar.timeZone = TimeZone(identifier: "UTC")! }
        return calendar.isDate(d, inSameDayAs: Date()) ? time(d) : stamp(d)
    }
    /// For the log file only.
    static func logStamp(_ d: Date = Date()) -> String { utcStamp.string(from: d) }
}
