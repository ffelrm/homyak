import Foundation
import Darwin

public enum VideoDirectoryError: Error, Equatable { case home, downloads }

public struct VideoDirectoryDependencies {
    public var home: () throws -> URL
    public var resolve: (Data) throws -> (url: URL, stale: Bool)
    public var startAccess: (URL) -> Bool
    public var stopAccess: (URL) -> Void
    public var isWritableDirectory: (URL) -> Bool

    public init(home: @escaping () throws -> URL, resolve: @escaping (Data) throws -> (url: URL, stale: Bool),
                startAccess: @escaping (URL) -> Bool, stopAccess: @escaping (URL) -> Void,
                isWritableDirectory: @escaping (URL) -> Bool) {
        self.home = home; self.resolve = resolve; self.startAccess = startAccess
        self.stopAccess = stopAccess; self.isWritableDirectory = isWritableDirectory
    }

    public static var system: Self {
        Self(home: {
            guard let pointer = getpwuid(getuid())?.pointee.pw_dir else { throw VideoDirectoryError.home }
            let home = String(cString: pointer)
            guard !home.isEmpty else { throw VideoDirectoryError.home }
            return URL(fileURLWithPath: home, isDirectory: true)
        }, resolve: { data in
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale)
            return (url, stale)
        }, startAccess: { $0.startAccessingSecurityScopedResource() }, stopAccess: { $0.stopAccessingSecurityScopedResource() }, isWritableDirectory: { url in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue && FileManager.default.isWritableFile(atPath: url.path)
        })
    }
}

public final class VideoDirectoryAccess {
    private let settings: HomyakSettings
    private let dependencies: VideoDirectoryDependencies
    private var scopedDirectory: URL?

    public init(settings: HomyakSettings, dependencies: VideoDirectoryDependencies = .system) {
        self.settings = settings; self.dependencies = dependencies
    }

    public func downloads() throws -> URL {
        try dependencies.home().appendingPathComponent("Downloads", isDirectory: true)
    }

    private func selected() -> URL? {
        guard let data = settings.videoDirectoryBookmark else { return nil }
        guard let result = try? dependencies.resolve(data), !result.stale else {
            settings.resetVideoDirectory(); return nil
        }
        return result.url
    }

    public func directory() throws -> URL {
        release()
        let fallback = try downloads()
        guard let selected = selected() else { return fallback }
        guard dependencies.startAccess(selected) else {
            settings.resetVideoDirectory(); return fallback
        }
        scopedDirectory = selected
        guard dependencies.isWritableDirectory(selected) else {
            release(); settings.resetVideoDirectory(); return fallback
        }
        return selected
    }

    public func acquire(for files: [URL]) {
        release()
        guard let selected = selected() else { return }
        let root = selected.standardizedFileURL.resolvingSymlinksInPath().path
        guard files.contains(where: {
            $0.isFileURL && $0.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }), dependencies.startAccess(selected) else { return }
        scopedDirectory = selected
    }

    public func release() {
        guard let scopedDirectory else { return }
        self.scopedDirectory = nil
        dependencies.stopAccess(scopedDirectory)
    }

    deinit { release() }
}

public extension HomyakSettings {
    static var downloadsDirectory: URL {
        get throws { try VideoDirectoryDependencies.system.home().appendingPathComponent("Downloads", isDirectory: true) }
    }

    var videoDirectory: URL {
        get throws {
            let access = VideoDirectoryAccess(settings: self)
            defer { access.release() }
            return try access.directory()
        }
    }

    func selectVideoDirectory(_ url: URL) throws {
        videoDirectoryBookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resetVideoDirectory() { videoDirectoryBookmark = nil }
}
