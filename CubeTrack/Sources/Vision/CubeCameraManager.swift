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
    /// Normalized center (x, y) in [0, 1] and normalized width relative to min(frameWidth, frameHeight)
    @Published var trackedCubeCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @Published var trackedCubeScale: CGFloat = 0.54
    @Published var isCubeDetected = false
    @Published var handPoints: [CGPoint] = []
    @Published var activeHandCount = 0
    @Published var autoFollowCube = true

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.3nderdev.cubetrack.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var isConfigured = false

    var onMoveDetected: ((CubeMove) -> Void)?

    private lazy var rectangleRequest: VNDetectRectanglesRequest = {
        let req = VNDetectRectanglesRequest()
        req.minimumAspectRatio = 0.72
        req.maximumAspectRatio = 1.38
        req.minimumSize = 0.25
        req.quadratureTolerance = 20.0
        req.minimumConfidence = 0.75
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

    private var smoothedCenter = CGPoint(x: 0.5, y: 0.5)
    private var smoothedScale: CGFloat = 0.54
    private var lastCubeDetectionTime: CFTimeInterval = 0
    private var latestHandPoints: [CGPoint] = []
    private var latestHandCount = 0
    private var followCubeEnabled = true

    // Per-color calibrated RGB centroids from scanned center stickers
    private var calibratedRGB: [CubeColor: (r: Double, g: Double, b: Double)] = [:]
    private var latestCenterSampleRGB: (r: Double, g: Double, b: Double) = (1, 1, 1)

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

    func calibrateCenterColor(for face: CubeFace) {
        stateLock.lock()
        calibratedRGB[face.defaultColor] = latestCenterSampleRGB
        stateLock.unlock()
    }

    func clearCalibration() {
        stateLock.lock()
        calibratedRGB.removeAll()
        stateLock.unlock()
    }

    func recenterTracking() {
        stateLock.lock()
        smoothedCenter = CGPoint(x: 0.5, y: 0.5)
        smoothedScale = 0.54
        stateLock.unlock()
        DispatchQueue.main.async {
            self.trackedCubeCenter = CGPoint(x: 0.5, y: 0.5)
            self.trackedCubeScale = 0.54
        }
    }

    func setAutoFollow(_ enabled: Bool) {
        stateLock.lock()
        followCubeEnabled = enabled
        if !enabled {
            smoothedCenter = CGPoint(x: 0.5, y: 0.5)
            smoothedScale = 0.54
        }
        stateLock.unlock()
        DispatchQueue.main.async {
            self.autoFollowCube = enabled
            if !enabled {
                self.trackedCubeCenter = CGPoint(x: 0.5, y: 0.5)
                self.trackedCubeScale = 0.54
            }
        }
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

        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))

        stateLock.lock()
        let shouldFollow = followCubeEnabled
        let calibration = calibratedRGB
        let isTracking = trackingActive
        let currentState = trackedCubeState
        stateLock.unlock()

        // 1. Run Vision rectangle detection (if auto-follow) and hand pose on alternating frames
        if totalFrameIndex % 3 == 0, shouldFollow {
            detectCubeBounds(in: pixelBuffer, frameWidth: width, frameHeight: height, now: now)
        } else if totalFrameIndex % 3 == 1 {
            detectHands(in: pixelBuffer)
        }

        stateLock.lock()
        let centerNorm = smoothedCenter
        let scaleNorm = smoothedScale
        stateLock.unlock()

        let cubeFound = (now - lastCubeDetectionTime) < 0.9
        let currentHands = latestHandPoints
        let currentHandCount = latestHandCount

        // Convert square (centerNorm, scaleNorm) into exact pixel-space square ROI
        let minDim = min(width, height)
        let roiSidePx = scaleNorm * minDim
        let roiRectNorm = CGRect(
            x: (centerNorm.x * width - roiSidePx / 2) / width,
            y: (centerNorm.y * height - roiSidePx / 2) / height,
            width: roiSidePx / width,
            height: roiSidePx / height
        )

        // 2. Compute per-cell hand occlusion and hand-side bias
        let occludedCells = Self.computeOccludedCells(handPoints: currentHands, cubeRect: roiRectNorm)
        let handBias = Self.computeHandBias(handPoints: currentHands, cubeRect: roiRectNorm)

        // 3. Sample 3x3 stickers inside exact square pixel ROI (logo-safe peripheral sampling)
        let (sampledFace, centerRGB) = Self.sampleSquareGridColors(
            from: pixelBuffer,
            centerNorm: centerNorm,
            scaleNorm: scaleNorm,
            calibration: calibration
        )

        stateLock.lock()
        latestCenterSampleRGB = centerRGB
        stateLock.unlock()

        // 4. Temporal debouncing (3 agreeing frames to filter out mid-turn motion blur)
        var detectedMove: CubeMove?
        if sampledFace == candidateFace {
            candidateStreak += 1
        } else {
            candidateFace = sampledFace
            candidateStreak = 1
        }

        if candidateStreak >= 3 {
            let stableFace = sampledFace
            if isTracking {
                if let previous = lastConfirmedFace, previous != stableFace, (now - lastMoveTimestamp) > 0.16 {
                    if previous[4] != stableFace[4] {
                        // Whole-cube rotation changed the front center sticker; re-anchor without false move
                        lastConfirmedFace = stableFace
                    } else if let move = Self.matchMove(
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
            self.trackedCubeCenter = centerNorm
            self.trackedCubeScale = scaleNorm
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

    private func detectCubeBounds(in pixelBuffer: CVPixelBuffer, frameWidth: CGFloat, frameHeight: CGFloat, now: CFTimeInterval) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([rectangleRequest])
            if let obs = rectangleRequest.results?.first {
                let vb = obs.boundingBox
                let minDim = min(frameWidth, frameHeight)
                let boxW = vb.width * frameWidth
                let boxH = vb.height * frameHeight
                let sidePx = max(boxW, boxH)
                let newScale = sidePx / minDim

                // Reject tiny single-sticker detections or huge background walls
                guard newScale >= 0.30 && newScale <= 0.82 else { return }

                let targetCenter = CGPoint(
                    x: min(max(0.22, vb.midX), 0.78),
                    y: min(max(0.20, 1.0 - vb.midY), 0.80)
                )

                // Gentle EMA smoothing so reticle tracks smoothly without jitter
                let alpha: CGFloat = 0.16
                stateLock.lock()
                smoothedCenter = CGPoint(
                    x: smoothedCenter.x * (1 - alpha) + targetCenter.x * alpha,
                    y: smoothedCenter.y * (1 - alpha) + targetCenter.y * alpha
                )
                smoothedScale = smoothedScale * (1 - alpha) + newScale * alpha
                stateLock.unlock()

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
                    if let pt = try? hand.recognizedPoint(joint), pt.confidence > 0.40 {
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
            guard cubeRect.contains(pt) else { continue }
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

        for rot in 0..<4 {
            let current = state.faceStickers(targetFace, rotatedCW: rot)
            if mismatches(between: current, and: observedFace, occluded: occludedCells) == 0 {
                return nil
            }
        }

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

                guard bad == 0 || (bad == 1 && visibleCount >= 7) else { continue }

                var score = (9 - bad) * 10
                if rot == 0 { score += 4 }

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

    // MARK: - Exact Square Pixel-Space Sampling (Logo-Safe)

    private static func sampleSquareGridColors(
        from pixelBuffer: CVPixelBuffer,
        centerNorm: CGPoint,
        scaleNorm: CGFloat,
        calibration: [CubeColor: (r: Double, g: Double, b: Double)]
    ) -> (colors: [CubeColor], centerRGB: (r: Double, g: Double, b: Double)) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return (Array(repeating: .white, count: 9), (1, 1, 1))
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let roiSide = max(60, Int(scaleNorm * CGFloat(min(width, height))))
        let centerX = Int(centerNorm.x * CGFloat(width))
        let centerY = Int(centerNorm.y * CGFloat(height))
        let startX = centerX - roiSide / 2
        let startY = centerY - roiSide / 2
        let cellSize = roiSide / 3

        var result: [CubeColor] = []
        result.reserveCapacity(9)
        var centerSampleRGB: (r: Double, g: Double, b: Double) = (1, 1, 1)

        for row in 0..<3 {
            for col in 0..<3 {
                let cx = startX + col * cellSize + cellSize / 2
                let cy = startY + row * cellSize + cellSize / 2
                let offset = max(4, cellSize / 4)

                // Sample 4 corner sub-patches of the sticker so a center logo is skipped
                let patchCenters = [
                    (cx - offset, cy - offset),
                    (cx + offset, cy - offset),
                    (cx - offset, cy + offset),
                    (cx + offset, cy + offset)
                ]

                var patchColors: [(r: Double, g: Double, b: Double, lum: Double)] = []
                let radius = max(2, cellSize / 12)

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

                let sorted = patchColors.sorted { $0.lum > $1.lum }
                let topTwo = sorted.prefix(2)
                let rFinal = topTwo.map(\.r).reduce(0, +) / Double(topTwo.count)
                let gFinal = topTwo.map(\.g).reduce(0, +) / Double(topTwo.count)
                let bFinal = topTwo.map(\.b).reduce(0, +) / Double(topTwo.count)

                if row == 1 && col == 1 {
                    centerSampleRGB = (rFinal, gFinal, bFinal)
                }

                result.append(classifyRGB(r: rFinal, g: gFinal, b: bFinal, calibration: calibration))
            }
        }

        return (result, centerSampleRGB)
    }

    private static func classifyRGB(
        r: Double,
        g: Double,
        b: Double,
        calibration: [CubeColor: (r: Double, g: Double, b: Double)]
    ) -> CubeColor {
        // Use calibrated nearest-neighbor if all 6 center colors were scanned
        if calibration.count == 6 {
            var bestColor: CubeColor = .white
            var bestDist = Double.greatestFiniteMagnitude
            for (color, ref) in calibration {
                let dr = r - ref.r
                let dg = g - ref.g
                let db = b - ref.b
                // Weighted perceptual RGB distance
                let dist = 2.0 * dr * dr + 4.0 * dg * dg + 3.0 * db * db
                if dist < bestDist {
                    bestDist = dist
                    bestColor = color
                }
            }
            return bestColor
        }

        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let saturation = maxC > 0.001 ? (delta / maxC) : 0.0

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
