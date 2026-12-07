import DYCore
import DYRender
import Foundation
import simd

/// The drawing-side phases: everything the main thread does for a map or rings frame, without the GPU.
enum RenderPhases {
    static let overviewView = SIMD2<Double>(1600, 1000)
    static let frameCount = 30

    /// A node-colouring style that carries the per-directory kinds, so a phase measures drawing and not the kinds pass.
    static func style(_ tree: FileTree, dominant: [UInt8]) -> NodeStyle {
        NodeStyle(colorMode: .kind, dominantKind: dominant, now: SyntheticTree.referenceNow)
    }

    /// A map model showing `lens` at `viewPx`, with nothing built yet.
    static func makeModel(_ lens: TreeLens, dominant: [UInt8], viewPx: SIMD2<Double> = overviewView) -> MapModel {
        let model = MapModel()
        model.setContent(lens: lens, style: style(lens.tree, dominant: dominant), metric: .bytes, selection: [], animated: false,
                         viewPx: viewPx, scale: 2, now: 0)
        return model
    }

    /// The view size for a map `aspect` wide per unit of height.
    static func view(aspect: Double) -> SIMD2<Double> { SIMD2(1000 * aspect, 1000) }

    /// The aspect of frame `index` of a resize sweep from 1.2 to 1.9.
    static func sweepAspect(_ index: Int) -> Double { 1.2 + 0.7 * Double(index) / Double(frameCount - 1) }

    /// Builds one scene of a fresh model: the first frame after the lens appears.
    static func coldScene(_ state: PerfState, dominant: [UInt8], zoomed: Bool) {
        let model = makeModel(state.lens, dominant: dominant)
        if zoomed { model.focus(on: state.widest, animated: false, viewPx: overviewView, now: 0) }
        _ = model.buildScene(viewPx: overviewView, scale: 2, now: 0)
    }

    /// Times each frame of a resize sweep on a model that already drew one frame, and returns the frame times in milliseconds.
    static func sweepFrameTimes(_ state: PerfState, dominant: [UInt8]) -> [Double] {
        let model = makeModel(state.lens, dominant: dominant, viewPx: view(aspect: 1.6))
        _ = model.buildScene(viewPx: view(aspect: 1.6), scale: 2, now: 0)
        return (0..<frameCount).map { index in
            let size = view(aspect: sweepAspect(index))
            return milliseconds { _ = model.buildScene(viewPx: size, scale: 2, now: 0) }
        }
    }

    /// Times one hover change on a model with a drawn scene: set the hovered node and build the next frame.
    static func hoverChangeMs(_ state: PerfState, dominant: [UInt8]) -> Double {
        let model = makeModel(state.lens, dominant: dominant)
        let scene = model.buildScene(viewPx: overviewView, scale: 2, now: 0)
        let first = scene.hitNodes.first { $0 != noNode } ?? 0
        let second = scene.hitNodes.last { $0 != first } ?? 0
        _ = model.buildScene(viewPx: overviewView, scale: 2, now: 0)
        model.hover = first
        _ = model.buildScene(viewPx: overviewView, scale: 2, now: 0)
        return milliseconds {
            model.hover = second
            _ = model.buildScene(viewPx: overviewView, scale: 2, now: 0)
        }
    }
}
