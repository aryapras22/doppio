import IslandCore
import SwiftUI

/// Steps through a sprite's frames while `isBrewing`; otherwise, and with Reduce Motion on, it draws the still one.
struct BrewingSprite: View {
    let isBrewing: Bool
    var scale: CGFloat = 3
    let sprite: (Int?) -> Sprite
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let interval = 0.4

    var body: some View {
        if isBrewing && !reduceMotion {
            TimelineView(.periodic(from: .now, by: Self.interval)) { timeline in
                PixelView(sprite: sprite(Int(timeline.date.timeIntervalSinceReferenceDate / Self.interval) % 12), scale: scale)
            }
        } else {
            PixelView(sprite: sprite(nil), scale: scale)
        }
    }
}

/// The brewers that stand for local models.
enum Brewer: Int, CaseIterable {
    case mokaPot, aeroPress, siphon, espressoMachine

    /// Picked from the name so that a model keeps its brewer; Hasher is seeded anew at every launch.
    init(modelName: String) {
        let sum = modelName.utf8.reduce(0) { $0 + Int($1) }
        self = Self.allCases[sum % Self.allCases.count]
    }
}

extension Sprites {
    private static let gearPalette: [Character: Color] = [
        "L": .latte, "M": .mocha, "E": .espresso, "R": .roast, "C": .crema, "c": Color(hex: 0x8B5A3C), "A": .amber, "T": .tomato, "S": .sky,
    ]

    /// Hand grinder: the crank turns while it grinds, and the drawer fills with the CPU load.
    static func grinder(load: Double, frame: Int?) -> Sprite {
        let cranks = ["MLLLLL.....", ".....M.....", ".....LLLLLM", ".....L....."]
        let drawerCells = 14
        let filled = Int((load * Double(drawerCells)).rounded()).clamped(0, drawerCells)
        let drawer = String(repeating: "c", count: filled) + String(repeating: "E", count: drawerCells - filled)
        return Sprite(rows: [
            cranks[(frame ?? 0) % cranks.count],
            ".....L.....",
            "..LLLLLLL..",
            "..LcccccL..",
            "...LcccL...",
            "....LLL....",
            ".CCCCCCCCC.",
            ".C\(drawer.suffix(7))C.",
            ".C\(drawer.prefix(7))C.",
            ".CCCCCCCCC.",
        ], palette: gearPalette)
    }

    /// French press: the coffee level is the share of memory in use, with the filter resting on top of it.
    static func frenchPress(share: Double, coffee: Color) -> Sprite {
        let rows = 6
        let filled = Int((share * Double(rows)).rounded()).clamped(0, rows)
        let inside = (0..<rows).map { row in
            row >= rows - filled ? "kkkkk" : row == rows - filled - 1 ? "MMMMM" : "EEMEE"
        }
        return Sprite(rows: [
            "....LLL....",
            ".....M.....",
            ".LLLLLLL...",
            ".L\(inside[0])LLL.",
            ".L\(inside[1])L.L.",
            ".L\(inside[2])L.L.",
            ".L\(inside[3])L.L.",
            ".L\(inside[4])LLL.",
            ".L\(inside[5])L...",
            ".MMMMMMM...",
        ], palette: gearPalette.merging(["k": coffee]) { $1 })
    }

    /// Gooseneck kettle: it pours while data comes in and steams while data goes out.
    static func kettle(isPouring: Bool, isSteaming: Bool, frame: Int?) -> Sprite {
        let step = frame ?? 0
        let steam = isSteaming ? (step % 2 == 0 ? "......M..M..." : ".......M..M..") : "............."
        let water = (0..<5).map { row in isPouring && (row + 3 * step) % 4 != 3 ? "S" : "." }
        return Sprite(rows: [
            steam,
            ".......M.....",
            ".....LLLLL...",
            ".LL..LLLLLMM.",
            "L.L..LLLLL..M",
            "\(water[0]).L.LLLLLL..M",
            "\(water[1]).LLLLLLLL..M",
            "\(water[2])..LLLLLLLMM.",
            "\(water[3])...CCCCCCC..",
            "\(water[4])..MMMMMMMMM.",
        ], palette: gearPalette)
    }

    static func brewer(_ brewer: Brewer, frame: Int?) -> Sprite {
        let isLit = frame != nil
        let even = (frame ?? 0) % 2 == 0
        let flame = isLit ? (even ? "ATATA" : "TATAT") : "RRRRR"
        let drip = isLit ? (even ? "c.c" : ".c.") : "..."
        let coffee = isLit ? "C" : "c"
        let rows = switch brewer {
        case .mokaPot: [
            ".....M.....",
            "...LLLLL...",
            ".LLLLLLL.M.",
            "..LLLLLLMM.",
            "..LLLLLL.M.",
            "...kkkk..M.",
            "..LLLLLL...",
            ".LLLLLLLL..",
            ".LLLLLLLL..",
            "..\(flame)....",
        ]
        case .aeroPress: [
            "..LLLLLLL..",
            "....LLL....",
            "....LLL....",
            "...MMMMM...",
            "...LEEEL...",
            "...LkkkL...",
            "..MMMMMMM..",
            "....\(drip)....",
            "..LkkkkkL..",
            "..LLLLLLL..",
        ]
        case .siphon: [
            "...LEEEL...",
            "...LkkkL.M.",
            "....LLL.MM.",
            ".....L...M.",
            "....LLL..M.",
            "...LEkEL.M.",
            "...LkkkLMM.",
            "....LLL..M.",
            "...\(flame).M.",
            ".MMMMMMMMM.",
        ]
        case .espressoMachine: [
            ".LLLLLLLLL.",
            ".LMMLLLLAL.",
            ".LLLLLLLLL.",
            ".LL.MMM....",
            ".LL.\(drip)....",
            ".LL.\(drip)....",
            ".LL.LkL....",
            ".LL.LLL....",
            ".LLMMMMMMM.",
            ".LLLLLLLLL.",
        ]
        }
        return Sprite(rows: rows.map { $0.replacing("k", with: coffee) }, palette: gearPalette)
    }
}

private extension Int {
    func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}
