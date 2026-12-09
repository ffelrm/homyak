import AppKit
import Foundation
import HomyakCore
import HomyakSettingsUI

@MainActor func whatsNewChecks() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let feedText = try String(contentsOf: root.appendingPathComponent("Resources/whats-new.txt"), encoding: .utf8)
    let feed = WhatsNewFeed.parse(feedText)
    let info = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/Info.plist")), format: nil) as? [String: Any])
    let version = try require(info["CFBundleShortVersionString"] as? String)
    expectEqual(feed.first?.version, version)
    let heads = feedText.components(separatedBy: .newlines).filter { $0.range(of: #"^\d+\.\d+\.\d+ \d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }
    expectEqual(feed.count, heads.count)
    expectEqual(feed.last?.version, "0.1.0")
    let numbers = feed.map { $0.version.split(separator: ".").compactMap { Int($0) } }
    for (newer, older) in zip(numbers, numbers.dropFirst()) { check(newer.lexicographicallyPrecedes(older) == false && newer != older, "\(newer) \(older)") }
    for (newer, older) in zip(feed, feed.dropFirst()) { check(newer.date >= older.date, newer.version) }
    for release in feed { check(!release.items.isEmpty && release.items.allSatisfy { !$0.hasPrefix("•") }, release.version) }

    let parsed = WhatsNewFeed.parse("0.2.0 2026-12-01\nДва\nТри\n\n0.1.5 2026-13-01\nбез даты\n\n0.1.4 2026-11-30\n\n0.1.0 2026-11-29\r\n  Один  \r\n")
    expectEqual(parsed.map(\.version), ["0.2.0", "0.1.0"])
    expectEqual(parsed.first?.items, ["Два", "Три"])
    expectEqual(parsed.last?.items, ["Один"])

    let utc = Calendar(identifier: .gregorian)
    var components = DateComponents(timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 12, day: 9, hour: 12)
    let ninth = try require(utc.date(from: components))
    components.year = 2027
    expectEqual(WhatsNewFeed.dateText(ninth, now: ninth), "9 декабря")
    expectEqual(WhatsNewFeed.dateText(ninth, now: try require(utc.date(from: components))), "9 декабря 2026")

    func defaults() throws -> UserDefaults {
        let name = "homyak-whats-new-\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
    let fresh = try defaults()
    check(!WhatsNewState(defaults: fresh, currentVersion: "0.3.18", isFreshInstall: true).hasUnseen)
    check(!WhatsNewState(defaults: fresh, currentVersion: "0.3.18", isFreshInstall: false).hasUnseen)
    check(WhatsNewState(defaults: fresh, currentVersion: "0.3.19", isFreshInstall: false).hasUnseen)
    let upgraded = try defaults()
    let state = WhatsNewState(defaults: upgraded, currentVersion: "0.3.18", isFreshInstall: false)
    check(state.hasUnseen)
    state.markSeen()
    check(!state.hasUnseen)
    check(!WhatsNewState(defaults: upgraded, currentVersion: "0.3.18", isFreshInstall: false).hasUnseen)
    let reinstalled = try defaults()
    reinstalled.set("0.3.17", forKey: WhatsNewState.seenKey)
    check(WhatsNewState(defaults: reinstalled, currentVersion: "0.3.18", isFreshInstall: true).hasUnseen)

    let sample = WhatsNewFeed.parse("0.3.18 2026-12-09\nНовое окно\n\n0.3.17 2026-12-08\nФамилии\nЕщё\n\n0.1.0 2026-12-01\nПервая версия\n")
    let text = WhatsNewText.make(releases: sample, currentVersion: "0.3.18", now: ninth).string
    let lines = text.components(separatedBy: "\n")
    expectEqual(lines, ["Что нового в 0.3.18", "•\tНовое окно", "История версий", "0.3.17 · 8 декабря", "•\tФамилии", "•\tЕщё", "0.1.0 · 1 декабря", "•\tПервая версия"])
    let unknown = WhatsNewText.make(releases: sample, currentVersion: "0.4.0", now: ninth).string.components(separatedBy: "\n")
    expectEqual(unknown.first, "История версий")
    expectEqual(unknown.filter { $0.hasPrefix("0.") }.count, 3)
    expectEqual(WhatsNewText.make(releases: Array(sample.prefix(1)), currentVersion: "0.3.18", now: ninth).string, "Что нового в 0.3.18\n•\tНовое окно")

    let real = WhatsNewText.make(releases: feed, currentVersion: version).string
    check(real.hasPrefix("Что нового в \(version)\n"))
    expectEqual(real.components(separatedBy: "\n").filter { $0.hasPrefix(version + " ·") }.count, 0)
    expectEqual(real.components(separatedBy: "\n").filter { $0.range(of: #"^\d+\.\d+\.\d+ · "#, options: .regularExpression) != nil }.count, feed.count - 1)

    let view = WhatsNewView(releases: sample, currentVersion: "0.3.18", now: ninth)
    check(!view.textView.isEditable && view.textView.isSelectable)
    expectEqual(view.textView.string, text)
}
