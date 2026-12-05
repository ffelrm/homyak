import Foundation
import BrathCore
import BrathProtocol

func brathCoreChecks() {
    var gate = BrathReactionGate()
    expectEqual(gate.react(to: .copied, at: 0), .eat(glow: true))
    expectEqual(gate.react(to: .copied, at: 60), .chew)
    expectEqual(gate.react(to: .copied, at: 121), .eat(glow: true))
    expectEqual(gate.react(to: .snapped, at: 200), .squint)
    expectEqual(gate.react(to: .copied, at: 201), .none)
    expectEqual(gate.react(to: .layoutFixed, at: 300), .hop)

    var low = BrathPeek(random: { 0 })
    var high = BrathPeek(random: { 0.999 })
    expectEqual(low.next(now: 0), 20)
    expectEqual(low.next(now: 20), 40)
    check((59..<60).contains(high.next(now: 0)))
    expectEqual(low.duration(), 5)
    check((9.99...10).contains(high.duration()))
}

func brathCoreBoundaryChecks() throws {
    var gate = BrathReactionGate()
    expectEqual(gate.react(to: .copied, at: 0), .eat(glow: true))
    expectEqual(gate.react(to: .copied, at: 119.999), .chew)
    expectEqual(gate.react(to: .copied, at: 120), .eat(glow: true))
    expectEqual(gate.react(to: .quit, at: 121), .none)
    expectEqual(gate.react(to: .snapped, at: 300), .squint)
    expectEqual(gate.react(to: .copied, at: 300), .none)
    expectEqual(gate.react(to: .copied, at: 302), .none)
    expectEqual(gate.react(to: .copied, at: 302.001), .eat(glow: true))
    var restoredGate = try JSONDecoder().decode(BrathReactionGate.self, from: JSONEncoder().encode(gate))
    expectEqual(restoredGate.react(to: .copied, at: 303), .chew)
    for invalid in [Double.nan, .infinity, -.infinity] {
        expectEqual(restoredGate.react(to: .copied, at: invalid), .none)
    }
    expectEqual(restoredGate.react(to: .copied, at: 422.001), .eat(glow: true))

    for (sample, interval, duration) in [(-1.0, 20.0, 5.0), (1, 60, 10), (2, 60, 10), (.nan, 20, 5), (.infinity, 20, 5)] {
        var peek = BrathPeek(random: { sample })
        expectEqual(peek.next(now: 0), interval)
        expectEqual(peek.duration(), duration)
    }
    let low = BrathPeek(random: { 0 })
    var restored = try JSONDecoder().decode(BrathPeek.self, from: JSONEncoder().encode(low))
    check((20...60).contains(restored.next(now: 0)))
    check((5...10).contains(restored.duration()))
}
