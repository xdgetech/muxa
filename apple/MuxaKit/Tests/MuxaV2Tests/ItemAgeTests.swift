import Foundation
import Testing

@testable import MuxaV2

/// An Inbox row's age and its detail's full date.
struct ItemAgeTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US")
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// 2026-11-28 15:00 UTC.
    let now: Int64 = 1_795_878_000

    func age(_ secondsAgo: Int64) -> String {
        ItemAge.short(created: now - secondsAgo, now: now, calendar: calendar)
    }

    @Test func theFirstMinuteReadsAsNow() {
        #expect(age(0) == "now")
        #expect(age(59) == "now")
        // A host clock ahead of the device.
        #expect(age(-30) == "now")
    }

    @Test func minutesThenHoursInOneToken() {
        #expect(age(60) == "1m")
        #expect(age(5 * 60 + 59) == "5m")
        #expect(age(59 * 60) == "59m")
        #expect(age(3_600) == "1h")
        #expect(age(3 * 3_600 + 1_799) == "3h")
        #expect(age(86_399) == "23h")
    }

    @Test func olderItemsReadAsYesterdayOrTheDate() {
        // 2026-11-27 09:00, a day and six hours ago.
        #expect(age(30 * 3_600) == "yesterday")
        // 2026-11-24 15:00.
        #expect(age(4 * 86_400) == "Nov 24")
        // 2025-11-28: another year shows it.
        #expect(age(365 * 86_400) == "Nov 28, 2025")
    }

    @Test func theDetailShowsTheDateAndTime() {
        let full = ItemAge.full(created: now - 4 * 86_400, calendar: calendar)
        #expect(full.hasPrefix("Nov 24, 2026"))
        #expect(full.contains("3:00"))
    }
}
