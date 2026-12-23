import AppKit
import HomyakCore

public func historyPanelSize(visibleFrame: CGRect) -> CGSize {
    let preferred = CGSize(width: 880, height: 520)
    let width = max(0, visibleFrame.width)
    let height = max(0, visibleFrame.height)
    let maximum = min(1, width * 0.9 / preferred.width, height * 0.9 / preferred.height,
                      sqrt(width * height / (3 * preferred.width * preferred.height)))
    return CGSize(width: preferred.width * maximum, height: preferred.height * maximum)
}

@MainActor public final class HistoryPanelRendering {
    private let panel: HistoryPanel
    private let model: HistoryModel
    public var window: NSWindow { panel }
    public var isReady: Bool { !panel.previewPending && !model.thumbnailsPending }
    public var visibleFrame: CGRect {
        get { panel.visibleFrameForRendering ?? .zero }
        set { panel.visibleFrameForRendering = newValue }
    }

    public init(model: HistoryModel, visibleFrame: CGRect, destinationName: String? = nil, destinationBundleID: String? = nil, onPaste: @escaping ([Int64], Bool) -> Void = { _, _ in }, onCreateSnippet: @escaping (SnippetDraft) -> Void = { _ in }, onCopy: @escaping ([Int64]) -> Void = { _ in }, settings: HomyakSettings = .shared) {
        self.model = model
        panel = HistoryPanel(model: model, settings: settings, paste: { selection, textOnly in
            onPaste(selection.compactMap { if case .clip(let record) = $0 { return record.id }; return nil }, textOnly)
        }, snippet: { _ in }, action: { _, _ in }, createSnippet: onCreateSnippet, copy: { selection in
            onCopy(selection.compactMap { if case .clip(let record) = $0 { return record.id }; return nil })
        })
        panel.rendersOffscreen = true
        panel.visibleFrameForRendering = visibleFrame
        panel.setPasteDestination(name: destinationName, bundleID: destinationBundleID)
        panel.fit(visibleFrame: visibleFrame)
        panel.resetForOpening()
    }

    package func setPasteFocus(_ focus: PasteFocus) { panel.setPasteFocus(focus) }
    package func activateRow(_ row: Int, flags: NSEvent.ModifierFlags = [], single: Bool) {
        panel.activateRow(row, flags: flags, single: single)
    }
    public var screenshotInProgress: Bool { panel.screenshotInProgress }
    public var previewScrollOrigin: NSPoint? { panel.previewScrollOrigin }
    public func appearanceMenu() -> NSMenu { panel.appearanceMenu() }
    public func setRowState(active: Bool, hoveredRow: Int? = nil) {
        panel.activeForRendering = active
        panel.hoveredRowForRendering = hoveredRow
    }
    public func setPointerLocationProvider(_ provider: @escaping () -> NSPoint?, active: Bool = true) {
        panel.setPointerLocationProviderForRendering(provider, active: active)
    }
    public func resignKeyForRendering() { panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel)) }
    public func search(_ query: String) { panel.setSearchQuery(query) }
    public func selectTab(_ tab: HistoryTab) { panel.selectTab(tab) }
    public func resetForOpening() { panel.resetForOpening() }
    public func select(ids: [Int64]) { panel.selectRecords(ids: ids) }
    public func rowMenu() -> NSMenu? { panel.rowMenu() }
    public var rowKeys: [String] { panel.rowKeysForRendering }
    public var selectedRowKeys: [String] { panel.selectedRowKeysForRendering }
    @discardableResult public func handleKeyEvent(_ event: NSEvent) -> Bool { panel.handle(event) }
}
