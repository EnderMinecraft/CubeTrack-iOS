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

struct CubeQuad: Equatable {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    static let defaultSquare = CubeQuad.centeredSquare(scale: 0.52, frameWidth: 720, frameHeight: 1280)

    static func centeredSquare(scale: CGFloat, frameWidth: CGFloat, frameHeight: CGFloat) -> CubeQuad {
        let minDim = min(frameWidth, frameHeight)
        let wNorm = (scale * minDim) / max(1, frameWidth)
        let hNorm = (scale * minDim) / max(1, frameHeight)
        let x0 = 0.5 - wNorm / 2
        let y0 = 0.5 - hNorm / 2
        return CubeQuad(
            topLeft: CGPoint(x: x0, y: y0),
            topRight: CGPoint(x: x0 + wNorm, y: y0),
            bottomRight: CGPoint(x: x0 + wNorm, y: y0 + hNorm),
            bottomLeft: CGPoint(x: x0, y: y0 + hNorm)
        )
    }

    var center: CGPoint {
        CGPoint(
            x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) * 0.25,
            y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) * 0.25
        )
    }

    func point(u: CGFloat, v: CGFloat) -> CGPoint {
        let topX = topLeft.x + (topRight.x - topLeft.x) * u
        let topY = topLeft.y + (topRight.y - topLeft.y) * u
        let botX = bottomLeft.x + (bottomRight.x - bottomLeft.x) * u
        let botY = bottomLeft.y + (bottomRight.y - bottomLeft.y) * u
        return CGPoint(
            x: topX + (botX - topX) * v,
            y: topY + (botY - topY) * v
        )
    }

    func maxCornerDelta(to other: CubeQuad) -> CGFloat {
        max(
            hypot(topLeft.x - other.topLeft.x, topLeft.y - other.topLeft.y),
            hypot(topRight.x - other.topRight.x, topRight.y - other.topRight.y),
            hypot(bottomRight.x - other.bottomRight.x, bottomRight.y - other.bottomRight.y),
            hypot(bottomLeft.x - other.bottomLeft.x, bottomLeft.y - other.bottomLeft.y)
        )
    }

    func interpolated(toward target: CubeQuad, alpha: CGFloat) -> CubeQuad {
        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * alpha, y: a.y + (b.y - a.y) * alpha)
        }
        return CubeQuad(
            topLeft: lerp(topLeft, target.topLeft),
            topRight: lerp(topRight, target.topRight),
            bottomRight: lerp(bottomRight, target.bottomRight),
            bottomLeft: lerp(bottomLeft, target.bottomLeft)
        )
    }

    var boundingRect: CGRect {
        let minX = min(topLeft.x, bottomLeft.x, topRight.x, bottomRight.x)
        let maxX = max(topLeft.x, bottomLeft.x, topRight.x, bottomRight.x)
        let minY = min(topLeft.y, topRight.y, bottomLeft.y, bottomRight.y)
        let maxY = max(topLeft.y, topRight.y, bottomLeft.y, bottomRight.y)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

final class CubeCameraManager: NSObject, ObservableObject, @unchecked Sendable {
    @Published var isSessionRunning = false
    @Published var permissionDenied = false
    @Published var liveDetectedFace: [CubeColor] = Array(repeating: .white, count: 9)
    @Published var currentFPS: Double = 0
    @Published var trackedQuad: CubeQuad = .defaultSquare
    @Published var isCubeDetected = false
    @Published var handPoints: [CGPoint] = []
    @Published var activeHandCount = 0
    @Published var autoFollowCube = true

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.3nderdev.cubetrack.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var isConfigured = false

    var onMoveDetected: ((CubeMove) -> Void)?

    /// Karpathy-inspired edge/contour detector: finds the 3x3 sticker tile lattice rather than generic background rectangles
    private lazy var contourRequest: VNDetectContoursRequest = {
        let req = VNDetectContoursRequest()
        req.contrastAdjustment = 1.6
        req.detectsDarkOnLight = true
        req.maximumImageDimension = 320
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

    private var smoothedQuad: CubeQuad = .defaultSquare
    private var pendingQuad: CubeQuad?
    private var lastCubeDetectionTime: CFTimeInterval = 0
    private var latestHandPoints: [CGPoint] = []
    private var latestHandCount = 0
    private var followCubeEnabled = true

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

    func setAutoFollow(_ enabled: Bool) {
        stateLock.lock()
        followCubeEnabled = enabled
        if !enabled {
            smoothedQuad = .defaultSquare
        }
        stateLock.unlock()
        DispatchQueue.main.async {
            self.autoFollowCube = enabled
            if !enabled {
                self.trackedQuad = .defaultSquare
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

        // 1. Karpathy-style 3x3 sticker contour-lattice localization & hand pose on alternating frames
        if totalFrameIndex % 3 == 0, shouldFollow {
            detectCubeLattice(in: pixelBuffer, frameWidth: width, frameHeight: height, now: now)
        } else if totalFrameIndex % 3 == 1 {
            detectHands(in: pixelBuffer)
        }

        stateLock.lock()
        let activeQuad = smoothedQuad
        stateLock.unlock()

        let cubeFound = (now - lastCubeDetectionTime) < 0.9
        let currentHands = latestHandPoints
        let currentHandCount = latestHandCount
        let boundsRect = activeQuad.boundingRect

        // 2. Compute per-cell hand occlusion and hand-side bias
        let occludedCells = Self.computeOccludedCells(handPoints: currentHands, cubeRect: boundsRect)
        let handBias = Self.computeHandBias(handPoints: currentHands, cubeRect: boundsRect)

        // 3. Sample 3x3 stickers inside the localized quad (logo-safe peripheral sampling)
        let (sampledFace, centerRGB) = Self.sampleQuadGridColors(
            from: pixelBuffer,
            quad: activeQuad,
            calibration: calibration
        )

        stateLock.lock()
        latestCenterSampleRGB = centerRGB
        stateLock.unlock()

        // 4. Temporal debouncing (3 agreeing frames)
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
            self.trackedQuad = activeQuad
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

    // MARK: - Karpathy-Style 3x3 Sticker Contour-Lattice Detection

    private func detectCubeLattice(in pixelBuffer: CVPixelBuffer, frameWidth: CGFloat, frameHeight: CGFloat, now: CFTimeInterval) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([contourRequest])
            guard let obs = contourRequest.results?.first else { return }

            // Collect sticker-sized square contours in top-left normalized coordinates
            var tileBoxes: [CGRect] = []
            collectStickerContours(from: obs.topLevelContours, frameWidth: frameWidth, frameHeight: frameHeight, into: &tileBoxes)
            guard tileBoxes.count >= 5 else { return }

            // Cluster equal-sized tiles into a 3x3 lattice
            var bestCluster: [CGRect] = []
            var bestScore: CGFloat = -1

            for seed in tileBoxes {
                let maxSpanX = seed.width * 3.8
                let maxSpanY = seed.height * 3.8
                let cluster = tileBoxes.filter { other in
                    let sizeRatio = other.width / max(0.001, seed.width)
                    let dx = abs(other.midX - seed.midX)
                    let dy = abs(other.midY - seed.midY)
                    return sizeRatio >= 0.65 && sizeRatio <= 1.50 && dx <= maxSpanX && dy <= maxSpanY
                }
                guard cluster.count >= 5 else { continue }

                let minX = cluster.map(\.minX).min() ?? 0
                let maxX = cluster.map(\.maxX).max() ?? 0
                let minY = cluster.map(\.minY).min() ?? 0
                let maxY = cluster.map(\.maxY).max() ?? 0
                let spanW = maxX - minX
                let spanH = maxY - minY

                // Verify the cluster spans ~3 tiles in both axes
                let tilesWide = spanW / max(0.001, seed.width)
                let tilesHigh = spanH / max(0.001, seed.height)
                guard tilesWide >= 2.2 && tilesWide <= 4.1 && tilesHigh >= 2.2 && tilesHigh <= 4.1 else { continue }

                let score = CGFloat(cluster.count) * 10.0 - abs(tilesWide - 3.0) * 3.0 - abs(tilesHigh - 3.0) * 3.0
                if score > bestScore {
                    bestScore = score
                    bestCluster = cluster
                }
            }

            guard !bestCluster.isEmpty else { return }

            let minX = bestCluster.map(\.minX).min() ?? 0.24
            let maxX = bestCluster.map(\.maxX).max() ?? 0.76
            let minY = bestCluster.map(\.minY).min() ?? 0.35
            let maxY = bestCluster.map(\.maxY).max() ?? 0.65

            let candidate = CubeQuad(
                topLeft: CGPoint(x: minX, y: minY),
                topRight: CGPoint(x: maxX, y: minY),
                bottomRight: CGPoint(x: maxX, y: maxY),
                bottomLeft: CGPoint(x: minX, y: maxY)
            )

            // 2-frame consistency + 1.5% deadzone
            if let prev = pendingQuad, candidate.maxCornerDelta(to: prev) > 0.08 {
                pendingQuad = candidate
                return
            }
            pendingQuad = candidate

            if candidate.maxCornerDelta(to: smoothedQuad) < 0.015 {
                lastCubeDetectionTime = now
                return
            }

            stateLock.lock()
            smoothedQuad = smoothedQuad.interpolated(toward: candidate, alpha: 0.20)
            stateLock.unlock()
            lastCubeDetectionTime = now
        } catch {
            // Keep previous smoothed quad
        }
    }

    private func collectStickerContours(
        from contours: [VNContour],
        frameWidth: CGFloat,
        frameHeight: CGFloat,
        into output: inout [CGRect],
        depth: Int = 0
    ) {
        guard depth <= 2 else { return }
        for contour in contours {
            let bb = contour.normalizedPath.boundingBox
            let pxW = bb.width * frameWidth
            let pxH = bb.height * frameHeight
            let minDim = min(frameWidth, frameHeight)
            let relSize = pxW / minDim
            let aspect = pxW / max(1, pxH)

            if relSize >= 0.06 && relSize <= 0.24 && aspect >= 0.65 && aspect <= 1.55 {
                // Convert Vision bottom-left to UI top-left
                let rect = CGRect(x: bb.minX, y: 1.0 - bb.maxY, width: bb.width, height: bb.height)
                output.append(rect)
            }
            if !contour.childContours.isEmpty {
                collectStickerContours(from: contour.childContours, frameWidth: frameWidth, frameHeight: frameHeight, into: &output, depth: depth + 1)
            }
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

    // MARK: - Quad Sampling (Logo-Safe)

    private static func sampleQuadGridColors(
        from pixelBuffer: CVPixelBuffer,
        quad: CubeQuad,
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

        var result: [CubeColor] = []
        result.reserveCapacity(9)
        var centerSampleRGB: (r: Double, g: Double, b: Double) = (1, 1, 1)

        for row in 0..<3 {
            for col in 0..<3 {
                let uCenter = (CGFloat(col) + 0.5) / 3.0
                let vCenter = (CGFloat(row) + 0.5) / 3.0
                let uOff: CGFloat = 0.08
                let vOff: CGFloat = 0.08

                let patchUVs = [
                    (uCenter - uOff, vCenter - vOff),
                    (uCenter + uOff, vCenter - vOff),
                    (uCenter - uOff, vCenter + vOff),
                    (uCenter + uOff, vCenter + vOff)
                ]

                var patchColors: [(r: Double, g: Double, b: Double, lum: Double)] = []
                let radius = 4

                for (u, v) in patchUVs {
                    let pt = quad.point(u: u, v: v)
                    let pxCenter = Int(pt.x * CGFloat(width))
                    let pyCenter = Int(pt.y * CGFloat(height))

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
        if calibration.count == 6 {
            var bestColor: CubeColor = .white
            var bestDist = Double.greatestFiniteMagnitude
            for (color, ref) in calibration {
                let dr = r - ref.r
                let dg = g - ref.g
                let db = b - ref.b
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
