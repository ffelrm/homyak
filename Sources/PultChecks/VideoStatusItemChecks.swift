import Foundation
import ScreenshotModule

@MainActor func videoStatusItemChecks() throws {
    var applied: [VideoStatusItemState] = []
    let presenter = VideoStatusItemPresenter(apply: { applied.append($0) })
    for indicator in [VideoIndicator.recording(elapsed: 12, microphone: false), .recording(elapsed: 3601, microphone: true), .saving] {
        presenter.update(indicator)
        let state = try require(applied.last)
        expectEqual(state.title, "")
        expectEqual(state.symbol, "doc.on.clipboard")
        check(state.isTemplate)
        check(state.menuConnected)
    }
    expectEqual(applied.count, 3)
}
