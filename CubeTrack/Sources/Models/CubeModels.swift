import Foundation
import SwiftUI

enum CubeColor: Int, Codable, CaseIterable, Hashable {
    case white = 0
    case red = 1
    case green = 2
    case yellow = 3
    case orange = 4
    case blue = 5

    var shortName: String {
        switch self {
        case .white: return "W"
        case .red: return "R"
        case .green: return "G"
        case .yellow: return "Y"
        case .orange: return "O"
        case .blue: return "B"
        }
    }

    var displayName: String {
        switch self {
        case .white: return "White"
        case .red: return "Red"
        case .green: return "Green"
        case .yellow: return "Yellow"
        case .orange: return "Orange"
        case .blue: return "Blue"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .white: return Color(red: 0.96, green: 0.96, blue: 0.97)
        case .red: return Color(red: 0.90, green: 0.22, blue: 0.21)
        case .green: return Color(red: 0.18, green: 0.72, blue: 0.36)
        case .yellow: return Color(red: 0.98, green: 0.82, blue: 0.16)
        case .orange: return Color(red: 0.98, green: 0.50, blue: 0.12)
        case .blue: return Color(red: 0.15, green: 0.45, blue: 0.92)
        }
    }

    var uiColor: UIColor {
        UIColor(swiftUIColor)
    }
}

enum CubeFace: Int, Codable, CaseIterable, Hashable {
    case up = 0
    case right = 1
    case front = 2
    case down = 3
    case left = 4
    case back = 5

    var notation: String {
        switch self {
        case .up: return "U"
        case .right: return "R"
        case .front: return "F"
        case .down: return "D"
        case .left: return "L"
        case .back: return "B"
        }
    }

    var title: String {
        switch self {
        case .up: return "Top (U)"
        case .right: return "Right (R)"
        case .front: return "Front (F)"
        case .down: return "Bottom (D)"
        case .left: return "Left (L)"
        case .back: return "Back (B)"
        }
    }

    var baseIndex: Int { rawValue * 9 }

    var defaultColor: CubeColor {
        CubeColor(rawValue: rawValue) ?? .white
    }
}

enum CubeMove: String, Codable, CaseIterable, Hashable {
    case U, UPrime = "U'", U2
    case R, RPrime = "R'", R2
    case F, FPrime = "F'", F2
    case D, DPrime = "D'", D2
    case L, LPrime = "L'", L2
    case B, BPrime = "B'", B2

    var face: CubeFace {
        switch self {
        case .U, .UPrime, .U2: return .up
        case .R, .RPrime, .R2: return .right
        case .F, .FPrime, .F2: return .front
        case .D, .DPrime, .D2: return .down
        case .L, .LPrime, .L2: return .left
        case .B, .BPrime, .B2: return .back
        }
    }

    /// Quarter-turn amount in {1 (CW), 2 (180), 3 (CCW)}
    var quarterTurns: Int {
        switch self {
        case .U, .R, .F, .D, .L, .B: return 1
        case .U2, .R2, .F2, .D2, .L2, .B2: return 2
        case .UPrime, .RPrime, .FPrime, .DPrime, .LPrime, .BPrime: return 3
        }
    }

    var inverse: CubeMove {
        Self.from(face: face, quarterTurns: (4 - quarterTurns) % 4) ?? self
    }

    static func from(face: CubeFace, quarterTurns: Int) -> CubeMove? {
        let q = ((quarterTurns % 4) + 4) % 4
        if q == 0 { return nil }
        switch (face, q) {
        case (.up, 1): return .U
        case (.up, 2): return .U2
        case (.up, 3): return .UPrime
        case (.right, 1): return .R
        case (.right, 2): return .R2
        case (.right, 3): return .RPrime
        case (.front, 1): return .F
        case (.front, 2): return .F2
        case (.front, 3): return .FPrime
        case (.down, 1): return .D
        case (.down, 2): return .D2
        case (.down, 3): return .DPrime
        case (.left, 1): return .L
        case (.left, 2): return .L2
        case (.left, 3): return .LPrime
        case (.back, 1): return .B
        case (.back, 2): return .B2
        case (.back, 3): return .BPrime
        default: return nil
        }
    }
}

