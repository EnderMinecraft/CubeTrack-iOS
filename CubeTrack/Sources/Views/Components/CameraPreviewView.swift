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
    let trackedQuad: CubeQuad
    let isCubeDetected: Bool
    let handPoints: [CGPoint]

    /// Camera feed is 720x1280 (9:16 portrait)
    private let bufferAspect: CGFloat = 9.0 / 16.0

    var body: some View {
        GeometryReader { geo in
            let viewAspect = geo.size.width / max(1, geo.size.height)
            let renderedW: CGFloat = viewAspect > bufferAspect ? geo.size.width : geo.size.height * bufferAspect
            let renderedH: CGFloat = viewAspect > bufferAspect ? geo.size.width / bufferAspect : geo.size.height
            let xOffset = (renderedW - geo.size.width) / 2.0
            let yOffset = (renderedH - geo.size.height) / 2.0

            let mapPoint: (CGPoint) -> CGPoint = { pt in
                CGPoint(
                    x: pt.x * renderedW - xOffset,
                    y: pt.y * renderedH - yOffset
                )
            }

            ZStack {
                // Perspective 3x3 Sticker Quads
                ForEach(0..<9, id: \.self) { idx in
                    let row = idx / 3
                    let col = idx % 3
                    let u0 = CGFloat(col) / 3.0 + 0.012
                    let u1 = CGFloat(col + 1) / 3.0 - 0.012
                    let v0 = CGFloat(row) / 3.0 + 0.012
                    let v1 = CGFloat(row + 1) / 3.0 - 0.012

                    let p0 = mapPoint(trackedQuad.point(u: u0, v: v0))
                    let p1 = mapPoint(trackedQuad.point(u: u1, v: v0))
                    let p2 = mapPoint(trackedQuad.point(u: u1, v: v1))
                    let p3 = mapPoint(trackedQuad.point(u: u0, v: v1))
                    let center = mapPoint(trackedQuad.point(u: (CGFloat(col) + 0.5) / 3.0, v: (CGFloat(row) + 0.5) / 3.0))

                    Path { path in
                        path.move(to: p0)
                        path.addLine(to: p1)
                        path.addLine(to: p2)
                        path.addLine(to: p3)
                        path.closeSubpath()
                    }
                    .stroke(gridBorderColor, lineWidth: isCubeDetected ? 1.8 : 1.2)

                    Circle()
                        .fill(detectedColors[idx].swiftUIColor)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .position(center)
                }

                // Hand-Tracking Landmark Dots
                ForEach(Array(handPoints.enumerated()), id: \.offset) { _, pt in
                    let mapped = mapPoint(pt)
                    Circle()
                        .fill(Color.cyan.opacity(0.85))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .position(mapped)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var gridBorderColor: Color {
        if isTracking {
            return isCubeDetected ? Color.green.opacity(0.80) : Color.green.opacity(0.45)
        }
        return isCubeDetected ? Color.cyan.opacity(0.80) : Color.white.opacity(0.42)
    }
}
