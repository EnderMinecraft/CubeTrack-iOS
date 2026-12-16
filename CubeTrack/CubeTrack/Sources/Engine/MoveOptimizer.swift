import Foundation

struct MoveOptimizer {
    /// Canonical opposite-face pairing for commutation
    private static func axisGroup(of face: CubeFace) -> Int {
        switch face {
        case .up, .down: return 0
        case .right, .left: return 1
        case .front, .back: return 2
        }
    }

    private static func isOpposite(_ a: CubeFace, _ b: CubeFace) -> Bool {
        a != b && axisGroup(of: a) == axisGroup(of: b)
    }

    /// Performs algebraic move cancellation, merging, and opposite-face commutation.
    /// Example: [R, L, R'] -> [L], [U, U] -> [U2], [F, F'] -> []
    static func simplify(_ moves: [CubeMove]) -> [CubeMove] {
        var result = moves
        var changed = true

        while changed {
            changed = false
            var next: [CubeMove] = []
            var i = 0

            while i < result.count {
                let current = result[i]

                // Merge consecutive same-face moves
                if let last = next.last, last.face == current.face {
                    next.removeLast()
                    if let merged = CubeMove.from(face: current.face, quarterTurns: last.quarterTurns + current.quarterTurns) {
                        next.append(merged)
                    }
                    changed = true
                    i += 1
                    continue
                }

                // Canonicalize opposite-face pairs (e.g., D before U, L before R, B before F)
                // so that R L R' becomes L R R' -> L
                if let last = next.last, isOpposite(last.face, current.face), last.face.rawValue > current.face.rawValue {
                    next.removeLast()
                    next.append(current)
                    next.append(last)
                    changed = true
                    i += 1
                    continue
                }

                next.append(current)
                i += 1
            }

            result = next
        }

        return result
    }

    /// Optimizes a solve sequence using algebraic simplification followed by a fast
    /// sliding-window sub-sequence reducer (replacing 4–6 move windows with <=3 move equivalents).
    static func optimize(_ moves: [CubeMove], initialState: CubeState) -> [CubeMove] {
        var current = simplify(moves)
        guard current.count >= 4 else { return current }

        // Sliding window reduction: check windows of size 4 and 5 for <= 3-move equivalents
        var improved = true
        var passes = 0
        while improved && passes < 3 {
            improved = false
            passes += 1

            var idx = 0
            while idx + 4 <= current.count {
                let windowLen = min(5, current.count - idx)
                let sub = Array(current[idx..<(idx + windowLen)])
                let targetState = CubeState.solved.applying(sub)

                if let shorter = findShortEquivalent(for: targetState, maxDepth: min(3, windowLen - 1)) {
                    current.replaceSubrange(idx..<(idx + windowLen), with: shorter)
                    current = simplify(current)
                    improved = true
                    idx = max(0, idx - 2)
                } else {
                    idx += 1
                }
            }
        }

        // Safety verification: ensure optimized sequence still solves initialState
        if initialState.applying(current).isSolved {
            return current
        }
        return simplify(moves)
    }

    private static func findShortEquivalent(for target: CubeState, maxDepth: Int) -> [CubeMove]? {
        if target == .solved { return [] }
        if maxDepth < 1 { return nil }

        // Depth 1
        for m1 in CubeMove.allCases {
            if CubeState.solved.applying(m1) == target {
                return [m1]
            }
        }
        if maxDepth < 2 { return nil }

        // Depth 2
        for m1 in CubeMove.allCases {
            let s1 = CubeState.solved.applying(m1)
            for m2 in CubeMove.allCases where m2.face != m1.face {
                if s1.applying(m2) == target {
                    return [m1, m2]
                }
            }
        }
        if maxDepth < 3 { return nil }

        // Depth 3 via meet-in-the-middle (1 move from solved vs 2 moves from target, or 2 vs 1)
        var oneFromTarget: [CubeState: CubeMove] = [:]
        for m in CubeMove.allCases {
            // If s2.applying(m) == target, then s2 == target.applying(m.inverse)
            oneFromTarget[target.applying(m.inverse)] = m
        }

        for m1 in CubeMove.allCases {
            let s1 = CubeState.solved.applying(m1)
            for m2 in CubeMove.allCases where m2.face != m1.face {
                let s2 = s1.applying(m2)
                if let m3 = oneFromTarget[s2], m3.face != m2.face {
                    return [m1, m2, m3]
                }
            }
        }

        return nil
    }
}
