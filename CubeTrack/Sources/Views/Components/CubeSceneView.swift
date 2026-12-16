import SceneKit
import SwiftUI

struct CubeSceneView: UIViewRepresentable {
    let state: CubeState
    var lastMove: CubeMove? = nil
    var activeFrontFace: CubeFace = .front
    var tiltEuler: (pitch: Float, yaw: Float, roll: Float) = (0, 0, 0)
    var allowsCameraControl: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView()
        scnView.backgroundColor = .clear
        scnView.antialiasingMode = .multisampling4X
        scnView.allowsCameraControl = allowsCameraControl
        scnView.autoenablesDefaultLighting = true

        let scene = SCNScene()
        scnView.scene = scene

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 36
        cameraNode.position = SCNVector3(3.2, 2.8, 5.8)
        cameraNode.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(cameraNode)

        let cubeRoot = SCNNode()
        cubeRoot.name = "CubeRoot"
        scene.rootNode.addChildNode(cubeRoot)

        context.coordinator.cubeRoot = cubeRoot
        context.coordinator.rebuildCubies(with: state)
        context.coordinator.lastRenderedState = state

        return scnView
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        uiView.allowsCameraControl = allowsCameraControl

        // Smoothly mirror real-life cube face orientation + 3D perspective tilt
        context.coordinator.updateOrientation(frontFace: activeFrontFace, tilt: tiltEuler)

        guard context.coordinator.lastRenderedState != state else { return }

