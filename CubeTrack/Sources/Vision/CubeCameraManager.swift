import AVFoundation
import CoreVideo
import Foundation
import SwiftUI
import Vision

enum TrackingMode: Equatable {
    case idle
    case scanningInitial(faceIndex: Int)
    case tracking
}

enum HandRegionBias: Equatable {
    case none
    case left
    case right
    case top
    case bottom
}

final class CubeCameraManager: NSObject, ObservableObject, @unchecked Sendable {
    @Published var isSessionRunning = false
    @Published var permissionDenied = false
    @Published var liveDetectedFace: [CubeColor] = Array(repeating: .white, count: 9)
    @Published var currentFPS: Double = 0
    @Published var trackedCubeRect: CGRect = CGRect(x: 0.24, y: 0.24, width: 0.52, height: 0.52)
    @Published var isCubeDetected = false
    @Published var handPoints: [CGPoint] = []
    @Published var activeHandCount = 0

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.3nderdev.cubetrack.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var isConfigured = false

    // Callback invoked on MainActor when a stable move is detected in tracking mode
    var onMoveDetected: ((CubeMove) -> Void)?

    // Vision requests (reused across frames on videoQueue)
    private lazy var rectangleRequest: VNDetectRectanglesRequest = {
        let req = VNDetectRectanglesRequest()
        req.minimumAspectRatio = 0.65
        req.maximumAspectRatio = 1.45
        req.minimumSize = 0.14
        req.quadratureTolerance = 25.0
        req.minimumConfidence = 0.55
        req.maximumObservations = 1
        return req
    }()

    private lazy var handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 2
        return req
    }()

    // State accessed on videoQueue / guarded by stateLock
    private var trackedCubeState: CubeState = .solved
    private var trackingActive = false
    private var lastConfirmedFace: [CubeColor]?
    private var candidateFace: [CubeColor]?
    private var candidateStreak = 0
    private var lastMoveTimestamp: CFTimeInterval = 0
    private var frameCount = 0
    private var totalFrameIndex = 0
    private var fpsTimerStart: CFTimeInterval = CACurrentMediaTime()

    private var smoothedCubeRect = CGRect(x: 0.24, y: 0.24, width: 0.52, height: 0.52)
    private var lastCubeDetectionTime: CFTimeInterval = 0
    private var latestHandPoints: [CGPoint] = []
    private var latestHandCount = 0

    private let stateLock = NSLock()

    func checkPermissionAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startSession()
                    } else {
                        self?.permissionDenied = true
                    }
                }
            }
        default:
            DispatchQueue.main.async {
                self.permissionDenied = true
            }
        }
    }

    func startSession() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.configureSession()
            }
            if !self.session.isRunning {
                self.session.startRunning()
                let running = self.session.isRunning
                DispatchQueue.main.async {
                    self.isSessionRunning = running
                }
            }
        }
    }

    func stopSession() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = false
                }
            }
        }
    }

    func updateTrackedState(_ state: CubeState, isTracking: Bool) {
        stateLock.lock()
        self.trackedCubeState = state
        self.trackingActive = isTracking
        if !isTracking {
            self.lastConfirmedFace = nil
            self.candidateFace = nil
            self.candidateStreak = 0
        }
        stateLock.unlock()
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        do {
            try device.lockForConfiguration()
            if let format = device.formats.first(where: { format in
                format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
            }) {
                device.activeFormat = format
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        } catch {
            // Fall back to default frame rate
        }

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)

        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        if let connection = videoOutput.connection(with: .video), connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }

        session.commitConfiguration()
        isConfigured = true
    }
}

