import Foundation
import HomyakCore

package final class VideoHistoryFileAccess {
    private let settings: HomyakSettings
    private let dependencies: VideoDirectoryDependencies
    package init(settings: HomyakSettings, dependencies: VideoDirectoryDependencies = .system) {
        self.settings = settings; self.dependencies = dependencies
    }

    package func withAccess<T>(to representations: [[Representation]], _ operation: () throws -> T) rethrows -> T {
        let files = representations.flatMap { $0 }.compactMap { representation -> URL? in
            guard representation.type == "public.file-url", let raw = String(data: representation.data, encoding: .utf8),
                  let url = URL(string: raw), url.isFileURL else { return nil }
            return url
        }
        let access = VideoDirectoryAccess(settings: settings, dependencies: dependencies)
        access.acquire(for: files)
        defer { access.release() }
        return try operation()
    }
}
