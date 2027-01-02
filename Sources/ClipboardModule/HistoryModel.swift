import AppKit
import Combine
import ImageIO
import os

public enum HistoryTab: Int, Sendable {
    case recent, pinned

    public var other: HistoryTab { self == .recent ? .pinned : .recent }
}

@MainActor public final class HistoryModel: ObservableObject {
    @Published public var records: [ClipRecord] = [] {
        didSet {
            let identities = Set(records.map(\.identity))
            presentationTabs = presentationTabs.filter { identities.contains($0.key) }
            pendingPins = pendingPins.filter { identities.contains($0.key) }
            if let nearbyID, !records.contains(where: { $0.id == nearbyID }) { self.nearbyID = nil }
            updateSearch()
        }
    }
    @Published public var snippets: [Snippet] = [] { didSet { onSnippetsChange?(); updateSearch() } }
    var onSnippetsChange: (() -> Void)?
    @Published public var query = "" {
        didSet { selectedIndex = 0; nearbyID = nil; updateSearch() }
    }
    @Published public var selectedIndex = 0
    @Published public var tab: HistoryTab = .recent {
        didSet { selectedIndex = 0; nearbyID = nil; onChange?() }
    }
    public static let nearbyRadius = 5
    @Published public private(set) var nearbyID: Int64? {
        didSet { if nearbyID != oldValue { onChange?() } }
    }
    var onChange: (() -> Void)?
    var onFailure: (() -> Void)?
    @Published private var thumbnailRevision = 0
    let store: ClipStore
    let workQueue: DispatchQueue
    private let thumbnails = NSCache<NSString, NSImage>()
    private let failedThumbnails = NSCache<NSString, NSNumber>()
    private var thumbnailRequests = Set<String>()
    var thumbnailsPending: Bool { !thumbnailRequests.isEmpty }

    public init(store: ClipStore, workQueue: DispatchQueue = DispatchQueue(label: "local.pult.clipboard.work", qos: .userInitiated)) {
        self.store = store
        self.workQueue = workQueue
        thumbnails.countLimit = 256
        failedThumbnails.countLimit = 256
    }

    private var presentationTabs: [ClipIdentity: Set<Int>] = [:]
    private var pendingPins: [ClipIdentity: (pinned: Bool, generation: UUID)] = [:]
    private var presentationID: UUID?

    func beginPresentation() {
        guard presentationID == nil else { return }
        presentationTabs.removeAll()
        presentationID = UUID()
    }

    func endPresentation() {
        let session = presentationID
        presentationID = nil
        if !query.isEmpty { query = "" }
        presentationTabs.removeAll()
        if let session {
            let store = store
            workQueue.async { [weak self] in
                do { try store.releasePresentation(session) }
                catch { self?.logStoreFailure() }
            }
        }
        onChange?()
    }

