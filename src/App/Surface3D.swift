import SwiftUI
import SceneKit

/// PC Link-style 3D graph beside a table: heat-coloured surface, grid wireframe,
/// drag to rotate / scroll to zoom, and a yellow marker where the engine is running now.
struct TableSurface3D: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveEngine
    let id: Int
    var onHide: () -> Void
    @State private var resetToken = 0

    var body: some View {
        let _ = model.revision
        let ax = model.axes(id)
        let rows = visibleRows(ax)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("3D Graph").font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button { resetToken += 1 } label: { Image(systemName: "rotate.3d") }
                    .buttonStyle(.borderless).help("Reset the view")
                Button(action: onHide) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Hide the 3D graph (Options menu shows it again)")
            }
            .font(.system(size: 11))
            .padding(.horizontal, 10).frame(height: 28)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            ZStack(alignment: .bottomLeading) {
                SurfaceSceneView(rows: rows, live: livePoint(ax, rows), reset: resetToken)
                VStack(alignment: .leading, spacing: 2) {
                    if let x = ax.x { Text("X  \(x.title)") }
                    if let y = ax.y { Text("Y  \(y.title)") }
                    Text("Drag to rotate · scroll to zoom").foregroundStyle(.tertiary)
                }
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func visibleRows(_ ax: (x: TableAxis?, y: TableAxis?)) -> [[Double]] {
        guard let all = model.tune?.parameter(id)?.rows, !all.isEmpty else { return [] }
        let nr = min(all.count, ax.y?.active ?? all.count)
        let nc = min(all[0].count, ax.x?.active ?? all[0].count)
        return all.prefix(nr).map { Array($0.prefix(nc)) }
    }

    /// Fractional (column, row) of the live operating point, from the table's axis sources.
    private func livePoint(_ ax: (x: TableAxis?, y: TableAxis?), _ rows: [[Double]]) -> SIMD2<Double>? {
        guard live.connected, let x = ax.x, let y = ax.y, let nc = rows.first?.count, nc > 1, rows.count > 1 else { return nil }
        let v = live.latest
        func input(_ a: TableAxis) -> Double? {
            let s = (a.source + a.unit).lowercased()
            if s.contains("gauge") || s.contains("mgp") { return v[1091] ?? v[1001].map { $0 - (v[1051] ?? 101.3) } }
            if s.contains("speed") || s.contains("rpm") { return v[1000] }
            if s.contains("map") || s.contains("absolute") { return v[1001] }
            if s.contains("throttle") || s.contains("tp") { return v[1078] }
            if s.contains("coolant") || s.contains("ect") { return v[1004] }
            if s.contains("air temp") || s.contains("iat") { return v[1011] }
            return nil
        }
        func frac(_ vals: [Double], _ n: Int, _ q: Double) -> Double {
            let a = Array(vals.prefix(n))
            guard a.count > 1 else { return 0 }
            if q <= a[0] { return 0 }
            for i in 1..<a.count where q <= a[i] {
                let span = a[i] - a[i - 1]
                return Double(i - 1) + (span == 0 ? 0 : (q - a[i - 1]) / span)
            }
            return Double(a.count - 1)
        }
        guard let xv = input(x), let yv = input(y) else { return nil }
        return SIMD2(frac(x.values, nc, xv), frac(y.values, rows.count, yv))
    }
}

/// Same gradient as the table grid: blue (low) → green → yellow → red (high).
func heatColor(_ t: Double) -> NSColor {
    NSColor(hue: 0.66 * (1 - min(1, max(0, t))), saturation: 0.6, brightness: 0.88, alpha: 1)
}

private struct SurfaceSceneView: NSViewRepresentable {
    let rows: [[Double]]
    let live: SIMD2<Double>?
    let reset: Int

    final class Coordinator {
        var rows: [[Double]] = []
        var reset = -1
        var lo = 0.0, hi = 1.0
        let surface = SCNNode(), wire = SCNNode(), marker = SCNNode(), base = SCNNode()
        let camera = SCNNode()
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        let scene = SCNScene()
        let c = context.coordinator
        v.scene = scene
        v.backgroundColor = .clear
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        c.camera.camera = SCNCamera()
        c.camera.camera?.fieldOfView = 46
        c.camera.camera?.projectionDirection = .horizontal   // fit the width: the pane is tall and narrow
        scene.rootNode.addChildNode(c.camera)
        for n in [c.base, c.surface, c.wire, c.marker] { scene.rootNode.addChildNode(n) }

        let ball = SCNSphere(radius: 0.045)
        ball.firstMaterial?.diffuse.contents = NSColor.systemYellow
        ball.firstMaterial?.lightingModel = .constant
        let ring = SCNTorus(ringRadius: 0.07, pipeRadius: 0.008)
        ring.firstMaterial?.diffuse.contents = NSColor.black
        ring.firstMaterial?.lightingModel = .constant
        c.marker.addChildNode(SCNNode(geometry: ball))
        c.marker.addChildNode(SCNNode(geometry: ring))
        c.marker.isHidden = true

