import AppKit
import ClipboardModule

@MainActor func historyPresentationChecks() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try require(TimeZone(identifier: "Europe/Kaliningrad"))
    func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) throws -> Date {
        try require(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second)))
    }
    let now = try date(30, 15, 0)
    for (seconds, expected) in [(0.0, "только что"), (59, "только что"), (60, "1 мин назад"), (300, "5 мин назад"), (3599, "59 мин назад")] {
        expectEqual(historyTimeText(now.addingTimeInterval(-seconds), now: now, calendar: calendar), expected)
    }
    expectEqual(historyTimeText(now.addingTimeInterval(1), now: now, calendar: calendar), "только что")
    expectEqual(historyTimeText(try date(30, 14, 0), now: now, calendar: calendar), "сегодня, 14:00")
    expectEqual(historyTimeText(try date(30, 9, 12), now: now, calendar: calendar), "сегодня, 09:12")
    expectEqual(historyTimeText(try date(30, 0, 0), now: now, calendar: calendar), "сегодня, 00:00")
    expectEqual(historyTimeText(try date(29, 18, 40), now: now, calendar: calendar), "вчера, 18:40")
    expectEqual(historyTimeText(try date(28, 11, 5), now: now, calendar: calendar), "28 нояб., 11:05")
    expectEqual(historyTimeText(try date(29, 23, 59, 59), now: try date(30, 0, 0), calendar: calendar), "вчера, 23:59")
    expectEqual(historyTimeText(try date(30, 23, 59), now: try date(31, 0, 1), calendar: calendar), "вчера, 23:59")
    calendar.timeZone = try require(TimeZone(identifier: "America/New_York"))
    expectEqual(historyTimeText(try date(1, 0, 30), now: try date(2, 0, 15), calendar: calendar), "вчера, 00:30")
    for (bytes, expected) in [(0, "0 байт"), (-1, "0 байт"), (1, "1 байт"), (2, "2 байта"), (5, "5 байт"), (11, "11 байт"), (21, "21 байт"), (113, "113 байт"), (1000, "1 КБ"), (6900000, "6,9 МБ"), (1000000000, "1 ГБ")] {
        expectEqual(historySizeText(bytes), expected)
    }
    let finder = historyApplicationName(bundleID: "com.apple.finder")
    check(finder != "Источник неизвестен" && finder != "com.apple.finder" && !finder.isEmpty, "known application has a human name")
    expectEqual(historyApplicationName(bundleID: "invalid.homyak.checks.missing"), "Missing")
    expectEqual(historyApplicationName(bundleID: "invalid.homyak.checks.Telegram"), "Telegram")
    expectEqual(historyApplicationName(bundleID: "invalid.homyak.checks.terminal"), "Terminal")
    expectEqual(historyApplicationName(bundleID: ""), "Источник неизвестен")
    expectEqual(historyApplicationName(bundleID: "  \n"), "Источник неизвестен")
    expectEqual(historyApplicationName(bundleID: nil), "Источник неизвестен")
    expectEqual(historyJoinTitle(count: 3, canJoin: true), "3 записи — вставятся одним текстом")
    expectEqual(historyJoinTitle(count: 1, canJoin: true), "1 запись — вставится одним текстом")
    expectEqual(historyJoinTitle(count: 21, canJoin: true), "21 запись — вставится одним текстом")
    expectEqual(historyJoinTitle(count: 22, canJoin: true), "22 записи — вставятся одним текстом")
    expectEqual(historyJoinTitle(count: 11, canJoin: true), "11 записей — вставятся одним текстом")
    expectEqual(historyJoinTitle(count: 3, canJoin: false), "3 записи — картинки и файлы нельзя склеить")
}
