import Foundation
import BrathProtocol

public enum BrathReaction: Equatable {
    case eat(glow: Bool), chew, squint, hop, none
}

public struct BrathReactionGate: Codable {
    private var lastMeal: TimeInterval?
    private var lastSnap: TimeInterval?

    public init() {}

    public mutating func react(to event: BrathEvent, at: TimeInterval) -> BrathReaction {
        guard at.isFinite else { return .none }
        switch event {
        case .copied:
            if let lastSnap, at >= lastSnap, at - lastSnap <= 2 { return .none }
            if let lastMeal, at >= lastMeal, at - lastMeal < 120 { return .chew }
            lastMeal = at
            return .eat(glow: true)
        case .snapped:
            lastSnap = at
            return .squint
        case .layoutFixed: return .hop
        case .quit, .tour: return .none
        }
    }
}