/// 54-sticker Rubik's Cube representation in memory.
/// Indices:
/// U: 0..8, R: 9..17, F: 18..26, D: 27..35, L: 36..44, B: 45..53
struct CubeState: Codable, Equatable, Hashable {
    var stickers: [CubeColor]

    init(stickers: [CubeColor]) {
        precondition(stickers.count == 54, "CubeState requires exactly 54 stickers.")
        self.stickers = stickers
    }

    static let solved = CubeState(stickers: CubeFace.allCases.flatMap { face in
        Array(repeating: face.defaultColor, count: 9)
    })

    func faceStickers(_ face: CubeFace) -> [CubeColor] {
        let start = face.baseIndex
        return Array(stickers[start..<(start + 9)])
    }

    /// Returns a 90-degree rotated copy of a face's 3x3 sticker array (turns in {0,1,2,3}).
    func faceStickers(_ face: CubeFace, rotatedCW turns: Int) -> [CubeColor] {
        var grid = faceStickers(face)
        let t = ((turns % 4) + 4) % 4
        for _ in 0..<t {
            grid = [
                grid[6], grid[3], grid[0],
                grid[7], grid[4], grid[1],
                grid[8], grid[5], grid[2]
            ]
        }
        return grid
    }

    mutating func setFace(_ face: CubeFace, colors: [CubeColor]) {
        guard colors.count == 9 else { return }
        let start = face.baseIndex
        for i in 0..<9 {
            stickers[start + i] = colors[i]
        }
    }

    var isSolved: Bool {
        for face in CubeFace.allCases {
            let start = face.baseIndex
            let center = stickers[start + 4]
            for i in 0..<9 where stickers[start + i] != center {
                return false
            }
        }
        return true
    }

    func applying(_ move: CubeMove) -> CubeState {
        var next = self
        for _ in 0..<move.quarterTurns {
            next = next.applyingClockwiseQuarterTurn(move.face)
        }
        return next
    }

    func applying(_ moves: [CubeMove]) -> CubeState {
        moves.reduce(self) { state, move in
            state.applying(move)
        }
    }

    private func applyingClockwiseQuarterTurn(_ face: CubeFace) -> CubeState {
        var s = stickers
        let b = face.baseIndex

        // Rotate the face itself 90 deg CW
        let oldFace = Array(stickers[b..<(b + 9)])
        s[b + 0] = oldFace[6]
        s[b + 1] = oldFace[3]
        s[b + 2] = oldFace[0]
        s[b + 3] = oldFace[7]
        s[b + 4] = oldFace[4]
        s[b + 5] = oldFace[1]
        s[b + 6] = oldFace[8]
        s[b + 7] = oldFace[5]
        s[b + 8] = oldFace[2]

        // Cycle the 4 adjacent 3-sticker strips
        let cycle: ([Int], [Int], [Int], [Int]) -> Void = { a, bIdx, c, d in
            for i in 0..<3 {
                s[bIdx[i]] = stickers[a[i]]
                s[c[i]] = stickers[bIdx[i]]
                s[d[i]] = stickers[c[i]]
                s[a[i]] = stickers[d[i]]
            }
        }

        switch face {
        case .up:
            cycle([9, 10, 11], [18, 19, 20], [36, 37, 38], [45, 46, 47])
        case .down:
            cycle([42, 43, 44], [24, 25, 26], [15, 16, 17], [51, 52, 53])
        case .right:
            cycle([20, 23, 26], [2, 5, 8], [51, 48, 45], [29, 32, 35])
        case .left:
            cycle([0, 3, 6], [18, 21, 24], [27, 30, 33], [53, 50, 47])
        case .front:
            cycle([6, 7, 8], [9, 12, 15], [29, 28, 27], [44, 41, 38])
        case .back:
            cycle([2, 1, 0], [36, 39, 42], [33, 34, 35], [17, 14, 11])
        }

        return CubeState(stickers: s)
    }

