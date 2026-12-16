import SwiftUI

struct CubeNetView: View {
    let state: CubeState
    var tileSize: CGFloat = 8

    var body: some View {
        let faceSize = tileSize * 3 + 4
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Color.clear.frame(width: faceSize, height: faceSize)
                faceGrid(.up)
                Color.clear.frame(width: faceSize, height: faceSize)
                Color.clear.frame(width: faceSize, height: faceSize)
            }
            HStack(spacing: 3) {
                faceGrid(.left)
                faceGrid(.front)
                faceGrid(.right)
                faceGrid(.back)
            }
            HStack(spacing: 3) {
                Color.clear.frame(width: faceSize, height: faceSize)
                faceGrid(.down)
                Color.clear.frame(width: faceSize, height: faceSize)
                Color.clear.frame(width: faceSize, height: faceSize)
            }
        }
    }

    private func faceGrid(_ face: CubeFace) -> some View {
        let colors = state.faceStickers(face)
        return VStack(spacing: 1) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(0..<3, id: \.self) { col in
                        RoundedRectangle(cornerRadius: max(1, tileSize * 0.18))
                            .fill(colors[row * 3 + col].swiftUIColor)
                            .frame(width: tileSize, height: tileSize)
                    }
                }
            }
        }
        .padding(1)
        .background(Color.black.opacity(0.6))
        .cornerRadius(3)
    }
}
