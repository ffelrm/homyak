import Foundation

package struct VideoStatusItemState: Equatable {
    package let title: String
    package let symbol: String
    package let isTemplate: Bool
    package let menuConnected: Bool
}

@MainActor package final class VideoStatusItemPresenter {
    private let apply: (VideoStatusItemState) -> Void
    package init(apply: @escaping (VideoStatusItemState) -> Void) { self.apply = apply }
    package func update(_ indicator: VideoIndicator) {
        apply(VideoStatusItemState(title: "", symbol: "doc.on.clipboard", isTemplate: true, menuConnected: true))
    }
}