    static func randomScramble(length: Int = 18) -> (state: CubeState, scramble: [CubeMove]) {
        var moves: [CubeMove] = []
        var lastFace: CubeFace?
        for _ in 0..<length {
            let candidates = CubeMove.allCases.filter { $0.face != lastFace }
            if let move = candidates.randomElement() {
                moves.append(move)
                lastFace = move.face
            }
        }
        return (CubeState.solved.applying(moves), moves)
    }

    var isCrossSolved: Bool {
        let dCenter = stickers[CubeFace.down.baseIndex + 4]
        let fCenter = stickers[CubeFace.front.baseIndex + 4]
        let rCenter = stickers[CubeFace.right.baseIndex + 4]
        let lCenter = stickers[CubeFace.left.baseIndex + 4]
        let bCenter = stickers[CubeFace.back.baseIndex + 4]

        return stickers[28] == dCenter && stickers[25] == fCenter &&
               stickers[32] == dCenter && stickers[16] == rCenter &&
               stickers[30] == dCenter && stickers[43] == lCenter &&
               stickers[34] == dCenter && stickers[52] == bCenter
    }

    var isF2LSolved: Bool {
        guard isCrossSolved else { return false }
        let dCenter = stickers[CubeFace.down.baseIndex + 4]
        for i in 0..<9 where stickers[CubeFace.down.baseIndex + i] != dCenter {
            return false
        }
        for face in [CubeFace.front, .right, .left, .back] {
            let b = face.baseIndex
            let c = stickers[b + 4]
            for idx in [3, 4, 5, 6, 7, 8] where stickers[b + idx] != c {
                return false
            }
        }
        return true
    }

    var isOLLSolved: Bool {
        guard isF2LSolved else { return false }
        let uCenter = stickers[CubeFace.up.baseIndex + 4]
        for i in 0..<9 where stickers[CubeFace.up.baseIndex + i] != uCenter {
            return false
        }
        return true
    }
}

struct MoveEvent: Codable, Identifiable, Equatable {
    let id: UUID
    let move: CubeMove
    let timestamp: TimeInterval
    let stepDuration: TimeInterval
    let stateAfter: CubeState

    init(id: UUID = UUID(), move: CubeMove, timestamp: TimeInterval, stepDuration: TimeInterval, stateAfter: CubeState) {
        self.id = id
        self.move = move
        self.timestamp = timestamp
        self.stepDuration = stepDuration
        self.stateAfter = stateAfter
    }

    var instantaneousTPS: Double {
        guard stepDuration > 0.02 else { return 0 }
        return 1.0 / stepDuration
    }
}

enum SolvePhaseName: String, Codable, CaseIterable {
    case cross = "Cross"
    case f2l = "F2L"
    case oll = "OLL"
    case pll = "PLL"
    case solved = "Direct"

    var accentColor: Color {
        switch self {
        case .cross: return .cyan
        case .f2l: return .green
        case .oll: return .yellow
        case .pll: return .orange
        case .solved: return .purple
        }
    }
}

struct PhaseSummary: Codable, Identifiable, Equatable {
    var id: String { name.rawValue }
    let name: SolvePhaseName
    let moveCount: Int
    let duration: TimeInterval
    let startTime: TimeInterval
    let endTime: TimeInterval

    var tps: Double {
        guard duration > 0.01 else { return 0 }
        return Double(moveCount) / duration
    }
}

struct SolveRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let duration: TimeInterval
    let initialState: CubeState
    let events: [MoveEvent]
    let optimizedMoves: [CubeMove]
    let phases: [PhaseSummary]
    let peakTPS: Double

    var rawMoves: [CubeMove] {
        events.map(\.move)
    }

    var rawMoveCount: Int {
        events.count
    }

    var optimizedMoveCount: Int {
        optimizedMoves.count
    }

    var movesSaved: Int {
        max(0, rawMoveCount - optimizedMoveCount)
    }

    var averageTPS: Double {
        guard duration > 0.01 else { return 0 }
        return Double(rawMoveCount) / duration
    }

    var formattedTime: String {
        Self.formatDuration(duration)
    }

    static func formatDuration(_ t: TimeInterval) -> String {
        if t >= 60 {
            let mins = Int(t) / 60
            let secs = t - Double(mins * 60)
            return String(format: "%d:%05.2f", mins, secs)
        }
        return String(format: "%.2f", t)
    }
}
