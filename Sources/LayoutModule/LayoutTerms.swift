import Foundation

public enum LayoutTerms {
    public static let englishToRussianPairs: [String: String] = [
        "vs": "мы", ",s": "бы", "pf": "за", "bp": "из", "b[": "их",
        ";t": "же", "tot": "еще", "j,": "об", "dc.": "всю", ",fu": "баг",
        "ye": "ну", "ofc": "щас", "ha": "рф", "yt": "не"
    ]
    public static let words: Set<String> = [
        "md", "ai",
        "2fa", "b2b", "b2c", "b2g", "c2c", "d2c", "p2p", "mp3", "mp4", "h264", "h265",
        "s3", "ec2", "k8s", "i18n", "l10n", "a11y", "2d", "3d", "4k", "8k", "3g", "4g", "5g",
        "html5", "css3", "es6", "ipv4", "ipv6", "utf8", "sha1", "sha256", "md5", "base64", "oauth2",
        "x86", "x64", "arm64", "win32", "w3c", "web3", "y2k", "q1", "q2", "q3", "q4"
    ]
    private static let russianWords: Set<String> = ["мд", "ии"]
    public static func contains(_ word: String, language: LayoutLanguage) -> Bool {
        (language == .english ? words : russianWords).contains(word.lowercased())
    }
}
