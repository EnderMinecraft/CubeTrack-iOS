import Foundation

struct PhaseAnalyzer {
    /// Computes CFOP phase breakdown (Cross, F2L, OLL, PLL) and peak rolling TPS.
    static func analyze(events: [MoveEvent], totalDuration: TimeInterval) -> (phases: [PhaseSummary], peakTPS: Double) {
        guard !events.isEmpty else { return ([], 0) }

        let peakTPS = computePeakRollingTPS(events: events, windowSeconds: 1.0)

        var crossEndIdx: Int?
        var f2lEndIdx: Int?
        var ollEndIdx: Int?

        for (idx, event) in events.enumerated() {
            if crossEndIdx == nil && event.stateAfter.isCrossSolved {
                crossEndIdx = idx
            }
            if crossEndIdx != nil && f2lEndIdx == nil && event.stateAfter.isF2LSolved {
                f2lEndIdx = idx
            }
            if f2lEndIdx != nil && ollEndIdx == nil && event.stateAfter.isOLLSolved {
                ollEndIdx = idx
            }
        }

        // If standard D-bottom CFOP milestones weren't hit cleanly, return single Direct phase
        guard let cEnd = crossEndIdx, let fEnd = f2lEndIdx, let oEnd = ollEndIdx else {
            return ([
                PhaseSummary(
                    name: .solved,
                    moveCount: events.count,
                    duration: totalDuration,
                    startTime: 0,
                    endTime: totalDuration
                )
            ], peakTPS)
        }

        var summaries: [PhaseSummary] = []
        var cursorStartIdx = 0
        var cursorStartTime: TimeInterval = 0

        let segments: [(SolvePhaseName, Int)] = [
            (.cross, cEnd),
            (.f2l, fEnd),
            (.oll, oEnd),
            (.pll, events.count - 1)
        ]

        for (name, endIdx) in segments {
            guard endIdx >= cursorStartIdx else { continue }
            let count = endIdx - cursorStartIdx + 1
            let endTime = events[endIdx].timestamp
            let duration = max(0.01, endTime - cursorStartTime)
            summaries.append(
                PhaseSummary(
                    name: name,
                    moveCount: count,
                    duration: duration,
                    startTime: cursorStartTime,
                    endTime: endTime
                )
            )
            cursorStartIdx = endIdx + 1
            cursorStartTime = endTime
        }

        return (summaries, peakTPS)
    }

    static func computePeakRollingTPS(events: [MoveEvent], windowSeconds: TimeInterval = 1.0) -> Double {
        guard !events.isEmpty else { return 0 }
        if events.count == 1 {
            return events[0].instantaneousTPS
        }

        var maxTPS: Double = 0
        var left = 0
        for right in 0..<events.count {
            while events[right].timestamp - events[left].timestamp > windowSeconds && left < right {
                left += 1
            }
            let count = right - left + 1
            let span = max(0.25, events[right].timestamp - events[left].timestamp)
            let tps = Double(count) / span
            if tps > maxTPS {
                maxTPS = tps
            }
        }
        return maxTPS
    }
}
