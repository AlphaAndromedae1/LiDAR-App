import Foundation
import ModelIO
import simd

struct STLError: LocalizedError {
    let errorDescription: String?
}

/// Factor that turns a length measured on the model into the real one. Nil if it looks like a typo.
func scaleFactor(model: Double, real: Double) -> Double? {
    guard model > 0, real > 0, (0.5...2).contains(real / model) else { return nil }
    return real / model
}

struct STLResult {
    let height: Float // millimetres
    let openEdges: Int // only counted when the mesh was cleaned up
}

/// Writes a binary STL in millimetres, Z up (what slicers expect), from a model in metres, Y up.
/// Smoothing and the bottom cut are optional; without them every triangle is written unchanged.
@discardableResult
func writeSTL(from model: URL, to output: URL, scale: Float = 1,
              smoothing: Smoothing = .off, trimBottom: Float = 0) throws -> STLResult {
    var mesh = try readMesh(from: model, scale: scale)
    var openEdges = 0
    if smoothing != .off || trimBottom > 0 {
        mesh = mesh.welded().denoised(smoothing).trimmingBottom(byMM: trimBottom)
        openEdges = mesh.openEdgeCount
    }
    guard !mesh.isEmpty else { throw STLError(errorDescription: "Model has no triangles") }

    var stl = Data(count: 80)
    withUnsafeBytes(of: UInt32(mesh.triangles.count).littleEndian) { stl.append(contentsOf: $0) }
    stl.reserveCapacity(84 + 50 * mesh.triangles.count)
    for t in mesh.triangles {
        let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
        let cross = simd_cross(b - a, c - a)
        let normal = simd_length(cross) > 0 ? simd_normalize(cross) : .zero
        for v in [normal, a, b, c] {
            for f in [v.x, v.y, v.z] {
                withUnsafeBytes(of: f.bitPattern.littleEndian) { stl.append(contentsOf: $0) }
            }
        }
        stl.append(contentsOf: [0, 0])
    }
    try stl.write(to: output, options: .atomic)
    let bounds = mesh.boundingBox
    return STLResult(height: bounds.max.z - bounds.min.z, openEdges: openEdges)
}

private func readMesh(from model: URL, scale: Float) throws -> PrintMesh {
    let asset = MDLAsset(url: model)
    var result = PrintMesh(vertices: [], triangles: [])

    for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
        let matrix = MDLTransform.globalTransform(with: mesh, atTime: 0)
        guard let positions = mesh.vertexAttributeData(
            forAttributeNamed: MDLVertexAttributePosition, as: .float3) else {
            throw STLError(errorDescription: "Model has no vertex positions")
        }
        let first = UInt32(result.vertices.count)
        for index in 0..<mesh.vertexCount {
            let p = (positions.dataStart + index * positions.stride).assumingMemoryBound(to: Float.self)
            let w = matrix * SIMD4(p[0], p[1], p[2], 1)
            result.vertices.append(SIMD3(w.x, -w.z, w.y) * 1000 * scale)
        }
        for case let part as MDLSubmesh in mesh.submeshes ?? [] {
            guard part.geometryType == .triangles else {
                throw STLError(errorDescription: "Model is not made of triangles")
            }
            let buffer = part.indexBuffer(asIndexType: .uInt32)
            let map = buffer.map()
            let indices = map.bytes.assumingMemoryBound(to: UInt32.self)
            for i in stride(from: 0, to: part.indexCount - 2, by: 3) {
                result.triangles.append(SIMD3(indices[i], indices[i + 1], indices[i + 2]) &+ first)
            }
            withExtendedLifetime(map) {}
        }
    }
    return result
}
