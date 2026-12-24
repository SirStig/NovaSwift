import Foundation
import NovaSwiftKit
#if canImport(SpriteKit) && canImport(SceneKit)
import SpriteKit
import SceneKit

public struct LiveHullCalibration: Sendable, Hashable {
    public var orthographicScale: Double
    public var lightScale: Double
    public init(orthographicScale: Double, lightScale: Double) {
        self.orthographicScale = orthographicScale; self.lightScale = lightScale
    }
}

/// A hull drawn live in 3D: its model turns with the ship's real heading and
/// banks with its turns. The "Full live 3D" presentation (docs/development/HD_PACKS.md).
///
/// Set up exactly as its baked frames are: the same stage (camera, pitch,
/// lights, orientation), fit and light level, and the same effect pass, so
/// glow layers that have a classic overlay stay dark on the hull and keep
/// drawing as their own baked sheets on top, like they do over the sprite.
///
/// Drawn one of two ways. **Shared** (`isShared`): the model joins a
/// `LiveHullLayer`, one SceneKit scene and render for every hull in a draw
/// band, so ten ships cost one 3D pass, not ten. **Standalone**: its own
/// stage in its own `SK3DNode` (`node`), for a hull whose pack changes the
/// camera or lights (pitch, key light, exposure), which a shared rig can't.
public final class LiveHull {
    public let stage: ModelStage
    /// Points.
    public let size: CGSize
    public let calibration: LiveHullCalibration
    public let isShared: Bool
    private var bank: Double = 0

    public private(set) lazy var node: SK3DNode = {
        let n = SK3DNode(viewportSize: size)
        n.scnScene = stage.scene
        n.pointOfView = stage.camera
        n.name = "live3D"
        n.autoenablesDefaultLighting = false
        return n
    }()

    public internal(set) weak var layer: LiveHullLayer?
    let holder = SCNNode()
    var placed = false

    public func detach() { layer?.remove(self) }

    /// `template` is cloned with own geometry so effect passes can't touch other hulls.
    public init(template: SCNNode, descriptor: GraphicsEnhancement, calibration: LiveHullCalibration,
                overlayLayers: Set<GraphicsEnhancement.EffectLayer>, size: CGSize, simpleLighting: Bool,
                shareable: Bool = true) {
        let model = ModelLoader.instance(of: template)
        stage = ModelStage(model: model, settings: descriptor.bake ?? .init())
        self.size = size
        self.calibration = calibration
        stage.prepareEffects(for: descriptor)
        stage.orthographicScale = calibration.orthographicScale
        stage.setPass(.hull(baked: stage.layersPresent.subtracting(overlayLayers)))
        var shared = shareable && LiveHullLayer.canShare(descriptor.bake)
        // A custom fragment shader can't take the shared light parameter.
        stage.roll.enumerateHierarchy { n, _ in
            if n.geometry?.materials.contains(where: { $0.shaderModifiers?[.fragment] != nil }) == true { shared = false }
        }
        isShared = shared
        if !shared, calibration.lightScale != 1 { stage.scaleLights(by: calibration.lightScale) }
        if simpleLighting {
            stage.scene.lightingEnvironment.intensity = 0
            model.enumerateHierarchy { n, _ in
                guard let g = n.geometry else { return }
                g.materials = g.materials.map {
                    let m = $0.copy() as! SCNMaterial
                    m.lightingModel = .lambert
                    return m
                }
            }
        }
        // SK3DNode treats SceneKit's linear output as sRGB, so encode per fragment or live hulls draw dark. Shared hulls apply the light level here too.
        let k = calibration.lightScale
        stage.roll.enumerateHierarchy { n, _ in
            guard let g = n.geometry else { return }
            g.materials = g.materials.map { m in
                let c = m.copy() as! SCNMaterial
                if shared {
                    let lit = c.lightingModel != .constant
                    c.shaderModifiers = [.fragment: Self.sharedFragment]
                    c.setValue(NSNumber(value: lit ? k : 1), forKey: "novaLight")
                    if lit, k > 0 { c.emission.intensity /= CGFloat(k) }
                } else {
                    c.shaderModifiers = Self.srgbEncoded(c.shaderModifiers)
                }
                return c
            }
        }
        if shared {
            stage.pivot.removeFromParentNode()
            holder.addChildNode(stage.pivot)
        }
    }

    private static func srgbEncoded(_ modifiers: [SCNShaderModifierEntryPoint: String]?) -> [SCNShaderModifierEntryPoint: String] {
        var out = modifiers ?? [:]
        let encode = "_output.color.rgb = pow(_output.color.rgb, float3(1.0 / 2.2));"
        if let body = out[.fragment] { out[.fragment] = body + "\n" + encode }
        else { out[.fragment] = "#pragma body\n" + encode }
        return out
    }

