import AVFoundation
import CoreVideo
import Foundation
import SwiftUI

enum TrackingMode: Equatable {
    case idle
    case scanningInitial(faceIndex: Int)
    case tracking
}

final class CubeCameraManager: NSObject, ObservableObject, @unchecked Sendable {
    @Published var isSessionRunning = false
    @Published var permissionDenied = false
    @Published var liveDetectedFace: [CubeColor] = Array(repeating: .white, count: 9)
    @Published var currentFPS: Double = 0

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.3nderdev.cubetrack.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var isConfigured = false

    // Callback invoked on MainActor when a stable move is detected in tracking mode
    var onMoveDetected: ((CubeMove) -> Void)?

    // State accessed on videoQueue / guarded by stateLock
    private var trackedCubeState: CubeState = .solved
    private var trackingActive = false
    private var lastConfirmedFace: [CubeColor]?
    private var candidateFace: [CubeColor]?
    private var candidateStreak = 0
    private var lastMoveTimestamp: CFTimeInterval = 0
    private var frameCount = 0
    private var fpsTimerStart: CFTimeInterval = CACurrentMediaTime()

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

        // Attempt 60fps if supported by the camera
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
        let sampledFace = Self.sampleCenterGridColors(from: pixelBuffer)

        stateLock.lock()
        let isTracking = trackingActive
        let currentState = trackedCubeState
        stateLock.unlock()

        // Debounce live face reading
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
                if let previous = lastConfirmedFace, previous != stableFace, (now - lastMoveTimestamp) > 0.14 {
                    if let move = Self.matchMove(from: currentState, observedFace: stableFace) {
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
            if let fps = computedFPS {
                self.currentFPS = fps
            }
            if let move = detectedMove {
                self.onMoveDetected?(move)
            }
        }
    }

    private static func matchMove(from state: CubeState, observedFace: [CubeColor]) -> CubeMove? {
        let centerColor = observedFace[4]
        guard let targetFace = CubeFace.allCases.first(where: { state.faceStickers($0)[4] == centerColor }) else {
            return nil
        }
        // Already matches current state
        if state.faceStickers(targetFace) == observedFace {
            return nil
        }
        // Test all 18 WCA single moves
        for move in CubeMove.allCases {
            if state.applying(move).faceStickers(targetFace) == observedFace {
                return move
            }
        }
        return nil
    }

    /// Samples a 3x3 grid in the central square ROI of the BGRA pixel buffer.
    private static func sampleCenterGridColors(from pixelBuffer: CVPixelBuffer) -> [CubeColor] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return Array(repeating: .white, count: 9)
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let roiSize = Int(Double(min(width, height)) * 0.52)
        let startX = (width - roiSize) / 2
        let startY = (height - roiSize) / 2
        let cellSize = roiSize / 3

        var result: [CubeColor] = []
        result.reserveCapacity(9)

        for row in 0..<3 {
            for col in 0..<3 {
                let cx = startX + col * cellSize + cellSize / 2
                let cy = startY + row * cellSize + cellSize / 2

                var rSum: Double = 0
                var gSum: Double = 0
                var bSum: Double = 0
                var count: Double = 0

                let radius = max(3, cellSize / 10)
                for dy in -radius...radius {
                    let py = min(max(0, cy + dy), height - 1)
                    let rowPtr = buffer + py * bytesPerRow
                    for dx in -radius...radius {
                        let px = min(max(0, cx + dx), width - 1)
                        let offset = px * 4
                        let b = Double(rowPtr[offset])
                        let g = Double(rowPtr[offset + 1])
                        let r = Double(rowPtr[offset + 2])
                        bSum += b
                        gSum += g
                        rSum += r
                        count += 1
                    }
                }

                let rAvg = (rSum / count) / 255.0
                let gAvg = (gSum / count) / 255.0
                let bAvg = (bSum / count) / 255.0
                result.append(classifyRGB(r: rAvg, g: gAvg, b: bAvg))
            }
        }

        return result
    }

    /// Classifies normalized RGB [0, 1] into one of the 6 Rubik's Cube sticker colors using HSV.
    private static func classifyRGB(r: Double, g: Double, b: Double) -> CubeColor {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        let saturation = maxC > 0.001 ? (delta / maxC) : 0.0

        // Low saturation -> White
        if saturation < 0.24 && maxC > 0.42 {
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
            return .blue
        default:
            return .red
        }
    }
}
