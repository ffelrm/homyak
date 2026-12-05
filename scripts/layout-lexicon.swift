import AppKit
import CryptoKit

enum LexiconError: Error {
    case usage
    case directory(String)
    case spelling(String)
}

do {
    var minimum = 3
    var exclusions: [String] = []
    var folders: [String] = []
    var namesFolders: [String] = []
    var extras: [String] = []
    var capitalizedLimit: Double?
    var surnameLimit: Double?
    var dropKnown = false
    var arguments = Array(CommandLine.arguments.dropFirst())
    while !arguments.isEmpty {
        let argument = arguments.removeFirst()
        switch argument {
        case "--min":
            guard !arguments.isEmpty, let value = Int(arguments.removeFirst()), value > 0 else { throw LexiconError.usage }
            minimum = value
        case "--exclude":
            guard !arguments.isEmpty else { throw LexiconError.usage }
            let path = arguments.removeFirst()
            guard !path.isEmpty else { throw LexiconError.usage }
            exclusions.append(path)
        case "--drop-capitalized":
            guard !arguments.isEmpty, let value = Double(arguments.removeFirst()), value.isFinite, value >= 0, value <= 1 else { throw LexiconError.usage }
            capitalizedLimit = value
        case "--drop-surnames":
            guard !arguments.isEmpty, let value = Double(arguments.removeFirst()), value.isFinite, value >= 0, value <= 1 else { throw LexiconError.usage }
            surnameLimit = value
        case "--drop-known":
            dropKnown = true
        case "--drop-names-from":
            guard !arguments.isEmpty else { throw LexiconError.usage }
            namesFolders.append(arguments.removeFirst())
        case "--extra":
            guard !arguments.isEmpty else { throw LexiconError.usage }
            extras.append(arguments.removeFirst())
        default:
            guard !argument.hasPrefix("--") else { throw LexiconError.usage }
            folders.append(argument)
        }
    }
    guard !folders.isEmpty else { throw LexiconError.usage }
    let code = try NSRegularExpression(pattern: #"(?s)(`+).*?\1"#)
    let urls = try NSRegularExpression(pattern: #"(?:[a-z][a-z0-9+.-]*://|mailto:|www\.)[^\s<>`]+"#, options: .caseInsensitive)
    let tokens = try NSRegularExpression(pattern: #"(?<!\p{L})(?:[а-яё]{2,}|[a-z]{2,})(?!\p{L})"#, options: .caseInsensitive)
    func word(_ text: String) -> Bool {
        let lower = text.lowercased()
        return !lower.isEmpty && (lower.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 } || lower.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) })
    }
    func files(in folder: String, excluding: [String]) throws -> [URL] {
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        guard (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw LexiconError.directory(folder) }
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { _, error in
            enumerationError = error
            return false
        }) else { throw LexiconError.directory(folder) }
        var result: [URL] = []
        for case let file as URL in enumerator {
            let relative = String(file.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let excluded = excluding.contains { path in
                if path.hasPrefix("/") { return file.path == path || file.path.hasPrefix(path + "/") }
                let part = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return ("/" + relative + "/").contains("/" + part + "/")
            }
            if excluded { enumerator.skipDescendants(); continue }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if values.isRegularFile == true { result.append(file.standardizedFileURL) }
        }
        if let enumerationError { throw enumerationError }
        return result
    }
    var excludedNames = Set<String>()
    func nameValue(_ text: String) -> String {
        var value = ""
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                value.append(character)
                escaped = false
                continue
            }
            if quote == "\"" && character == "\\" {
                escaped = true
            } else if character == "\"" || character == "'" {
                if quote == character { quote = nil }
                else if quote == nil { quote = character }
            } else if character == "#" && quote == nil {
                break
            }
            value.append(character)
        }
        return value.trimmingCharacters(in: .whitespaces)
    }
    func addNameParts(_ text: String) {
        for part in nameValue(text).components(separatedBy: CharacterSet(charactersIn: "-_ .\"'[],\t")) where word(part) {
            excludedNames.insert(part.lowercased())
        }
    }
    for folder in namesFolders {
        for file in try files(in: folder, excluding: []) {
            for token in file.deletingPathExtension().lastPathComponent.components(separatedBy: CharacterSet(charactersIn: "-_ .")) where word(token) {
                excludedNames.insert(token.lowercased())
            }
            guard file.pathExtension == "md" else { continue }
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
                  let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) else { continue }
            var nameList = false
            var flowList = false
            for line in lines[1..<end] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if flowList {
                    let value = nameValue(trimmed)
                    addNameParts(value)
                    if value.contains("]") { flowList = false }
                    continue
                }
                if nameList && trimmed.hasPrefix("- ") {
                    addNameParts(String(trimmed.dropFirst(2)))
                    continue
                }
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                guard line.first?.isWhitespace == false else { continue }
                nameList = false
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { continue }
                let key = pair[0].trimmingCharacters(in: .whitespaces)
                guard key == "name" || key == "aliases" else { continue }
                let value = nameValue(String(pair[1]))
                addNameParts(value)
                nameList = value.isEmpty
                flowList = value.hasPrefix("[") && !value.contains("]")
            }
        }
    }
    let endings = Set("аяьйay")
    let excludedStems = Set(excludedNames.compactMap { name -> String? in
        let stem = name.last.map { endings.contains($0) } == true ? String(name.dropLast()) : name
        return stem.count >= 4 ? stem : nil
    })
    func excludedName(_ token: String) -> Bool {
        if excludedNames.contains(token) { return true }
        var prefix = ""
        for (index, character) in token.enumerated() {
            prefix.append(character)
            if index >= 3 && excludedStems.contains(prefix) { return true }
        }
        return false
    }
    var markdown = Set<URL>()
    for folder in folders {
        markdown.formUnion(try files(in: folder, excluding: exclusions).filter { $0.pathExtension == "md" })
    }
    var frequencies: [String: Int] = [:]
    var capitalized: [String: Int] = [:]
    for file in markdown {
        var text = try String(contentsOf: file, encoding: .utf8)
        for expression in [code, urls] {
            text = expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        for match in tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let original = String(text[range])
            let lower = original.lowercased()
            guard word(lower) else { continue }
            frequencies[lower, default: 0] += 1
            if original.first?.isUppercase == true { capitalized[lower, default: 0] += 1 }
        }
    }
    let capitalizedNames = Set(frequencies.keys.filter { token in
        guard let limit = capitalizedLimit else { return false }
        return Double(capitalized[token, default: 0]) / Double(frequencies[token, default: 1]) >= limit
    })
    let surnameEndings = ["ов", "ев", "ёв", "ин", "ын", "ова", "ева", "ёва", "ина", "ына", "ову", "еву", "ину", "ым", "ой", "ого", "ому",
                          "ский", "ская", "цкий", "цкая", "енко", "ук", "юк", "ович", "евич", "овна", "евна"]
    func surname(_ token: String) -> Bool {
        guard let limit = surnameLimit, token.unicodeScalars.allSatisfy({ (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }),
              surnameEndings.contains(where: { token.hasSuffix($0) }) else { return false }
        return Double(capitalized[token, default: 0]) / Double(max(frequencies[token, default: 1], 1)) >= limit
    }
    let checker = NSSpellChecker.shared
    var spellingLanguages: [Bool: String] = [:]
    if dropKnown {
        for (latin, prefix) in [(true, "en"), (false, "ru")] {
            guard let language = checker.availableLanguages.first(where: { $0.hasPrefix(prefix) }) else { throw LexiconError.spelling(prefix) }
            spellingLanguages[latin] = language
        }
    }
    func known(_ token: String) -> Bool {
        guard let language = spellingLanguages[token.unicodeScalars.allSatisfy({ $0.isASCII })] else { return false }
        return [token, token.prefix(1).uppercased() + token.dropFirst()].contains { form in
            checker.checkSpelling(of: form, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }
    var extraTokens = Set<String>()
    for path in extras {
        for line in try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline) {
            let token = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard word(token) else { continue }
            extraTokens.insert(token)
            frequencies[token] = max(frequencies[token, default: 0], minimum)
        }
    }
    var fingerprints: [UInt64: Int] = [:]
    for (token, count) in frequencies where count >= minimum && !excludedName(token) && (extraTokens.contains(token) || !capitalizedNames.contains(token)) && !surname(token) && !known(token) {
        let fingerprint = SHA256.hash(data: Data(("homyak-lexicon:" + token).utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let sum = fingerprints[fingerprint, default: 0].addingReportingOverflow(count)
        fingerprints[fingerprint] = sum.overflow ? Int.max : sum.partialValue
    }
    for fingerprint in fingerprints.keys.sorted() {
        let hex = String(fingerprint, radix: 16)
        print(String(repeating: "0", count: 16 - hex.count) + hex + "\t" + String(fingerprints[fingerprint, default: 0]))
    }
} catch {
    FileHandle.standardError.write(Data("layout-lexicon: \(error)\nUsage: swift scripts/layout-lexicon.swift --min 3 [--exclude <subpath>]... [--drop-capitalized <fraction>] [--drop-surnames <fraction>] [--drop-known] [--drop-names-from <folder>] [--extra <file>] <folder>...\n".utf8))
    exit(2)
}
