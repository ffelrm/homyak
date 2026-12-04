import Foundation

public struct BrathPeek: Codable {
    private let random: () -> Double

    public init(random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.random = random
    }

    public init(from decoder: Decoder) throws {
        self.init()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(1)
    }

    public mutating func next(now: TimeInterval) -> TimeInterval {
        now + 20 + sample() * 40
    }

    public func minorInterval() -> TimeInterval { 3 + sample() * 5 }

    public func index(count: Int) -> Int { min(count - 1, Int(sample() * Double(count))) }

    public func duration() -> TimeInterval { 5 + sample() * 5 }

    private func sample() -> Double {
        let value = random()
        return value.isFinite ? min(1, max(0, value)) : 0
    }
}
