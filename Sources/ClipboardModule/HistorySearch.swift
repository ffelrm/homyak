import Foundation

/// A snapshot of hits for both tabs. Keep offsets, never a second copy of the history.
struct HistorySearch: Sendable {
    let query: String
    var clips: [Int64: [NSRange]] = [:]
    var snippets: [Int64: [NSRange]] = [:]

    static func find(_ query: String, records: [ClipRecord], snippets: [Snippet]) -> HistorySearch? {
        guard let exact = scan(query, records: records, snippets: snippets) else { return nil }
        guard exact.clips.isEmpty, exact.snippets.isEmpty, query.contains(where: \.isLetter) else { return exact }
        let alternate = correctedLayout(query)
        guard alternate != query else { return exact }
        guard let fallback = scan(alternate, records: records, snippets: snippets) else { return nil }
        return fallback.clips.isEmpty && fallback.snippets.isEmpty ? exact : fallback
    }

    private static func scan(_ query: String, records: [ClipRecord], snippets: [Snippet]) -> HistorySearch? {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func matches(_ text: String, title: String? = nil) -> [NSRange]? {
            let body = text as NSString
            var hits: [NSRange] = []
            for word in words {
                if Task.isCancelled { return nil }
                if let title, title.range(of: word, options: options) != nil { continue }
                let range = body.range(of: word, options: options)
                guard range.location != NSNotFound else { return nil }
                hits.append(range)
            }
            return hits
        }

        var result = HistorySearch(query: query)
        let now = Date().timeIntervalSince1970
        for record in records {
            if Task.isCancelled { return nil }
            if let expires = record.expires, expires <= now { continue }
            if let hits = matches(record.text) { result.clips[record.id] = hits }
        }
        for snippet in snippets {
            if Task.isCancelled { return nil }
            if let hits = matches(snippet.text, title: snippet.title) { result.snippets[snippet.id] = hits }
        }
        return result
    }
}
