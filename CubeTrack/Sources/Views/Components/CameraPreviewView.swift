import AVFoundation
import SwiftUI

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.previewLayer.session = session
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}

struct CameraReticleOverlay: View {
    let detectedColors: [CubeColor]
    let isTracking: Bool
    let trackedRect: CGRect
    let isCubeDetected: Bool
    let handPoints: [CGPoint]

    var body: some View {
        GeometryReader { geo in
            let rectW = max(90, trackedRect.width * geo.size.width)
            let rectH = max(90, trackedRect.height * geo.size.height)
            let centerX = trackedRect.midX * geo.size.width
            let centerY = trackedRect.midY * geo.size.height

            let cellW = rectW / 3
            let cellH = rectH / 3

            ZStack {
                // Dynamic 3x3 Cube Tracking Grid
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { col in
                                let color = detectedColors[row * 3 + col]
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(
                                            gridBorderColor,
                                            lineWidth: isCubeDetected ? 1.8 : 1.2
                                        )
                                    Circle()
                                        .fill(color.swiftUIColor)
                                        .frame(width: 11, height: 11)
                                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                                }
                                .frame(width: cellW, height: cellH)
                                .padding(1.5)
                            }
                        }
                    }
                }
                .frame(width: rectW, height: rectH)
                .position(x: centerX, y: centerY)
                .animation(.easeOut(duration: 0.12), value: trackedRect)

                // Minimalist Hand-Tracking Landmark Dots
                ForEach(Array(handPoints.enumerated()), id: \.offset) { _, pt in
                    Circle()
                        .fill(Color.cyan.opacity(0.85))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var gridBorderColor: Color {
        if isTracking {
            return isCubeDetected ? Color.green.opacity(0.75) : Color.green.opacity(0.45)
        }
        return isCubeDetected ? Color.cyan.opacity(0.75) : Color.white.opacity(0.40)
    }
}
