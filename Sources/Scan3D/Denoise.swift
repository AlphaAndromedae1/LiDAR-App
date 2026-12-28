// Swift port of scan3d_bilateral_denoise from https://github.com/vanderhaka/scan3d (commit 6cf5da6),
// Scan3D/Vendor/GeometryEngine/PrintGeometryEngine.cpp. Bilateral normal filtering (Zheng et al. 2011).
// MIT License, Copyright (c) 2026 Scan3D Contributors. See scan3d-LICENSE.txt.
import Foundation
import simd

enum Smoothing: String, CaseIterable, Identifiable {
    case off, light, medium
    var id: Self { self }
}

extension PrintMesh {
    /// Flattens noise on faces while keeping sharp edges. Needs welded vertices.
    func denoised(_ level: Smoothing) -> PrintMesh {
        let (normalPasses, vertexPasses, sigmaRange): (Int, Int, Float)
        switch level {
        case .off: return self
        case .light: (normalPasses, vertexPasses, sigmaRange) = (8, 6, 0.48)
        case .medium: (normalPasses, vertexPasses, sigmaRange) = (14, 9, 0.64)
        }
        guard !isEmpty else { return self }

        var verts = vertices
        let faces = triangles.map { [Int($0.x), Int($0.y), Int($0.z)] }
        var vertexFaces = [[Int]](repeating: [], count: verts.count)
        for (f, face) in faces.enumerated() {
            for v in face { vertexFaces[v].append(f) }
        }

        func centroid(_ face: [Int]) -> SIMD3<Float> { (verts[face[0]] + verts[face[1]] + verts[face[2]]) / 3 }
        var centroids = faces.map(centroid)
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: faces.count)
        var areas = [Float](repeating: 0, count: faces.count)
        var edgeSum: Float = 0
        for (f, face) in faces.enumerated() {
            let a = verts[face[0]], b = verts[face[1]], c = verts[face[2]]
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            areas[f] = length / 2
            if length > 1e-10 { normals[f] = cross / length }
            edgeSum += simd_distance(a, b) + simd_distance(b, c) + simd_distance(c, a)
        }
        let averageEdge = edgeSum / Float(faces.count * 3)
        let sigmaSpace = max(1e-4, averageEdge * 1.25)

        // Faces sharing at least one vertex.
        let neighbors = faces.enumerated().map { f, face in
            Set(face.flatMap { vertexFaces[$0] }).subtracting([f]).sorted()
        }

        for _ in 0..<normalPasses {
            var next = normals
            for f in faces.indices where areas[f] > 1e-12 {
                var sum = normals[f] * areas[f]
                for j in neighbors[f] where areas[j] > 1e-12 {
                    let space = simd_length_squared(centroids[f] - centroids[j]) / (2 * sigmaSpace * sigmaSpace)
                    let range = simd_length_squared(normals[f] - normals[j]) / (2 * sigmaRange * sigmaRange)
                    sum += normals[j] * (areas[j] * exp(-space - range))
                }
                let length = simd_length(sum)
                if length > 1e-10 { next[f] = sum / length }
            }
            normals = next
        }

        // Move each vertex to fit the filtered normals.
        let maxStep = averageEdge * 0.45
        for _ in 0..<vertexPasses {
            centroids = faces.map(centroid)
            var next = verts
            for v in verts.indices where !vertexFaces[v].isEmpty {
                var delta = SIMD3<Float>.zero
                for f in vertexFaces[v] {
                    delta += normals[f] * simd_dot(normals[f], centroids[f] - verts[v])
                }
                delta /= Float(vertexFaces[v].count)
                let length = simd_length(delta)
                if length > maxStep && length > 1e-9 { delta *= maxStep / length }
                next[v] = verts[v] + delta
            }
            verts = next
        }
        return PrintMesh(vertices: verts, triangles: triangles, isZUp: isZUp)
    }

    /// Edges used by only one triangle. Zero means the mesh has no holes.
    var openEdgeCount: Int {
        var uses: [SIMD2<UInt32>: Int] = [:]
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                uses[SIMD2(min(a, b), max(a, b)), default: 0] += 1
            }
        }
        return uses.values.filter { $0 == 1 }.count
    }
}