    private static let sharedFragment = """
    #pragma arguments
    float novaLight;
    #pragma body
    _output.color.rgb = pow(max(_output.color.rgb * novaLight, float3(0.0)), float3(1.0 / 2.2));
    """

    /// Radians, frame k of N = k·2π/N; bank +1 = full left.
    public func update(heading: Double, bank target: Double, dt: Double) {
        bank += (target - bank) * min(1, max(0, dt) * 12)
        stage.pose(heading: heading, bank: bank)
    }
}

/// One camera and rig serve every hull since all are screen-fixed. Depth slots stop ships interpenetrating. World units are viewport points.
public final class LiveHullLayer {
    public let node: SK3DNode
    private let stage: ModelStage
    private var hulls: [ObjectIdentifier: LiveHull] = [:]

    /// Points.
    static let depthSpacing: Double = 600
    public static let maxDepthSlots = 64

    public static func canShare(_ s: GraphicsEnhancement.BakeSettings?) -> Bool {
        guard let s else { return true }
        return (s.pitch == nil || s.pitch == 38) && s.light == nil && s.exposure == nil && s.atmosphere == nil
    }

    public init(simpleLighting: Bool) {
        stage = ModelStage(model: SCNNode(), settings: .init())
        viewPitch = stage.pitchDegrees
        stage.camera.camera?.zNear = 1
        stage.camera.camera?.zFar = Self.cameraDistance * 2
        if simpleLighting { stage.scene.lightingEnvironment.intensity = 0 }
        node = SK3DNode(viewportSize: CGSize(width: 2, height: 2))
        node.scnScene = stage.scene
        node.pointOfView = stage.camera
        node.name = "live3DLayer"
        node.autoenablesDefaultLighting = false
        aimCamera()
    }

    public var isEmpty: Bool { hulls.isEmpty }
    public var count: Int { hulls.count }

    static let cameraDistance = depthSpacing * Double(maxDepthSlots + 2)

    /// Degrees; 38 as the classic frames.
    public var viewPitch: Double {
        didSet { if viewPitch != oldValue { aimCamera() } }
    }

    private func aimCamera() {
        let p = viewPitch * .pi / 180, back = Self.cameraDistance
        stage.camera.position = SCNVector3(0, Float(sin(p) * back), Float(cos(p) * back))
        stage.camera.look(at: SCNVector3Zero)
    }

    public func add(_ hull: LiveHull) {
        guard hull.isShared, hull.layer !== self else { return }
        hull.layer?.remove(hull)
        hull.layer = self
        hulls[ObjectIdentifier(hull)] = hull
        stage.scene.rootNode.addChildNode(hull.holder)
    }

    public func remove(_ hull: LiveHull) {
        guard hull.layer === self else { return }
        hull.holder.removeFromParentNode()
        hull.layer = nil
        hulls[ObjectIdentifier(hull)] = nil
    }

    public func removeAll() {
        for hull in hulls.values { hull.holder.removeFromParentNode(); hull.layer = nil }
        hulls = [:]
    }

    /// Hulls not `place`d before `endFrame` are removed.
    public func beginFrame() { for h in hulls.values { h.placed = false } }

    public func endFrame() {
        for h in hulls.values where !h.placed { remove(h) }
    }

    public func setViewport(_ size: CGSize) {
        let s = CGSize(width: max(2, size.width.rounded(.up)), height: max(2, size.height.rounded(.up)))
        if node.viewportSize != s { node.viewportSize = s }
        stage.orthographicScale = Double(s.height) / 2
    }

    /// `offset` in points; higher `depth` draws in front.
    public func place(_ hull: LiveHull, at offset: CGPoint, opacity: CGFloat, depth: Int) {
        let cam = stage.camera
        let toward = -cam.simdWorldFront   // toward the camera
        let slot = Double(min(max(depth, 0), Self.maxDepthSlots))
        let p = cam.simdWorldRight * Float(offset.x) + cam.simdWorldUp * Float(offset.y)
            + toward * Float(slot * Self.depthSpacing)
        hull.placed = true
        hull.holder.simdPosition = p
        // Frame height h points shows 2·o world units.
        let k = Float(Double(hull.size.height) / (2 * hull.calibration.orthographicScale))
        hull.holder.simdScale = SIMD3(repeating: k)
        hull.holder.opacity = opacity
        hull.holder.isHidden = opacity <= 0.001
    }

    /// For tools and tests.
    public var scene: SCNScene { stage.scene }
    public var camera: SCNNode { stage.camera }
}
#endif
