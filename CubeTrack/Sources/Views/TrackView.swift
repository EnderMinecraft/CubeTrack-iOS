import SwiftUI

struct TrackView: View {
    @EnvironmentObject private var solveStore: SolveStore
    @StateObject private var cameraManager = CubeCameraManager()

    @State private var mode: TrackingMode = .idle
    @State private var initialState: CubeState = .solved
    @State private var currentState: CubeState = .solved
    @State private var lastMove: CubeMove?

    @State private var events: [MoveEvent] = []
    @State private var solveStartTime: CFTimeInterval?
    @State private var lastMoveTime: CFTimeInterval?
    @State private var elapsedTime: TimeInterval = 0
    @State private var timerTick = Timer.publish(every: 0.03, on: .main, in: .common).autoconnect()

    @State private var showManualPad = false
    @State private var isPrimeModifier = false
    @State private var completedSolve: SolveRecord?
    @State private var showVirtualCubeExpanded = false

    private let scanOrder: [CubeFace] = [.up, .right, .front, .down, .left, .back]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 12) {
                    headerBar

                    // Main Viewport: Camera + Virtual 3D Cube PiP
                    ZStack(alignment: .bottomTrailing) {
                        if cameraManager.permissionDenied {
                            cameraPermissionPlaceholder
                        } else {
                            CameraPreviewView(session: cameraManager.session)
                                .overlay(
                                    CameraReticleOverlay(
                                        detectedColors: cameraManager.liveDetectedFace,
                                        isTracking: mode == .tracking,
                                        trackedQuad: cameraManager.trackedQuad,
                                        isCubeDetected: cameraManager.isCubeDetected,
                                        handPoints: cameraManager.handPoints
                                    )
                                )
                        }

                        // Virtual 3D Cube Model View following real-life orientation
                        CubeSceneView(
                            state: currentState,
                            lastMove: lastMove,
                            activeFrontFace: cameraManager.activeFrontFace,
                            tiltEuler: cameraManager.cubeTiltEuler,
                            allowsCameraControl: true
                        )
                        .frame(
                            width: showVirtualCubeExpanded ? 240 : 132,
                            height: showVirtualCubeExpanded ? 240 : 132
                        )
                        .background(.ultraThinMaterial.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .padding(12)
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                showVirtualCubeExpanded.toggle()
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .padding(.horizontal, 12)

                    // Minimalist CubeTime-style Telemetry Card
                    telemetryCard
                        .padding(.horizontal, 12)

                    // Move Ticker
                    if !events.isEmpty {
                        moveTicker
                            .padding(.horizontal, 12)
                    }

                    // Manual / Simulation Pad (optional toggle)
                    if showManualPad {
                        manualMovePad
                            .padding(.horizontal, 12)
                    }

                    // Primary Action Controls
                    actionControls
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
            .navigationBarHidden(true)
            .onAppear {
                cameraManager.checkPermissionAndStart()
                cameraManager.onMoveDetected = { move in
                    handleMove(move)
                }
            }
            .onDisappear {
                cameraManager.stopSession()
            }
            .onReceive(timerTick) { _ in
                if mode == .tracking, let start = solveStartTime {
                    elapsedTime = CACurrentMediaTime() - start
                }
            }
            .sheet(item: $completedSolve) { solve in
                SolveDetailView(solve: solve)
            }
        }
    }

    // MARK: - Subviews

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusLabel)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundColor(.white.opacity(0.9))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(white: 0.10))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))

            if cameraManager.isCubeDetected && cameraManager.autoFollowCube {
                Text("LOCK")
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundColor(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.14))
                    .clipShape(Capsule())
            }

            if cameraManager.activeHandCount > 0 {
                Label("\(cameraManager.activeHandCount)", systemImage: "hand.raised.fill")
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundColor(.cyan)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.cyan.opacity(0.14))
                    .clipShape(Capsule())
            }

            Spacer()

            if cameraManager.currentFPS > 0 {
                Text(String(format: "%.0f FPS", cameraManager.currentFPS))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Button {
                cameraManager.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(cameraManager.isFrontCamera ? .cyan : .white.opacity(0.75))
                    .padding(8)
                    .background(Color(white: 0.10))
                    .clipShape(Circle())
            }

            Button {
                cameraManager.setAutoFollow(!cameraManager.autoFollowCube)
            } label: {
                Image(systemName: cameraManager.autoFollowCube ? "scope" : "lock.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(cameraManager.autoFollowCube ? .cyan : .white.opacity(0.75))
                    .padding(8)
                    .background(Color(white: 0.10))
                    .clipShape(Circle())
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showManualPad.toggle()
                }
            } label: {
                Image(systemName: showManualPad ? "hand.tap.fill" : "hand.tap")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(showManualPad ? .cyan : .white.opacity(0.75))
                    .padding(8)
                    .background(Color(white: 0.10))
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var telemetryCard: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SolveRecord.formatDuration(elapsedTime))
                    .font(.system(size: 42, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .contentTransition(.numericText())

                if case .scanningInitial(let idx) = mode {
                    Text("Align \(scanOrder[idx].title) face in grid")
                        .font(.caption)
                        .foregroundColor(.cyan)
                } else {
                    Text(mode == .tracking ? "Tracking live moves..." : "Scan initial state, track solved, or scramble")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 16) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("TPS")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(String(format: "%.1f", liveTPS))
                        .font(.system(.title3, design: .monospaced).weight(.bold))
                        .monospacedDigit()
                        .foregroundColor(.cyan)
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text("MOVES")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text("\(events.count)")
                        .font(.system(.title3, design: .monospaced).weight(.bold))
                        .monospacedDigit()
                        .foregroundColor(.white)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var moveTicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { idx, event in
                        Text(event.move.rawValue)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundColor(idx == events.count - 1 ? .black : .white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(idx == events.count - 1 ? Color.cyan : Color(white: 0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .id(event.id)
                    }
                }
                .padding(.horizontal, 4)
            }
            .onChange(of: events.count) { _ in
                if let last = events.last {
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .trailing)
                    }
                }
            }
        }
        .frame(height: 28)
    }

    private var manualMovePad: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(CubeFace.allCases, id: \.self) { face in
                    let move = CubeMove.from(face: face, quarterTurns: isPrimeModifier ? 3 : 1) ?? .U
                    Button {
                        handleMove(move)
                    } label: {
                        Text(move.rawValue)
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color(white: 0.14))
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                Button {
                    isPrimeModifier.toggle()
                } label: {
                    Text("'")
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .frame(width: 38)
                        .padding(.vertical, 9)
                        .background(isPrimeModifier ? Color.cyan : Color(white: 0.14))
                        .foregroundColor(isPrimeModifier ? .black : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    private var actionControls: some View {
        HStack(spacing: 10) {
            switch mode {
            case .idle:
                Button {
                    startInitialScan()
                } label: {
                    Label("Scan", systemImage: "viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    beginTracking(with: .solved)
                } label: {
                    Label("Track", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.cyan)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    startScrambledDemo()
                } label: {
                    Label("Scramble", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color(white: 0.14))
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

            case .scanningInitial(let faceIdx):
                Button {
                    captureScannedFace(at: faceIdx)
                } label: {
                    Label("Capture \(scanOrder[faceIdx].notation) (\(faceIdx + 1)/6)", systemImage: "camera.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.cyan)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    resetAll()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .padding(13)
                        .background(Color(white: 0.14))
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

            case .tracking:
                Button {
                    resetAll()
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color(white: 0.14))
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private var cameraPermissionPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.slash")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("Camera access is disabled")
                .font(.headline)
            Text("Enable camera access in Settings or use Manual / Scramble mode below.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.06))
    }

    // MARK: - Logic

    private var liveTPS: Double {
        guard elapsedTime > 0.1, !events.isEmpty else { return 0 }
        return Double(events.count) / elapsedTime
    }

    private var statusColor: Color {
        switch mode {
        case .idle: return .gray
        case .scanningInitial: return .cyan
        case .tracking: return .green
        }
    }

    private var statusLabel: String {
        switch mode {
        case .idle: return "READY"
        case .scanningInitial(let i): return "SCAN \(scanOrder[i].notation)"
        case .tracking: return "TRACKING"
        }
    }

    private func startInitialScan() {
        resetAll()
        cameraManager.clearCalibration()
        mode = .scanningInitial(faceIndex: 0)
    }

    private func captureScannedFace(at index: Int) {
        let face = scanOrder[index]
        cameraManager.calibrateCenterColor(for: face)

        var updated = initialState
        updated.setFace(face, colors: cameraManager.liveDetectedFace)
        initialState = updated
        currentState = updated

        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        if index + 1 < scanOrder.count {
            mode = .scanningInitial(faceIndex: index + 1)
        } else {
            beginTracking(with: initialState)
        }
    }

    private func startScrambledDemo() {
        let scrambled = CubeState.randomScramble(length: 12)
        initialState = scrambled.state
        currentState = scrambled.state
        events = []
        elapsedTime = 0
        solveStartTime = nil
        lastMoveTime = nil
        showManualPad = true
        beginTracking(with: scrambled.state)
    }

    private func beginTracking(with state: CubeState) {
        initialState = state
        currentState = state
        mode = .tracking
        cameraManager.updateTrackedState(state, isTracking: true, resetAnchor: true)
    }

    private func handleMove(_ move: CubeMove) {
        if mode == .idle {
            beginTracking(with: currentState)
        }
        guard mode == .tracking else { return }

        let now = CACurrentMediaTime()
        if solveStartTime == nil {
            solveStartTime = now
            lastMoveTime = now
        }

        let start = solveStartTime ?? now
        let prev = lastMoveTime ?? now
        let timestamp = now - start
        let stepDuration = max(0.01, now - prev)
        lastMoveTime = now

        let nextState = currentState.applying(move)
        lastMove = move
        currentState = nextState

        let event = MoveEvent(
            move: move,
            timestamp: timestamp,
            stepDuration: stepDuration,
            stateAfter: nextState
        )
        events.append(event)
        cameraManager.updateTrackedState(nextState, isTracking: true, resetAnchor: false)

        if nextState.isSolved {
            finishSolve(totalDuration: max(timestamp, 0.01))
        }
    }

    private func finishSolve(totalDuration: TimeInterval) {
        mode = .idle
        cameraManager.updateTrackedState(currentState, isTracking: false, resetAnchor: true)
        UINotificationFeedbackGenerator().notificationOccurred(.success)

        let rawMoves = events.map(\.move)
        let optimized = MoveOptimizer.optimize(rawMoves, initialState: initialState)
        let analysis = PhaseAnalyzer.analyze(events: events, totalDuration: totalDuration)

        let record = SolveRecord(
            id: UUID(),
            date: Date(),
            duration: totalDuration,
            initialState: initialState,
            events: events,
            optimizedMoves: optimized,
            phases: analysis.phases,
            peakTPS: analysis.peakTPS
        )

        solveStore.add(record)
        completedSolve = record
    }

    private func resetAll() {
        mode = .idle
        initialState = .solved
        currentState = .solved
        lastMove = nil
        events = []
        elapsedTime = 0
        solveStartTime = nil
        lastMoveTime = nil
        cameraManager.updateTrackedState(.solved, isTracking: false, resetAnchor: true)
    }
}
