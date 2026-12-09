import Foundation

public struct WhatsNewRelease: Equatable, Sendable {
    public let version: String
    public let date: Date
    public let items: [String]

    public init(version: String, date: Date, items: [String]) {
        self.version = version
        self.date = date
        self.items = items
    }
}

public enum WhatsNewFeed {
    public static let resourceName = "whats-new"

    private static func formatter(_ format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }

    public static func parse(_ text: String) -> [WhatsNewRelease] {
        let dates = formatter("yyyy-MM-dd", locale: "en_US_POSIX")
        var releases: [WhatsNewRelease] = []
        var lines: [String] = []
        func flush() {
            defer { lines = [] }
            guard lines.count > 1 else { return }
            let head = lines[0].split(separator: " ")
            guard head.count == 2, let date = dates.date(from: String(head[1])) else { return }
            releases.append(WhatsNewRelease(version: String(head[0]), date: date, items: Array(lines.dropFirst())))
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { flush() } else { lines.append(trimmed) }
        }
        flush()
        return releases
    }

    public static func load(bundle: Bundle = .main) -> [WhatsNewRelease] {
        guard let url = bundle.url(forResource: resourceName, withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }

    public static func dateText(_ date: Date, now: Date = Date()) -> String {
        let year = formatter("y", locale: "ru_RU")
        let sameYear = year.string(from: date) == year.string(from: now)
        return formatter(sameYear ? "d MMMM" : "d MMMM y", locale: "ru_RU").string(from: date)
    }
}

public final class WhatsNewState {
    public static let seenKey = "whatsNewSeenVersion"
    public let currentVersion: String
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, currentVersion: String, isFreshInstall: Bool) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        if isFreshInstall && defaults.string(forKey: Self.seenKey) == nil {
            defaults.set(currentVersion, forKey: Self.seenKey)
        }
    }

    public var hasUnseen: Bool { defaults.string(forKey: Self.seenKey) != currentVersion }

    public func markSeen() { defaults.set(currentVersion, forKey: Self.seenKey) }
}
