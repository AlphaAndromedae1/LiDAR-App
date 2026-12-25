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

/// Writes a binary STL in millimetres, Z up (what slicers expect), from a model in metres, Y up.
/// Returns the height of the written part in millimetres.
@discardableResult
func writeSTL(from model: URL, to output: URL, scale: Float = 1) throws -> Float {
    let asset = MDLAsset(url: model)
    var body = Data()
    var count: UInt32 = 0
    var low = Float.infinity, high = -Float.infinity

    for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
        let matrix = MDLTransform.globalTransform(with: mesh, atTime: 0)
        guard let positions = mesh.vertexAttributeData(
            forAttributeNamed: MDLVertexAttributePosition, as: .float3) else {
            throw STLError(errorDescription: "Model has no vertex positions")
        }
        func vertex(_ index: UInt32) -> SIMD3<Float> {
            let p = (positions.dataStart + Int(index) * positions.stride)
                .assumingMemoryBound(to: Float.self)
            let w = matrix * SIMD4(p[0], p[1], p[2], 1)
            return SIMD3(w.x, -w.z, w.y) * 1000 * scale
        }
        for case let part as MDLSubmesh in mesh.submeshes ?? [] {
            guard part.geometryType == .triangles else {
                throw STLError(errorDescription: "Model is not made of triangles")
            }
            let buffer = part.indexBuffer(asIndexType: .uInt32)
            let map = buffer.map()
            let indices = map.bytes.assumingMemoryBound(to: UInt32.self)
            for i in stride(from: 0, to: part.indexCount - 2, by: 3) {
                let a = vertex(indices[i]), b = vertex(indices[i + 1]), c = vertex(indices[i + 2])
                let cross = simd_cross(b - a, c - a)
                let normal = simd_length(cross) > 0 ? simd_normalize(cross) : .zero
                for v in [normal, a, b, c] {
                    for f in [v.x, v.y, v.z] {
                        withUnsafeBytes(of: f.bitPattern.littleEndian) { body.append(contentsOf: $0) }
                    }
                }
                body.append(contentsOf: [0, 0])
                low = min(low, a.z, b.z, c.z)
                high = max(high, a.z, b.z, c.z)
                count += 1
            }
            withExtendedLifetime(map) {}
        }
    }
    guard count > 0 else { throw STLError(errorDescription: "Model has no triangles") }

    var stl = Data(count: 80)
    withUnsafeBytes(of: count.littleEndian) { stl.append(contentsOf: $0) }
    stl.append(body)
    try stl.write(to: output, options: .atomic)
    return high - low
}
