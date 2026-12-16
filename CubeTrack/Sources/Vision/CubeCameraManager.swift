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

    static let defaultSquare = CubeQuad.centeredSquare(scale: 0.52, frameWidth: 1080, frameHeight: 1920)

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

    /// True 3D perspective homography mapping unit square (u, v) in [0, 1]^2 onto the 4 quad corners.
    func point(u: CGFloat, v: CGFloat) -> CGPoint {
        let x0 = topLeft.x, y0 = topLeft.y
        let x1 = topRight.x, y1 = topRight.y
        let x2 = bottomRight.x, y2 = bottomRight.y
        let x3 = bottomLeft.x, y3 = bottomLeft.y

        let dx1 = x1 - x2
        let dx2 = x3 - x2
        let dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2
        let dy2 = y3 - y2
        let dy3 = y0 - y1 + y2 - y3

        let det = dx1 * dy2 - dx2 * dy1
        if abs(det) > 1e-6 {
            let g = (dx3 * dy2 - dx2 * dy3) / det
            let h = (dx1 * dy3 - dx3 * dy1) / det
            let a = x1 - x0 + g * x1
            let b = x3 - x0 + h * x3
            let c = x0
            let d = y1 - y0 + g * y1
            let e = y3 - y0 + h * y3
            let f = y0

            let denom = g * u + h * v + 1.0
            if abs(denom) > 1e-6 {
                return CGPoint(
                    x: (a * u + b * v + c) / denom,
                    y: (d * u + e * v + f) / denom
                )
            }
        }

        let topX = x0 + (x1 - x0) * u
        let topY = y0 + (y1 - y0) * u
        let botX = x3 + (x2 - x3) * u
        let botY = y3 + (y2 - y3) * u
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

    func estimatedTiltEuler(frameWidth: CGFloat, frameHeight: CGFloat) -> (pitch: Float, yaw: Float, roll: Float) {
        let dx = (topRight.x - topLeft.x) * frameWidth
        let dy = (topRight.y - topLeft.y) * frameHeight
        let roll = -Float(atan2(dy, dx))

        let topLen = hypot((topRight.x - topLeft.x) * frameWidth, (topRight.y - topLeft.y) * frameHeight)
        let botLen = hypot((bottomRight.x - bottomLeft.x) * frameWidth, (bottomRight.y - bottomLeft.y) * frameHeight)
        let leftLen = hypot((bottomLeft.x - topLeft.x) * frameWidth, (bottomLeft.y - topLeft.y) * frameHeight)
        let rightLen = hypot((bottomRight.x - topRight.x) * frameWidth, (bottomRight.y - topRight.y) * frameHeight)

        let pitch = Float((botLen - topLen) / max(1, botLen + topLen)) * 1.4
        let yaw = Float((rightLen - leftLen) / max(1, rightLen + leftLen)) * 1.4
        return (
            max(-0.45, min(0.45, pitch)),
            max(-0.45, min(0.45, yaw)),
            max(-0.60, min(0.60, roll))
        )
    }
}

struct LABColor {
    let l: Double
    let a: Double
    let b: Double

    static func fromRGB(r: Double, g: Double, b: Double) -> LABColor {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        let rl = linearize(r)
        let gl = linearize(g)
        let bl = linearize(b)

        let x = (rl * 0.4124564 + gl * 0.3575761 + bl * 0.1804375) / 0.95047
        let y = (rl * 0.2126729 + gl * 0.7151522 + bl * 0.0721750) / 1.00000
        let z = (rl * 0.0193339 + gl * 0.1191920 + bl * 0.9503041) / 1.08883

        func f(_ t: Double) -> Double {
            t > 0.008856 ? pow(t, 1.0 / 3.0) : (7.787 * t + 16.0 / 116.0)
        }
        let fx = f(x)
        let fy = f(y)
        let fz = f(z)

        return LABColor(
            l: 116.0 * fy - 16.0,
            a: 500.0 * (fx - fy),
            b: 200.0 * (fy - fz)
        )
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
    @Published var isFrontCamera = false
    @Published var activeFrontFace: CubeFace = .front
    @Published var cubeTiltEuler: (pitch: Float, yaw: Float, roll: Float) = (0, 0, 0)

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.3nderdev.cubetrack.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var currentPosition: AVCaptureDevice.Position = .back
    private var isConfigured = false

    var onMoveDetected: ((CubeMove) -> Void)?

    private lazy var contourRequest: VNDetectContoursRequest = {
        let req = VNDetectContoursRequest()
        req.contrastAdjustment = 1.65
        req.detectsDarkOnLight = true
        req.maximumImageDimension = 512
        return req
    }()

    private lazy var handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 2
        return req
    }()