extension CubeCameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = CACurrentMediaTime()
        totalFrameIndex += 1

        // 1. Alternate Vision cube rectangle detection & hand pose tracking to keep 60fps smooth
        if totalFrameIndex % 2 == 0 {
            detectCubeBounds(in: pixelBuffer, now: now)
        } else {
            detectHands(in: pixelBuffer)
        }

        let activeRect = smoothedCubeRect
        let cubeFound = (now - lastCubeDetectionTime) < 0.75
        let currentHands = latestHandPoints
        let currentHandCount = latestHandCount

        // 2. Compute per-cell hand occlusion and hand-side bias
        let occludedCells = Self.computeOccludedCells(handPoints: currentHands, cubeRect: activeRect)
        let handBias = Self.computeHandBias(handPoints: currentHands, cubeRect: activeRect)

        // 3. Sample 3x3 stickers inside the tracked cube rect (ignoring center logo area)
        let sampledFace = Self.sampleGridColors(from: pixelBuffer, normalizedRect: activeRect)

        stateLock.lock()
        let isTracking = trackingActive
        let currentState = trackedCubeState
        stateLock.unlock()

        // 4. Temporal debouncing (2 agreeing frames for crisp responsiveness)
        var detectedMove: CubeMove?
        if sampledFace == candidateFace {
            candidateStreak += 1
        } else {
            candidateFace = sampledFace
            candidateStreak = 1
        }

        if candidateStreak >= 2 {
            let stableFace = sampledFace
            if isTracking {
                if let previous = lastConfirmedFace, previous != stableFace, (now - lastMoveTimestamp) > 0.14 {
                    if let move = Self.matchMove(
                        from: currentState,
                        observedFace: stableFace,
                        previousFace: previous,
                        occludedCells: occludedCells,
                        handBias: handBias
                    ) {
                        detectedMove = move
                        lastMoveTimestamp = now
                        lastConfirmedFace = stableFace
                    }
                } else if lastConfirmedFace == nil {
                    lastConfirmedFace = stableFace
                }
            } else {
                lastConfirmedFace = stableFace
            }
        }

        frameCount += 1
        let elapsed = now - fpsTimerStart
        var computedFPS: Double?
        if elapsed >= 0.5 {
            computedFPS = Double(frameCount) / elapsed
            frameCount = 0
            fpsTimerStart = now
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.liveDetectedFace = sampledFace
            self.trackedCubeRect = activeRect
            self.isCubeDetected = cubeFound
            self.handPoints = currentHands
            self.activeHandCount = currentHandCount
            if let fps = computedFPS {
                self.currentFPS = fps
            }
            if let move = detectedMove {
                self.onMoveDetected?(move)
            }
        }
    }

    // MARK: - Vision Cube & Hand Detection

    private func detectCubeBounds(in pixelBuffer: CVPixelBuffer, now: CFTimeInterval) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([rectangleRequest])
            if let obs = rectangleRequest.results?.first {
                // Convert Vision bottom-left origin to UI top-left origin and make square
                let vb = obs.boundingBox
                let side = max(vb.width, vb.height)
                let cx = vb.midX
                let cyTopLeft = 1.0 - vb.midY
                let target = CGRect(
                    x: min(max(0.05, cx - side / 2), 0.95 - side),
                    y: min(max(0.05, cyTopLeft - side / 2), 0.95 - side),
                    width: min(side, 0.85),
                    height: min(side, 0.85)
                )
                let alpha: CGFloat = 0.28
                smoothedCubeRect = CGRect(
                    x: smoothedCubeRect.origin.x * (1 - alpha) + target.origin.x * alpha,
                    y: smoothedCubeRect.origin.y * (1 - alpha) + target.origin.y * alpha,
                    width: smoothedCubeRect.width * (1 - alpha) + target.width * alpha,
                    height: smoothedCubeRect.height * (1 - alpha) + target.height * alpha
                )
                lastCubeDetectionTime = now
            }
        } catch {
            // Keep previous smoothed rect
        }
    }

    private func detectHands(in pixelBuffer: CVPixelBuffer) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([handPoseRequest])
            let observations = handPoseRequest.results ?? []
            var points: [CGPoint] = []
            let joints: [VNHumanHandPoseObservation.JointName] = [
                .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip, .wrist
            ]

            for hand in observations {
                for joint in joints {
                    if let pt = try? hand.recognizedPoint(joint), pt.confidence > 0.35 {
                        // Convert Vision bottom-left to UI top-left
                        points.append(CGPoint(x: pt.location.x, y: 1.0 - pt.location.y))
                    }
                }
            }

            latestHandPoints = points
            latestHandCount = observations.count
        } catch {
            latestHandPoints = []
            latestHandCount = 0
        }
    }

    private static func computeOccludedCells(handPoints: [CGPoint], cubeRect: CGRect) -> [Bool] {
        var occluded = Array(repeating: false, count: 9)
        guard !handPoints.isEmpty, cubeRect.width > 0.05 else { return occluded }

        let cellW = cubeRect.width / 3.0
        let cellH = cubeRect.height / 3.0

        for pt in handPoints {
            guard cubeRect.insetBy(dx: -0.02, dy: -0.02).contains(pt) else { continue }
            let col = min(2, max(0, Int((pt.x - cubeRect.minX) / cellW)))
            let row = min(2, max(0, Int((pt.y - cubeRect.minY) / cellH)))
            occluded[row * 3 + col] = true
        }
        return occluded
    }

    private static func computeHandBias(handPoints: [CGPoint], cubeRect: CGRect) -> HandRegionBias {
        guard !handPoints.isEmpty else { return .none }
        var leftCount = 0
        var rightCount = 0
        var topCount = 0
        var bottomCount = 0

        for pt in handPoints {
            if pt.x < cubeRect.minX + cubeRect.width * 0.33 { leftCount += 1 }
            if pt.x > cubeRect.minX + cubeRect.width * 0.67 { rightCount += 1 }
            if pt.y < cubeRect.minY + cubeRect.height * 0.33 { topCount += 1 }
            if pt.y > cubeRect.minY + cubeRect.height * 0.67 { bottomCount += 1 }
        }

        let maxCount = max(leftCount, rightCount, topCount, bottomCount)
        guard maxCount > 0 else { return .none }
        if rightCount == maxCount { return .right }
        if leftCount == maxCount { return .left }
        if topCount == maxCount { return .top }
        return .bottom
    }

    // MARK: - Occlusion-Aware & Orientation-Independent Move Matching

    private static func matchMove(
        from state: CubeState,
        observedFace: [CubeColor],
        previousFace: [CubeColor],
        occludedCells: [Bool],
        handBias: HandRegionBias
    ) -> CubeMove? {
        let centerColor = observedFace[4]
        guard let targetFace = CubeFace.allCases.first(where: { state.faceStickers($0)[4] == centerColor }) else {
            return nil
        }

        // Check if current state (across any 90-deg in-plane tilt) already matches non-occluded cells
        for rot in 0..<4 {
            let current = state.faceStickers(targetFace, rotatedCW: rot)
            if mismatches(between: current, and: observedFace, occluded: occludedCells) == 0 {
                return nil
            }
        }

        // Ensure enough stickers actually changed from previousFace to avoid noise
        let changedCount = (0..<9).filter { !occludedCells[$0] && observedFace[$0] != previousFace[$0] }.count
        guard changedCount >= 2 else { return nil }

        var bestMove: CubeMove?
        var bestScore = -1000

        for move in CubeMove.allCases {
            let nextState = state.applying(move)
            for rot in 0..<4 {
                let candidate = nextState.faceStickers(targetFace, rotatedCW: rot)
                let bad = mismatches(between: candidate, and: observedFace, occluded: occludedCells)
                let visibleCount = occludedCells.filter { !$0 }.count

                // Allow 0 mismatches, or 1 mismatch if at least 7 stickers are visible
                guard bad == 0 || (bad == 1 && visibleCount >= 7) else { continue }

                var score = (9 - bad) * 10
                if rot == 0 { score += 4 }

                // Apply hand-tracking prior to break ties
                switch (handBias, move.face) {
                case (.right, .right), (.left, .left), (.top, .up), (.bottom, .down):
                    score += 3
                default:
                    break
                }

                if score > bestScore {
                    bestScore = score
                    bestMove = move
                }
            }
        }

        return bestMove
    }

    private static func mismatches(between a: [CubeColor], and b: [CubeColor], occluded: [Bool]) -> Int {
        var count = 0
        for i in 0..<9 where !occluded[i] && a[i] != b[i] {
            count += 1
        }
        return count
    }

    // MARK: - Logo-Safe Sticker Color Sampling

    /// Samples 4 peripheral sub-patches inside each sticker cell (avoiding the center 40% where brand logos sit).
    private static func sampleGridColors(from pixelBuffer: CVPixelBuffer, normalizedRect: CGRect) -> [CubeColor] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return Array(repeating: .white, count: 9)
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let startX = Int(normalizedRect.origin.x * CGFloat(width))
        let startY = Int(normalizedRect.origin.y * CGFloat(height))
        let roiW = max(30, Int(normalizedRect.width * CGFloat(width)))
        let roiH = max(30, Int(normalizedRect.height * CGFloat(height)))
        let cellW = roiW / 3
        let cellH = roiH / 3

        var result: [CubeColor] = []
        result.reserveCapacity(9)

        for row in 0..<3 {
            for col in 0..<3 {
                let cx = startX + col * cellW + cellW / 2
                let cy = startY + row * cellH + cellH / 2
                let offset = max(4, min(cellW, cellH) / 4)

                // Sample 4 corner sub-patches of the sticker so a center logo is skipped
                let patchCenters = [
                    (cx - offset, cy - offset),
                    (cx + offset, cy - offset),
                    (cx - offset, cy + offset),
                    (cx + offset, cy + offset)
                ]

                var patchColors: [(r: Double, g: Double, b: Double, lum: Double)] = []
                let radius = max(2, min(cellW, cellH) / 12)

                for (pxCenter, pyCenter) in patchCenters {
                    var rSum: Double = 0
                    var gSum: Double = 0
                    var bSum: Double = 0
                    var count: Double = 0

                    for dy in -radius...radius {
                        let py = min(max(0, pyCenter + dy), height - 1)
                        let rowPtr = buffer + py * bytesPerRow
                        for dx in -radius...radius {
                            let px = min(max(0, pxCenter + dx), width - 1)
                            let off = px * 4
                            let b = Double(rowPtr[off])
                            let g = Double(rowPtr[off + 1])
                            let r = Double(rowPtr[off + 2])
                            bSum += b
                            gSum += g
                            rSum += r
                            count += 1
                        }
                    }

                    let rAvg = (rSum / count) / 255.0
                    let gAvg = (gSum / count) / 255.0
                    let bAvg = (bSum / count) / 255.0
                    let lum = 0.2126 * rAvg + 0.7152 * gAvg + 0.0722 * bAvg
                    patchColors.append((rAvg, gAvg, bAvg, lum))
                }

                // Use the brightest 2 patches (rejects dark logo ink or shadow edges)
                let sorted = patchColors.sorted { $0.lum > $1.lum }
                let topTwo = sorted.prefix(2)
                let rFinal = topTwo.map(\.r).reduce(0, +) / Double(topTwo.count)
                let gFinal = topTwo.map(\.g).reduce(0, +) / Double(topTwo.count)
                let bFinal = topTwo.map(\.b).reduce(0, +) / Double(topTwo.count)

                result.append(classifyRGB(r: rFinal, g: gFinal, b: bFinal))
            }
        }

        return result
    }

    /// Classifies normalized RGB [0, 1] into one of the 6 Rubik's Cube sticker colors using HSV + luminance.
    private static func classifyRGB(r: Double, g: Double, b: Double) -> CubeColor {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        let saturation = maxC > 0.001 ? (delta / maxC) : 0.0

        // Robust white check: low saturation & decent brightness (prevents cool-lit white from becoming blue)
        if (saturation < 0.28 && maxC > 0.38) || (minC > 0.45 && saturation < 0.36) {
            return .white
        }

        var hue: Double = 0
        if delta > 0.0001 {
            if maxC == r {
                hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                hue = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                hue = 60.0 * (((r - g) / delta) + 4.0)
            }
        }
        if hue < 0 { hue += 360.0 }

        switch hue {
        case 0..<14, 335...360:
            return .red
        case 14..<42:
            return .orange
        case 42..<78:
            return .yellow
        case 78..<165:
            return .green
        case 165..<265:
            return (saturation >= 0.30 && b > r * 1.15) ? .blue : .white
        default:
            return .red
        }
    }
}
