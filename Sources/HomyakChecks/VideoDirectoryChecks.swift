import Foundation
import HomyakCore
import ScreenshotModule
import ClipboardModule

final class VideoDirectoryCheckEnvironment {
    let home = URL(fileURLWithPath: "/video-check-home", isDirectory: true)
    let selected = URL(fileURLWithPath: "/video-check-custom", isDirectory: true)
    var downloads: URL { home.appendingPathComponent("Downloads", isDirectory: true) }
    var homeFails = false
    var stale = false
    var allowAccess = true
    var starts = 0
    var successfulStarts = 0
    var stops = 0
    var active = 0
    lazy var dependencies = VideoDirectoryDependencies(home: { [unowned self] in
        if self.homeFails { throw VideoDirectoryError.home }
        return self.home
    }, resolve: { [unowned self] _ in (self.selected, self.stale) }, startAccess: { [unowned self] _ in
        self.starts += 1
        if self.allowAccess { self.successfulStarts += 1; self.active += 1 }
        return self.allowAccess
    }, stopAccess: { [unowned self] _ in self.stops += 1; self.active -= 1 }, isWritableDirectory: { _ in true })
}

@MainActor func videoDirectoryChecks() throws {
    let name = "local.pult.directory-checks.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = HomyakSettings(defaults: defaults)
    let environment = VideoDirectoryCheckEnvironment()
    let access = VideoDirectoryAccess(settings: settings, dependencies: environment.dependencies)
    environment.homeFails = true
    do { _ = try access.directory(); check(false, "отказ определения home должен быть ошибкой") }
    catch { expectEqual(error as? VideoDirectoryError, .home) }
    environment.homeFails = false
    settings.videoDirectoryBookmark = Data([1])
    environment.allowAccess = false
    expectEqual(try access.directory(), environment.downloads)
    check(settings.videoDirectoryBookmark == nil)
    access.release()
    expectEqual(environment.stops, 0)
    expectEqual(environment.active, 0)
    environment.allowAccess = true
    environment.stale = true
    settings.videoDirectoryBookmark = Data([1])
    let starts = environment.starts
    expectEqual(try access.directory(), environment.downloads)
    check(settings.videoDirectoryBookmark == nil)
    expectEqual(environment.starts, starts)
    environment.stale = false
    settings.videoDirectoryBookmark = Data([1])
    var preparations: [URL] = []
    let files = VideoSystemFiles(settings: settings, dependencies: environment.dependencies, prepare: { url in
        preparations.append(url)
        if url == environment.selected { throw CocoaError(.fileWriteNoPermission) }
    })
    expectEqual(try files.directory(), environment.downloads)
    expectEqual(preparations, [environment.selected, environment.downloads])
    check(settings.videoDirectoryBookmark == nil)
    files.releaseDirectory()
    expectEqual(environment.active, 0)
    expectEqual(environment.stops, environment.successfulStarts)

    settings.videoDirectoryBookmark = Data([1])
    var homeCalls = 0
    var failingFallback = environment.dependencies
    failingFallback.home = {
        homeCalls += 1
        guard homeCalls == 1 else { throw VideoDirectoryError.home }
        return environment.home
    }
    let unavailableFallback = VideoSystemFiles(settings: settings, dependencies: failingFallback, prepare: { _ in
        throw CocoaError(.fileWriteNoPermission)
    })
    do { _ = try unavailableFallback.directory(); check(false) }
    catch { expectEqual(error as? VideoDirectoryError, .home) }
    expectEqual(environment.active, 0)
    expectEqual(environment.stops, environment.successfulStarts)
    unavailableFallback.releaseDirectory()

    settings.videoDirectoryBookmark = Data([1])
    let history = VideoHistoryFileAccess(settings: settings, dependencies: environment.dependencies)
    let inside = environment.selected.appendingPathComponent("nested/Video.mp4")
    let reps = [[Representation(type: "public.file-url", data: Data(inside.absoluteString.utf8))]]
    let answer = history.withAccess(to: reps) { expectEqual(environment.active, 1); return 42 }
    expectEqual(answer, 42)
    expectEqual(environment.active, 0)
    expectEqual(environment.stops, environment.successfulStarts)
    let before = environment.starts
    let outside = environment.selected.appendingPathExtension("other").appendingPathComponent("Video.mp4")
    history.withAccess(to: [[Representation(type: "public.file-url", data: Data(outside.absoluteString.utf8))]]) { expectEqual(environment.active, 0) }
    expectEqual(environment.starts, before)
    do { try history.withAccess(to: reps) { throw CocoaError(.fileReadNoPermission) }; check(false) }
    catch {}
    expectEqual(environment.active, 0)
    expectEqual(environment.stops, environment.successfulStarts)
}