        if let move = lastMove {
            context.coordinator.animateMove(move, finalState: state)
        } else {
            context.coordinator.rebuildCubies(with: state)
        }
        context.coordinator.lastRenderedState = state
    }

    final class Coordinator {
        var cubeRoot: SCNNode?
        var lastRenderedState: CubeState?
        private var cubieNodes: [SCNNode] = []

        func updateOrientation(frontFace: CubeFace, tilt: (pitch: Float, yaw: Float, roll: Float)) {
            guard let cubeRoot else { return }
            let base: SCNVector3
            switch frontFace {
            case .front: base = SCNVector3(0, 0, 0)
            case .right: base = SCNVector3(0, -Float.pi / 2, 0)
            case .back: base = SCNVector3(0, Float.pi, 0)
            case .left: base = SCNVector3(0, Float.pi / 2, 0)
            case .up: base = SCNVector3(Float.pi / 2, 0, 0)
            case .down: base = SCNVector3(-Float.pi / 2, 0, 0)
            }

            let target = SCNVector3(
                base.x + tilt.pitch * 0.6,
                base.y + tilt.yaw * 0.6,
                base.z + tilt.roll * 0.5
            )

            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.16
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
            cubeRoot.eulerAngles = target
            SCNTransaction.commit()
        }

        func rebuildCubies(with state: CubeState) {
            guard let cubeRoot else { return }
            cubeRoot.childNodes.forEach { $0.removeFromParentNode() }
            cubieNodes.removeAll()

            let spacing: Float = 1.04
            for x in -1...1 {
                for y in -1...1 {
                    for z in -1...1 {
                        if x == 0 && y == 0 && z == 0 { continue }

                        let cubie = SCNNode()
                        cubie.position = SCNVector3(Float(x) * spacing, Float(y) * spacing, Float(z) * spacing)
                        cubie.setValue([x, y, z], forKey: "gridCoord")

                        let box = SCNBox(width: 0.96, height: 0.96, length: 0.96, chamferRadius: 0.08)
                        let plastic = SCNMaterial()
                        plastic.diffuse.contents = UIColor(white: 0.08, alpha: 1.0)
                        plastic.roughness.contents = 0.35
                        box.materials = [plastic]
                        cubie.geometry = box

                        addStickers(to: cubie, x: x, y: y, z: z, state: state)
                        cubeRoot.addChildNode(cubie)
                        cubieNodes.append(cubie)
                    }
                }
            }
        }

        func animateMove(_ move: CubeMove, finalState: CubeState) {
            guard let cubeRoot else {
                rebuildCubies(with: finalState)
                return
            }

            let pivot = SCNNode()
            cubeRoot.addChildNode(pivot)

            let matchingCubies = cubieNodes.filter { node in
                guard let coord = node.value(forKey: "gridCoord") as? [Int], coord.count == 3 else { return false }
                switch move.face {
                case .up: return coord[1] == 1
                case .down: return coord[1] == -1
                case .right: return coord[0] == 1
                case .left: return coord[0] == -1
                case .front: return coord[2] == 1
                case .back: return coord[2] == -1
                }
            }

            for cubie in matchingCubies {
                cubie.removeFromParentNode()
                pivot.addChildNode(cubie)
            }

            let angle = rotationAngle(for: move)
            let axis = rotationAxis(for: move.face)

            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.14
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
            SCNTransaction.completionBlock = { [weak self] in
                pivot.removeFromParentNode()
                self?.rebuildCubies(with: finalState)
            }
            pivot.rotation = SCNVector4(axis.x, axis.y, axis.z, angle)
            SCNTransaction.commit()
        }

        private func rotationAxis(for face: CubeFace) -> SCNVector3 {
            switch face {
            case .up, .down: return SCNVector3(0, 1, 0)
            case .right, .left: return SCNVector3(1, 0, 0)
            case .front, .back: return SCNVector3(0, 0, 1)
            }
        }

        private func rotationAngle(for move: CubeMove) -> Float {
            let base: Float
            switch move.face {
            case .up, .right, .front:
                base = -Float.pi / 2
            case .down, .left, .back:
                base = Float.pi / 2
            }
            let multiplier: Float = move.quarterTurns == 2 ? 2.0 : (move.quarterTurns == 3 ? -1.0 : 1.0)
            return base * multiplier
        }

        private func addStickers(to cubie: SCNNode, x: Int, y: Int, z: Int, state: CubeState) {
            let stickerOffset: Float = 0.485
            let stickerPlane = SCNPlane(width: 0.80, height: 0.80)
            stickerPlane.cornerRadius = 0.08

            func makeStickerNode(color: CubeColor, position: SCNVector3, euler: SCNVector3) -> SCNNode {
                let geom = stickerPlane.copy() as! SCNPlane
                let mat = SCNMaterial()
                mat.diffuse.contents = color.uiColor
                mat.roughness.contents = 0.25
                geom.materials = [mat]

                let node = SCNNode(geometry: geom)
                node.position = position
                node.eulerAngles = euler
                return node
            }

            if y == 1 {
                let idx = (z + 1) * 3 + (x + 1)
                let color = state.stickers[CubeFace.up.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(0, stickerOffset, 0), euler: SCNVector3(-Float.pi / 2, 0, 0)))
            }
            if y == -1 {
                let idx = (1 - z) * 3 + (x + 1)
                let color = state.stickers[CubeFace.down.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(0, -stickerOffset, 0), euler: SCNVector3(Float.pi / 2, 0, 0)))
            }
            if z == 1 {
                let idx = (1 - y) * 3 + (x + 1)
                let color = state.stickers[CubeFace.front.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(0, 0, stickerOffset), euler: SCNVector3Zero))
            }
            if z == -1 {
                let idx = (1 - y) * 3 + (1 - x)
                let color = state.stickers[CubeFace.back.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(0, 0, -stickerOffset), euler: SCNVector3(0, Float.pi, 0)))
            }
            if x == 1 {
                let idx = (1 - y) * 3 + (1 - z)
                let color = state.stickers[CubeFace.right.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(stickerOffset, 0, 0), euler: SCNVector3(0, Float.pi / 2, 0)))
            }
            if x == -1 {
                let idx = (1 - y) * 3 + (z + 1)
                let color = state.stickers[CubeFace.left.baseIndex + idx]
                cubie.addChildNode(makeStickerNode(color: color, position: SCNVector3(-stickerOffset, 0, 0), euler: SCNVector3(0, -Float.pi / 2, 0)))
            }
        }
    }
}
