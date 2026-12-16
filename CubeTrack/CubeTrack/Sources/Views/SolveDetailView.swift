import Charts
import SwiftUI

struct SolveDetailView: View {
    let solve: SolveRecord
    @Environment(\.dismiss) private var dismiss

    @State private var useOptimizedReplay = false
    @State private var replayIndex = 0
    @State private var isPlaying = false
    @State private var playbackSpeed: Double = 1.0
    @State private var replayTimer: Timer?

    private var activeMoves: [CubeMove] {
        useOptimizedReplay ? solve.optimizedMoves : solve.rawMoves
    }

    private var replayStates: [CubeState] {
        var states: [CubeState] = [solve.initialState]
        var cur = solve.initialState
        for m in activeMoves {
            cur = cur.applying(m)
            states.append(cur)
        }
        return states
    }

    private var currentReplayState: CubeState {
        let states = replayStates
        let safeIdx = min(max(0, replayIndex), states.count - 1)
        return states[safeIdx]
    }

    private var currentReplayMove: CubeMove? {
        guard replayIndex > 0, replayIndex <= activeMoves.count else { return nil }
        return activeMoves[replayIndex - 1]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    summaryHeaderCard
                    replayCard
                    optimizationCard
                    tpsChartCard
                    phaseBreakdownCard
                    stateBreakdownCard
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Solve Analysis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        stopPlayback()
                        dismiss()
                    }
                    .foregroundColor(.cyan)
                }
            }
            .onDisappear {
                stopPlayback()
            }
        }
    }

    // MARK: - Summary Header

    private var summaryHeaderCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(solve.formattedTime)
                    .font(.system(size: 38, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                Text(solve.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            HStack(spacing: 18) {
                metricPill(label: "AVG TPS", value: String(format: "%.2f", solve.averageTPS), color: .cyan)
                metricPill(label: "PEAK TPS", value: String(format: "%.1f", solve.peakTPS), color: .green)
                metricPill(label: "MOVES", value: "\(solve.rawMoveCount)", color: .white)
            }
        }
        .cardStyle()
    }

    // MARK: - 3D Replay Card

    private var replayCard: some View {
        VStack(spacing: 12) {
            HStack {
                Text("3D Replay")
                    .font(.headline)
                Spacer()
                Picker("Sequence", selection: $useOptimizedReplay) {
                    Text("Raw (\(solve.rawMoveCount))").tag(false)
                    Text("Optimized (\(solve.optimizedMoveCount))").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .onChange(of: useOptimizedReplay) { _ in
                    stopPlayback()
                    replayIndex = 0
                }
            }

            CubeSceneView(
                state: currentReplayState,
                lastMove: currentReplayMove,
                allowsCameraControl: true
            )
            .frame(height: 230)
            .background(Color(white: 0.04))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Scrubber
            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { Double(replayIndex) },
                        set: { newVal in
                            stopPlayback()
                            replayIndex = Int(newVal)
                        }
                    ),
                    in: 0...Double(max(1, activeMoves.count)),
                    step: 1
                )
                .tint(.cyan)

                HStack {
                    Text("Step \(replayIndex) / \(activeMoves.count)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    if let move = currentReplayMove {
                        Text("Move: \(move.rawValue)")
                            .font(.system(.caption, design: .monospaced).weight(.bold))
                            .foregroundColor(.cyan)
                    } else {
                        Text("Initial State")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            // Playback Controls
            HStack(spacing: 14) {
                Button {
                    stopPlayback()
                    replayIndex = 0
                } label: {
                    Image(systemName: "backward.end.fill")
                }

                Button {
                    stopPlayback()
                    replayIndex = max(0, replayIndex - 1)
                } label: {
                    Image(systemName: "backward.frame.fill")
                }

                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(.cyan)
                }

                Button {
                    stopPlayback()
                    replayIndex = min(activeMoves.count, replayIndex + 1)
                } label: {
                    Image(systemName: "forward.frame.fill")
                }

                Spacer()

                Menu {
                    ForEach([0.5, 1.0, 2.0, 4.0], id: \.self) { speed in
                        Button("\(String(format: "%.1fx", speed))") {
                            playbackSpeed = speed
                            if isPlaying {
                                stopPlayback()
                                startPlayback()
                            }
                        }
                    }
                } label: {
                    Text(String(format: "%.1fx", playbackSpeed))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(white: 0.14))
                        .clipShape(Capsule())
                }
            }
            .font(.title3)
            .foregroundColor(.white)
        }
        .cardStyle()
    }

    // MARK: - Optimization Card

    private var optimizationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Step Optimization")
                    .font(.headline)
                Spacer()
                if solve.movesSaved > 0 {
                    Text("-\(solve.movesSaved) moves")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.green)
                        .clipShape(Capsule())
                } else {
                    Text("Already Optimal")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("RAW (\(solve.rawMoveCount))")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                Text(solve.rawMoves.map(\.rawValue).joined(separator: " "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
            }

            Divider().background(Color.white.opacity(0.1))

            VStack(alignment: .leading, spacing: 6) {
                Text("OPTIMIZED (\(solve.optimizedMoveCount))")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.cyan)
                Text(solve.optimizedMoves.map(\.rawValue).joined(separator: " "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.cyan)
            }
        }
        .cardStyle()
    }

    // MARK: - TPS Chart

    private var tpsChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TPS Over Solve")
                .font(.headline)

            if solve.events.isEmpty {
                Text("No move events recorded.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Chart {
                    ForEach(Array(solve.events.enumerated()), id: \.element.id) { idx, event in
                        LineMark(
                            x: .value("Move", idx + 1),
                            y: .value("TPS", min(event.instantaneousTPS, 15.0))
                        )
                        .foregroundStyle(.cyan)
                        .interpolationMethod(.catmullRom)

                        AreaMark(
                            x: .value("Move", idx + 1),
                            y: .value("TPS", min(event.instantaneousTPS, 15.0))
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.cyan.opacity(0.30), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.catmullRom)
                    }
                }
                .frame(height: 150)
                .chartXAxisLabel("Move #")
                .chartYAxisLabel("TPS")
            }
        }
        .cardStyle()
    }

    // MARK: - Phase Breakdown

    private var phaseBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Phase Breakdown")
                .font(.headline)

            ForEach(solve.phases) { phase in
                HStack {
                    Circle()
                        .fill(phase.name.accentColor)
                        .frame(width: 8, height: 8)
                    Text(phase.name.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 60, alignment: .leading)

                    Spacer()

                    Text("\(phase.moveCount) moves")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)

                    Text(String(format: "%.2fs", phase.duration))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(width: 56, alignment: .trailing)

                    Text(String(format: "%.1f TPS", phase.tps))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(phase.name.accentColor)
                        .frame(width: 72, alignment: .trailing)
                }
                .padding(.vertical, 4)
            }
        }
        .cardStyle()
    }

    // MARK: - State-by-State Breakdown

    private var stateBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("State-by-State Breakdown")
                .font(.headline)

            ForEach(Array(solve.events.enumerated()), id: \.element.id) { idx, event in
                HStack(spacing: 12) {
                    Text("#\(idx + 1)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(width: 30, alignment: .leading)

                    Text(event.move.rawValue)
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .foregroundColor(.black)
                        .frame(width: 34, height: 28)
                        .background(Color.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "+%.2fs (step %.2fs)", event.timestamp, event.stepDuration))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.white)
                        Text(String(format: "%.1f inst. TPS", event.instantaneousTPS))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    CubeNetView(state: event.stateAfter, tileSize: 4)
                }
                .padding(.vertical, 4)
                if idx < solve.events.count - 1 {
                    Divider().background(Color.white.opacity(0.06))
                }
            }
        }
        .cardStyle()
    }

    // MARK: - Helpers

    private func metricPill(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(.headline, design: .monospaced).weight(.bold))
                .foregroundColor(color)
        }
    }

    private func togglePlayback() {
        if isPlaying {
            stopPlayback()
        } else {
            if replayIndex >= activeMoves.count {
                replayIndex = 0
            }
            startPlayback()
        }
    }

    private func startPlayback() {
        isPlaying = true
        let interval = 0.45 / playbackSpeed
        replayTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            if replayIndex < activeMoves.count {
                replayIndex += 1
            } else {
                stopPlayback()
            }
        }
    }

    private func stopPlayback() {
        isPlaying = false
        replayTimer?.invalidate()
        replayTimer = nil
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding(16)
            .background(Color(red: 0.08, green: 0.08, blue: 0.10))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
    }
}
