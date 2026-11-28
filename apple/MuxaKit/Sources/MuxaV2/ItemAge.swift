import Foundation

/// How long ago an Inbox item was created, as one short token for its row:
/// `now`, `5m`, `3h`, `yesterday`, `Nov 24`.
public enum ItemAge {
    /// `created` and `now` are Unix seconds. A host clock ahead of the
    /// device's reads as now.
    public static func short(created: Int64, now: Int64, calendar: Calendar = .current) -> String {
        let seconds = max(0, now - created)
        let date = Date(timeIntervalSince1970: TimeInterval(created))
        let today = Date(timeIntervalSince1970: TimeInterval(now))
        if seconds < 60 { return relative(calendar).localizedString(fromTimeInterval: 0) }
        if seconds < 3_600 { return span(TimeInterval(seconds / 60 * 60), unit: .minute, calendar) }
        if seconds < 86_400 { return span(TimeInterval(seconds / 3_600 * 3_600), unit: .hour, calendar) }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: today)
        ).day ?? 0
        if days == 1 { return relative(calendar).localizedString(from: DateComponents(day: -1)) }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: today)
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = calendar.locale
        format.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
        return format.string(from: date)
    }

    /// The full date and time, for the item's detail.
    public static func full(created: Int64, calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = calendar.locale
        format.dateStyle = .medium
        format.timeStyle = .short
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(created)))
    }

    private static func relative(_ calendar: Calendar) -> RelativeDateTimeFormatter {
        let f = RelativeDateTimeFormatter()
        f.calendar = calendar
        f.locale = calendar.locale
        f.dateTimeStyle = .named
        return f
    }

    private static func span(_ interval: TimeInterval, unit: NSCalendar.Unit, _ calendar: Calendar) -> String {
        let f = DateComponentsFormatter()
        f.calendar = calendar
        f.unitsStyle = .abbreviated
        f.allowedUnits = unit
        return f.string(from: interval) ?? ""
    }
}
