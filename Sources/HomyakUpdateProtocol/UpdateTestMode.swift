import Foundation

public enum UpdateTestMode {
    public static func idleOverride(info: [String: Any], requested: Bool) -> Bool {
        guard requested, info["HOMYAKLocalUpdateTesting"] as? Bool == true,
              let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              ["http", "https"].contains(url.scheme ?? ""),
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "") else { return false }
        return true
    }
}
