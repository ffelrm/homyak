import AppKit

public enum BrathPixelArt {
    public static let legend: [Character: Int] = [".": -1, "o": 0, "b": 1, "t": 2, "h": 3, "c": 4, "e": 5, "w": 6, "p": 7, "f": 8, "s": 9]

    private static func picture(_ rows: [String]) -> PixelSprite {
        precondition(Set(rows.map(\.count)).count == 1)
        var result = PixelSprite(width: rows[0].count, height: rows.count)
        for (y, row) in rows.enumerated() {
            for (x, cell) in row.enumerated() { result.box(x, y, 1, 1, legend[cell]!) }
        }
        return result
    }

    public static func glyph(large: Bool) -> PixelSprite {
        picture(large ? ["sssss", "...s.", "..s..", ".s...", "sssss"] : ["ssss", "..s.", ".s..", "ssss"])
    }

    private static let idleRows: [[Character]] = {
        let symbols = Dictionary(uniqueKeysWithValues: legend.map { ($0.value, $0.key) })
        return brathSprite(.idle(frame: 0)).pixels.map { $0.map { symbols[$0]! } }
    }()

    static func sprite(_ pose: BrathPose) -> PixelSprite {
        var rows = idleRows
        switch pose {
        case .lookLeft, .lookRight:
            let shift = pose == .lookLeft ? -1 : 1
            for x in [5, 9] {
                rows[3][x] = "c"; rows[4][x] = "c"
                rows[3][x + shift] = "w"; rows[4][x + shift] = "e"
            }
        case .ear:
            for y in 0...1 {
                for x in 9...11 { rows[y][x] = "." }
            }
            for y in 0...1 {
                for x in 9...11 { rows[y + 1][x + 1] = idleRows[y][x] }
            }
        case .sniff(let frame):
            if frame == 0 {
                rows[6][7] = idleRows[5][7]
                rows[5][7] = "p"
            } else {
                rows[6][5] = "t"
                rows[6][9] = "t"
            }
        case .crouch:
            rows = Array(repeating: Array(repeating: ".", count: 16), count: 12)
            for y in 0..<12 where y != 8 { rows[y < 8 ? y + 1 : y] = idleRows[y] }
            for y in 6...10 {
                if let left = rows[y].firstIndex(where: { $0 != "." }), let right = rows[y].lastIndex(where: { $0 != "." }) {
                    rows[y][left - 1] = rows[y][left]
                    rows[y][right + 1] = rows[y][right]
                }
            }
        case .airborne:
            rows = Array(idleRows.dropFirst()) + [Array(repeating: ".", count: 16)]
            for y in 1..<12 {
                for x in 0..<16 where idleRows[y][x] == "f" { rows[y][x] = "f" }
            }
        case .walk(let frame):
            let feet = [
                ["....fff..ff.....", "................"],
                [".....ff.........", "........fff....."],
                ["....ff...fff....", "................"],
                ["........ff......", "...fff.........."]
            ][frame]
            return picture([
                ".........oo.....", "........opoo....", ".....oootccoo...", "...ootthccwco...",
                "..otttthccecco..", "..ottttccccccp..", "..ottttcccccco..", "..ottttccchhco..",
                "...ottcccchco...", "....occcccoo....", feet[0], feet[1]
            ])
        default: preconditionFailure("Нужен новый кадр")
        }
        return picture(rows.map { String($0) })
    }
}