    func togglePin(_ record: ClipRecord) {
        let identity = record.identity
        guard record.expires == nil, records.contains(where: { $0.identity == identity }) else { return }
        if presentationID != nil { presentationTabs[identity, default: []].insert(tab.rawValue) }
        let pinned = !isPinned(record)
        let generation = UUID()
        pendingPins[identity] = (pinned, generation)
        onChange?()
        let store = store
        let session = presentationID
        workQueue.async { [weak self] in
            do {
                try store.setPinned(record, pinned, retainingFor: session)
                let records = try store.list()
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.pendingPins[identity]?.generation == generation { self.pendingPins.removeValue(forKey: identity) }
                    self.records = records
                }
            } catch {
                self?.logStoreFailure()
                let records = try? store.list()
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.pendingPins[identity]?.generation == generation { self.pendingPins.removeValue(forKey: identity) }
                    if let records { self.records = records }
                    else { self.onChange?() }
                    self.onFailure?()
                }
            }
        }
    }

    func isPinned(_ record: ClipRecord) -> Bool { pendingPins[record.identity]?.pinned ?? record.pinned }

    func isPendingUnpin(_ record: ClipRecord) -> Bool {
        tab == .pinned && presentationTabs[record.identity]?.contains(HistoryTab.pinned.rawValue) == true && !isPinned(record)
    }

    private var searchTask: Task<Void, Never>?
    private(set) var searchResult: HistorySearch?
    public var searchPending: Bool { searchTask != nil }
    var effectiveQuery: String { searchResult?.query ?? query }

    // Keep small histories synchronous. Bound both a single record and the total scan.
    private var requiresBackgroundSearch: Bool {
        var budget = 32 * 1024
        for record in records {
            let size = record.text.utf8.count
            budget -= size
            if size > 4000 || budget < 0 { return true }
        }
        for snippet in snippets {
            let size = snippet.title.utf8.count + snippet.text.utf8.count
            budget -= size
            if size > 4000 || budget < 0 { return true }
        }
        return false
    }

    private func updateSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchResult = nil
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            if requiresBackgroundSearch {
                searchTask = Task.detached(priority: .userInitiated) { [weak self, records, snippets] in
                    guard let result = HistorySearch.find(term, records: records, snippets: snippets) else { return }
                    await MainActor.run { [weak self] in
                        // Check after hopping back: the query or the snapshot may have changed.
                        guard let self, !Task.isCancelled else { return }
                        self.searchTask = nil
                        self.searchResult = result
                        self.clampSelection()
                        self.onChange?()
                    }
                }
            } else {
                searchResult = HistorySearch.find(term, records: records, snippets: snippets)
            }
        }
        if !searchPending { clampSelection() }
        onChange?()
    }

    public var filtered: [ClipRecord] { matchingRecords(in: tab) }

    public var pinnedCount: Int {
        records.filter { isPinned($0) && ($0.expires == nil || $0.expires! > Date().timeIntervalSince1970) }.count
    }

    public func matchingRecords(in tab: HistoryTab) -> [ClipRecord] {
        guard !searchPending else { return [] }
        return records.filter { record in
            guard isPinned(record) == (tab == .pinned) || presentationTabs[record.identity]?.contains(tab.rawValue) == true else { return false }
            guard record.expires == nil || record.expires! > Date().timeIntervalSince1970 else { return false }
            return searchResult == nil || searchResult?.clips[record.id] != nil
        }.sorted {
            if $0.used != $1.used { return $0.used > $1.used }
            return $0.id > $1.id
        }
    }

    public var nearbyRecords: [ClipRecord]? {
        guard let nearbyID else { return nil }
        let now = Date().timeIntervalSince1970
        let timeline = records.filter { $0.expires == nil || $0.expires! > now }.sorted {
            if $0.created != $1.created { return $0.created > $1.created }
            return $0.id > $1.id
        }
        guard let index = timeline.firstIndex(where: { $0.id == nearbyID }) else { return nil }
        return Array(timeline[max(0, index - Self.nearbyRadius)...min(timeline.count - 1, index + Self.nearbyRadius)])
    }

    public func showNearby(_ id: Int64) {
        guard records.contains(where: { $0.id == id }) else { return }
        nearbyID = id
    }

    public func closeNearby() { nearbyID = nil }

    public var filteredSnippets: [Snippet] {
        guard let searchResult else { return [] }
        return snippets.filter { searchResult.snippets[$0.id] != nil }
    }

    public func reloadSnippets(completion: (() -> Void)? = nil) {
        let store = store
        workQueue.async { [weak self] in
            do {
                let snippets = try store.snippets()
                DispatchQueue.main.async { self?.snippets = snippets; completion?() }
            } catch {
                self?.logStoreFailure()
                DispatchQueue.main.async { self?.onFailure?(); completion?() }
            }
        }
    }

    public var selected: ClipRecord? {
        let rows = filtered
        return rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil
    }

    func clampSelection() { selectedIndex = min(max(0, selectedIndex), max(0, filtered.count - 1)) }

    func moveSelection(_ delta: Int) {
        selectedIndex = min(max(0, selectedIndex + delta), max(0, filtered.count - 1))
    }

    public func reload() {
        let store = store
        workQueue.async { [weak self] in
            do {
                let records = try store.list()
                DispatchQueue.main.async { self?.records = records }
            } catch {
                self?.logStoreFailure()
                DispatchQueue.main.async { self?.onFailure?() }
            }
        }
    }

    nonisolated private func logStoreFailure() {
        Logger(subsystem: "local.pult", category: "clipboard").error("Clipboard store operation failed")
    }

    func changeSelectedPin() {
        guard let record = selected else { return }
        togglePin(record)
    }

    func deleteSelected() {
        guard let record = selected else { return }
        thumbnails.removeObject(forKey: record.hash as NSString)
        mutate { try $0.delete(id: record.id) }
    }

    func mutate(_ operation: @escaping (ClipStore) throws -> Void) {
        let store = store
        workQueue.async { [weak self] in
            do {
                try operation(store)
                let records = try store.list()
                DispatchQueue.main.async { self?.records = records }
            } catch {
                self?.logStoreFailure()
                DispatchQueue.main.async { self?.onFailure?() }
            }
        }
    }

    public func thumbnail(for record: ClipRecord) -> NSImage? {
        guard record.kind == .image else { return nil }
        let key = record.hash
        if let cached = thumbnails.object(forKey: key as NSString) { return cached }
        guard failedThumbnails.object(forKey: key as NSString) == nil, thumbnailRequests.insert(record.hash).inserted else { return nil }
        let store = store
        workQueue.async { [weak self] in
            let reps = (try? store.representations(id: record.id))?.flatMap { $0 } ?? []
            let rep = reps.first(where: { $0.type == "public.png" }) ?? reps.first(where: { $0.type == "public.tiff" })
            var image: CGImage?
            if let rep, let source = CGImageSourceCreateWithData(rep.data as CFData, nil) {
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
            }
            let result = image
            DispatchQueue.main.async {
                guard let self else { return }
                self.thumbnailRequests.remove(record.hash)
                if let result {
                    self.thumbnails.setObject(NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height)), forKey: key as NSString)
                    self.thumbnailRevision += 1
                    self.onChange?()
                } else {
                    self.failedThumbnails.setObject(true, forKey: key as NSString)
                }
            }
        }
        return nil
    }
}
