import AppKit
import HomyakCore

public enum WhatsNewText {
    public static let historyTitle = "История версий"

    public static func title(currentVersion: String) -> String { "Что нового в \(currentVersion)" }

    public static func make(releases: [WhatsNewRelease], currentVersion: String, now: Date = Date()) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 13)
        func paragraph(before: CGFloat, after: CGFloat, bullet: Bool = false) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = before
            style.paragraphSpacing = after
            style.lineSpacing = 2
            if bullet {
                style.tabStops = [NSTextTab(textAlignment: .left, location: 14)]
                style.defaultTabInterval = 14
                style.headIndent = 14
            }
            return style
        }
        func append(_ string: String, font: NSFont, color: NSColor = .labelColor, style: NSParagraphStyle) {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        func items(_ release: WhatsNewRelease) {
            for item in release.items { append("•\t" + item, font: body, style: paragraph(before: 0, after: 4, bullet: true)) }
        }
        var history = releases
        if let current = releases.first, current.version == currentVersion {
            history.removeFirst()
            append(title(currentVersion: currentVersion), font: .systemFont(ofSize: 20, weight: .bold), style: paragraph(before: 0, after: 10))
            items(current)
        }
        guard !history.isEmpty else { return text }
        append(historyTitle, font: .systemFont(ofSize: 15, weight: .semibold), style: paragraph(before: text.length > 0 ? 22 : 0, after: 2))
        for release in history {
            append("\(release.version) · \(WhatsNewFeed.dateText(release.date, now: now))", font: .systemFont(ofSize: 13, weight: .semibold), color: .secondaryLabelColor, style: paragraph(before: 12, after: 4))
            items(release)
        }
        return text
    }
}

@MainActor public final class WhatsNewView: NSScrollView {
    public let textView: NSTextView

    public init(releases: [WhatsNewRelease], currentVersion: String, now: Date = Date()) {
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 560))
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 560))
        hasVerticalScroller = true
        drawsBackground = false
        borderType = .noBorder
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 22, height: 20)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textStorage?.setAttributedString(WhatsNewText.make(releases: releases, currentVersion: currentVersion, now: now))
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }
}