    private var trackedCubeState: CubeState = .solved
    private var trackingActive = false
    private var lastConfirmedFace: [CubeColor]?
    private var candidateFace: [CubeColor]?
    private var candidateStreak = 0
    private var pendingCenterColor: CubeColor?
    private var centerColorStreak = 0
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

    private var calibratedLAB: [CubeColor: LABColor] = [:]
    private var latestCenterLAB = LABColor(l: 95, a: 0, b: 0)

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
                self.configureSession(position: self.currentPosition)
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

    func switchCamera() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            let nextPosition: AVCaptureDevice.Position = (self.currentPosition == .back) ? .front : .back
            self.currentPosition = nextPosition
            self.configureSession(position: nextPosition)
            self.stateLock.lock()
            self.lastConfirmedFace = nil
            self.candidateFace = nil
            self.candidateStreak = 0
            self.pendingCenterColor = nil
            self.centerColorStreak = 0
            self.stateLock.unlock()
            DispatchQueue.main.async {
                self.isFrontCamera = (nextPosition == .front)
            }
        }
    }

    func updateTrackedState(_ state: CubeState, isTracking: Bool, resetAnchor: Bool = false) {
        stateLock.lock()
        self.trackedCubeState = state
        self.trackingActive = isTracking
        if !isTracking || resetAnchor {
            self.lastConfirmedFace = nil
            self.candidateFace = nil
            self.candidateStreak = 0
            self.pendingCenterColor = nil
            self.centerColorStreak = 0
        }
        stateLock.unlock()
    }

    func calibrateCenterColor(for face: CubeFace) {
        stateLock.lock()
        calibratedLAB[face.defaultColor] = latestCenterLAB
        stateLock.unlock()
    }

    func clearCalibration() {
        stateLock.lock()
        calibratedLAB.removeAll()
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
                self.cubeTiltEuler = (0, 0, 0)
            }
        }
    }

    private func configureSession(position: AVCaptureDevice.Position) {
        session.beginConfiguration()
        // Use full 1080p HD for crisp preview & accurate sticker sampling
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .hd1280x720
        }

        for existing in session.inputs {
            session.removeInput(existing)
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        do {
            try device.lockForConfiguration()
            if let format = device.formats.first(where: { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.width >= 1920 && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
            }) {
                device.activeFormat = format
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
            } else if let format = device.formats.first(where: { format in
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

        if !session.outputs.contains(videoOutput) {
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
        }

        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = (position == .front)
            }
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
        let calibration = calibratedLAB
        let isTracking = trackingActive
        let currentState = trackedCubeState
        stateLock.unlock()

        if totalFrameIndex % 3 == 0, shouldFollow {
            detectCube3DQuad(in: pixelBuffer, frameWidth: width, frameHeight: height, now: now)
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

        let occludedCells = Self.computeOccludedCells(handPoints: currentHands, cubeRect: boundsRect)
        let handBias = Self.computeHandBias(handPoints: currentHands, cubeRect: boundsRect)

        let (sampledFace, centerLAB) = Self.sampleQuadGridColors(
            from: pixelBuffer,
            quad: activeQuad,
            calibration: calibration
        )

        stateLock.lock()
        latestCenterLAB = centerLAB
        stateLock.unlock()

        let detectedFrontFace = CubeFace.allCases.first { currentState.faceStickers($0)[4] == sampledFace[4] } ?? .front
        let tiltEuler = shouldFollow ? activeQuad.estimatedTiltEuler(frameWidth: width, frameHeight: height) : (Float(0), Float(0), Float(0))

        // Center-lock hysteresis: prevent mid-turn edge pieces crossing (1,1) from corrupting the anchor
        let observedCenter = sampledFace[4]
        if observedCenter == pendingCenterColor {
            centerColorStreak += 1
        } else {
            pendingCenterColor = observedCenter
            centerColorStreak = 1
        }

        var detectedMove: CubeMove?
        if sampledFace == candidateFace {
            candidateStreak += 1
        } else {
            candidateFace = sampledFace
            candidateStreak = 1
        }

        if candidateStreak >= 4 {
            let stableFace = sampledFace
            if isTracking {
                if let previous = lastConfirmedFace, previous != stableFace, (now - lastMoveTimestamp) > 0.18 {
                    if previous[4] != stableFace[4] {
                        // Only accept a whole-cube rotation if the new center color has been steady for >= 10 frames (~160ms)
                        if centerColorStreak >= 10 {
                            lastConfirmedFace = stableFace
                        }
                    } else if let move = Self.matchMoveStrict(
                        from: currentState,
                        observedFace: stableFace,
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
            self.activeFrontFace = detectedFrontFace
            self.cubeTiltEuler = tiltEuler
            if let fps = computedFPS {
                self.currentFPS = fps
            }
            if let move = detectedMove {
                self.onMoveDetected?(move)
            }
        }
    }

    // MARK: - Coplanar 3x3 Contour-Lattice Detection

    private struct TileContour {
        let box: CGRect
        let points: [CGPoint]
        let aspect: CGFloat
    }

    private func detectCube3DQuad(in pixelBuffer: CVPixelBuffer, frameWidth: CGFloat, frameHeight: CGFloat, now: CFTimeInterval) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([contourRequest])
            guard let obs = contourRequest.results?.first else { return }

            var tiles: [TileContour] = []
            collectStickerContours(from: obs.topLevelContours, frameWidth: frameWidth, frameHeight: frameHeight, into: &tiles)
            guard tiles.count >= 5 else { return }

            var bestCluster: [TileContour] = []
            var bestScore: CGFloat = -1

            for seed in tiles {
                let maxSpanX = seed.box.width * 3.6
                let maxSpanY = seed.box.height * 3.6
                let cluster = tiles.filter { other in
                    let sizeRatio = other.box.width / max(0.001, seed.box.width)
                    let aspectDiff = abs(other.aspect - seed.aspect)
                    let dx = abs(other.box.midX - seed.box.midX)
                    let dy = abs(other.box.midY - seed.box.midY)
                    return sizeRatio >= 0.72 && sizeRatio <= 1.38 && aspectDiff <= 0.35 && dx <= maxSpanX && dy <= maxSpanY
                }
                guard cluster.count >= 5 && cluster.count <= 12 else { continue }

                let minX = cluster.map(\.box.minX).min() ?? 0
                let maxX = cluster.map(\.box.maxX).max() ?? 0
                let minY = cluster.map(\.box.minY).min() ?? 0
                let maxY = cluster.map(\.box.maxY).max() ?? 0
                let tilesWide = (maxX - minX) / max(0.001, seed.box.width)
                let tilesHigh = (maxY - minY) / max(0.001, seed.box.height)
                guard tilesWide >= 2.3 && tilesWide <= 3.9 && tilesHigh >= 2.3 && tilesHigh <= 3.9 else { continue }

                let clusterCenter = CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
                let distPenalty = hypot(clusterCenter.x - smoothedQuad.center.x, clusterCenter.y - smoothedQuad.center.y) * 12.0
                let score = CGFloat(cluster.count) * 10.0 - abs(tilesWide - 3.0) * 4.0 - abs(tilesHigh - 3.0) * 4.0 - distPenalty
                if score > bestScore {
                    bestScore = score
                    bestCluster = cluster
                }
            }

            guard !bestCluster.isEmpty else { return }

            let allPoints = bestCluster.flatMap(\.points)
            guard !allPoints.isEmpty else { return }

            var tl = allPoints[0]
            var tr = allPoints[0]
            var br = allPoints[0]
            var bl = allPoints[0]

            for pt in allPoints {
                if (pt.x + pt.y) < (tl.x + tl.y) { tl = pt }
                if (pt.x - pt.y) > (tr.x - tr.y) { tr = pt }
                if (pt.x + pt.y) > (br.x + br.y) { br = pt }
                if (pt.x - pt.y) < (bl.x - bl.y) { bl = pt }
            }

            let candidate = CubeQuad(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)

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
        into output: inout [TileContour],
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

            if relSize >= 0.06 && relSize <= 0.24 && aspect >= 0.62 && aspect <= 1.60 {
                let rect = CGRect(x: bb.minX, y: 1.0 - bb.maxY, width: bb.width, height: bb.height)
                let rawPts = contour.normalizedPoints
                let step = max(1, rawPts.count / 8)
                var pts: [CGPoint] = []
                for idx in stride(from: 0, to: rawPts.count, by: step) {
                    let p = rawPts[idx]
                    pts.append(CGPoint(x: CGFloat(p.x), y: 1.0 - CGFloat(p.y)))
                }
                output.append(TileContour(box: rect, points: pts, aspect: aspect))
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

    private static func matchMoveStrict(
        from state: CubeState,
        observedFace: [CubeColor],
        occludedCells: [Bool],
        handBias: HandRegionBias
    ) -> CubeMove? {
        let centerColor = observedFace[4]
        guard let targetFace = CubeFace.allCases.first(where: { state.faceStickers($0)[4] == centerColor }) else {
            return nil
        }

        let currentMismatches = mismatches(between: state.faceStickers(targetFace), and: observedFace, occluded: occludedCells)
        if currentMismatches == 0 {
            return nil
        }

        var bestMove: CubeMove?
        var bestScore = -1000
        let visibleCount = occludedCells.filter { !$0 }.count

        for move in CubeMove.allCases {
            let candidate = state.applying(move).faceStickers(targetFace)
            let bad = mismatches(between: candidate, and: observedFace, occluded: occludedCells)

            guard bad == 0 || (bad == 1 && visibleCount >= 8) else { continue }

            var score = (9 - bad) * 10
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

        return bestMove
    }

    private static func mismatches(between a: [CubeColor], and b: [CubeColor], occluded: [Bool]) -> Int {
        var count = 0
        for i in 0..<9 where !occluded[i] && a[i] != b[i] {
            count += 1
        }
        return count
    }

    // MARK: - Median Glare-Free & Logo-Safe Quad Sampling

    private static func sampleQuadGridColors(
        from pixelBuffer: CVPixelBuffer,
        quad: CubeQuad,
        calibration: [CubeColor: LABColor]
    ) -> (colors: [CubeColor], centerLAB: LABColor) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return (Array(repeating: .white, count: 9), LABColor(l: 95, a: 0, b: 0))
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        var result: [CubeColor] = []
        result.reserveCapacity(9)
        var centerSampleLAB = LABColor(l: 95, a: 0, b: 0)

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
                let radius = max(4, width / 220)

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

                // Use middle-2 median patches (rejects both dark logo ink and bright specular glare)
                let sorted = patchColors.sorted { $0.lum < $1.lum }
                let medianTwo = sorted.count >= 4 ? Array(sorted[1...2]) : sorted
                let rFinal = medianTwo.map(\.r).reduce(0, +) / Double(medianTwo.count)
                let gFinal = medianTwo.map(\.g).reduce(0, +) / Double(medianTwo.count)
                let bFinal = medianTwo.map(\.b).reduce(0, +) / Double(medianTwo.count)

                let lab = LABColor.fromRGB(r: rFinal, g: gFinal, b: bFinal)
                if row == 1 && col == 1 {
                    centerSampleLAB = lab
                }

                result.append(classifyColor(r: rFinal, g: gFinal, b: bFinal, lab: lab, calibration: calibration))
            }
        }

        return (result, centerSampleLAB)
    }

    private static func classifyColor(
        r: Double,
        g: Double,
        b: Double,
        lab: LABColor,
        calibration: [CubeColor: LABColor]
    ) -> CubeColor {
        if calibration.count == 6 {
            var bestColor: CubeColor = .white
            var bestDist = Double.greatestFiniteMagnitude
            for (color, ref) in calibration {
                let dL = lab.l - ref.l
                let da = lab.a - ref.a
                let db = lab.b - ref.b
                // Keep L* weight at 0.45 so bright Orange and darker Red separate cleanly
                let dist = 0.45 * dL * dL + da * da + db * db
                if dist < bestDist {
                    bestDist = dist
                    bestColor = color
                }
            }
            return bestColor
        }

        if lab.l > 55 && hypot(lab.a, lab.b) < 22 {
            return .white
        }

        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let saturation = maxC > 0.001 ? (delta / maxC) : 0.0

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

        // Refined Red vs Orange boundary: Red has lower green ratio & deeper hue (< 18 deg)
        switch hue {
        case 0..<18, 335...360:
            return (g > r * 0.42 && lab.l > 58) ? .orange : .red
        case 18..<44:
            return .orange
        case 44..<78:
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