        let plane = SCNBox(width: 2.1, height: 0.004, length: 2.1, chamferRadius: 0)
        plane.firstMaterial?.diffuse.contents = NSColor.gray.withAlphaComponent(0.12)
        plane.firstMaterial?.lightingModel = .constant
        c.base.geometry = plane
        c.base.position = SCNVector3(0, -0.01, 0)
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        if c.rows != rows { c.rows = rows; rebuild(c) }
        if c.reset != reset {
            c.reset = reset
            c.camera.position = SCNVector3(2.3, 2.3, 3.1)
            c.camera.look(at: SCNVector3(0, 0.35, 0))
            v.pointOfView = c.camera
        }
        if let p = live, let y = height(p, c) {
            let nr = rows.count, nc = rows.first?.count ?? 0
            c.marker.isHidden = false
            c.marker.position = SCNVector3(xPos(p.x, nc), y + 0.02, zPos(p.y, nr))
        } else {
            c.marker.isHidden = true
        }
    }

    private func xPos(_ col: Double, _ nc: Int) -> CGFloat { CGFloat(nc > 1 ? -1 + 2 * col / Double(nc - 1) : 0) }
    private func zPos(_ row: Double, _ nr: Int) -> CGFloat { CGFloat(nr > 1 ? 1 - 2 * row / Double(nr - 1) : 0) }
    private func yPos(_ v: Double, _ c: Coordinator) -> CGFloat { CGFloat(c.hi > c.lo ? (v - c.lo) / (c.hi - c.lo) * 0.9 : 0.45) }

    private func height(_ p: SIMD2<Double>, _ c: Coordinator) -> CGFloat? {
        let nr = rows.count, nc = rows.first?.count ?? 0
        guard nr > 1, nc > 1 else { return nil }
        let c0 = min(nc - 2, max(0, Int(p.x))), r0 = min(nr - 2, max(0, Int(p.y)))
        let fx = min(1, max(0, p.x - Double(c0))), fy = min(1, max(0, p.y - Double(r0)))
        let v = rows[r0][c0] * (1 - fx) * (1 - fy) + rows[r0][c0 + 1] * fx * (1 - fy)
              + rows[r0 + 1][c0] * (1 - fx) * fy + rows[r0 + 1][c0 + 1] * fx * fy
        return yPos(v, c)
    }

    private func rebuild(_ c: Coordinator) {
        let nr = rows.count, nc = rows.first?.count ?? 0
        guard nr > 1, nc > 1, rows.allSatisfy({ $0.count == nc }) else {
            c.surface.geometry = nil; c.wire.geometry = nil; return
        }
        let flat = rows.flatMap { $0 }
        c.lo = flat.min() ?? 0; c.hi = flat.max() ?? 1

        var verts: [SCNVector3] = []
        var colors: [Float] = []
        for r in 0..<nr {
            for col in 0..<nc {
                let v = rows[r][col]
                verts.append(SCNVector3(xPos(Double(col), nc), yPos(v, c), zPos(Double(r), nr)))
                let t = c.hi > c.lo ? (v - c.lo) / (c.hi - c.lo) : 0.5
                let k = heatColor(t).usingColorSpace(.sRGB) ?? .gray
                // vertex colours are read as linear: convert from sRGB so they match the grid
                func lin(_ x: CGFloat) -> Float { Float(pow(Double(x), 2.2)) }
                colors += [lin(k.redComponent), lin(k.greenComponent), lin(k.blueComponent), 1]
            }
        }
        var tris: [UInt32] = []
        var lines: [UInt32] = []
        func i(_ r: Int, _ col: Int) -> UInt32 { UInt32(r * nc + col) }
        for r in 0..<nr {
            for col in 0..<nc {
                if col + 1 < nc { lines += [i(r, col), i(r, col + 1)] }
                if r + 1 < nr { lines += [i(r, col), i(r + 1, col)] }
                if r + 1 < nr, col + 1 < nc {
                    tris += [i(r, col), i(r, col + 1), i(r + 1, col + 1), i(r, col), i(r + 1, col + 1), i(r + 1, col)]
                }
            }
        }
        let pos = SCNGeometrySource(vertices: verts)
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let col = SCNGeometrySource(data: colorData, semantic: .color, vectorCount: verts.count, usesFloatComponents: true,
                                    componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let surf = SCNGeometry(sources: [pos, col], elements: [SCNGeometryElement(indices: tris, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.isDoubleSided = true
        surf.materials = [m]
        c.surface.geometry = surf

        let wire = SCNGeometry(sources: [pos], elements: [SCNGeometryElement(indices: lines, primitiveType: .line)])
        let wm = SCNMaterial()
        wm.lightingModel = .constant
        wm.diffuse.contents = NSColor.black.withAlphaComponent(0.45)
        wire.materials = [wm]
        c.wire.geometry = wire
        c.wire.position = SCNVector3(0, 0.002, 0)
    }
}
