// Copied from https://github.com/vanderhaka/scan3d (commit 6cf5da6), Scan3D/PrintMeshRepair.swift.
// MIT License, Copyright (c) 2026 Scan3D Contributors. See scan3d-LICENSE.txt.
import Foundation
import simd

/// Indexed triangle mesh in millimetres, Z up.
struct PrintMesh {
    var vertices: [SIMD3<Float>]
    var triangles: [SIMD3<UInt32>]
    var isZUp = true

    var isEmpty: Bool { vertices.isEmpty || triangles.isEmpty }
    var maxExtentMM: Float {
        let d = boundingBox.max - boundingBox.min
        return max(d.x, d.y, d.z)
    }
    var boundingBox: (min: SIMD3<Float>, max: SIMD3<Float>) {
        vertices.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) {
            (simd_min($0.0, $1), simd_max($0.1, $1))
        }
    }
}

extension PrintMesh {
    /// Welds coincident vertices within a scale-safe tolerance (stitching USDZ UV seams into
    /// manifold connectivity) and removes degenerate, duplicate, and back-to-back opposing faces.
    func welded(toleranceMM: Float = 0.01) -> PrintMesh {
        guard !isEmpty, toleranceMM.isFinite, toleranceMM > 0 else { return self }

        let extent = maxExtentMM
        let safeTol = extent.isFinite && extent > 0
            ? min(toleranceMM, max(1e-4, extent * 1e-4))
            : toleranceMM

        struct QuantizedKey: Hashable {
            let x: Int64
            let y: Int64
            let z: Int64
        }

        let invTol = 1.0 / Double(safeTol)
        var map: [QuantizedKey: Int] = [:]
        map.reserveCapacity(vertices.count)

        var sums: [SIMD3<Double>] = []
        var counts: [Int] = []
        sums.reserveCapacity(vertices.count)
        counts.reserveCapacity(vertices.count)

        var remap = [Int](repeating: -1, count: vertices.count)
        let limit = Double(1 << 60)

        for (i, v) in vertices.enumerated() {
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite else { continue }
            let kx = (Double(v.x) * invTol).rounded()
            let ky = (Double(v.y) * invTol).rounded()
            let kz = (Double(v.z) * invTol).rounded()
            guard kx.isFinite, ky.isFinite, kz.isFinite else { continue }
            let key = QuantizedKey(
                x: Int64(max(-limit, min(limit, kx))),
                y: Int64(max(-limit, min(limit, ky))),
                z: Int64(max(-limit, min(limit, kz)))
            )

            let idx: Int
            if let existing = map[key] {
                idx = existing
            } else {
                idx = sums.count
                map[key] = idx
                sums.append(.zero)
                counts.append(0)
            }
            sums[idx] += SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
            counts[idx] += 1
            remap[i] = idx
        }

        var weldedVerts: [SIMD3<Float>] = []
        weldedVerts.reserveCapacity(sums.count)
        for i in sums.indices {
            let avg = sums[i] / Double(max(counts[i], 1))
            weldedVerts.append(SIMD3<Float>(Float(avg.x), Float(avg.y), Float(avg.z)))
        }

        var newTris = deduplicatedTriangles(from: triangles, remap: remap, vertexCount: vertices.count)
        if newTris.isEmpty {
            return self
        }
        return PrintMesh(vertices: weldedVerts, triangles: newTris, isZUp: isZUp).compacted()
    }

    /// Removes unreferenced vertices and remaps triangle indices densely to `0..<vertices.count`.
    func compacted() -> PrintMesh {
        guard !isEmpty else { return self }
        var remap = [Int32](repeating: -1, count: vertices.count)
        var outVerts: [SIMD3<Float>] = []
        outVerts.reserveCapacity(vertices.count)
        var outTris: [SIMD3<UInt32>] = []
        outTris.reserveCapacity(triangles.count)

        @inline(__always)
        func mapVertex(_ idx: Int) -> UInt32 {
            let existing = remap[idx]
            if existing >= 0 { return UInt32(existing) }
            let next = Int32(outVerts.count)
            remap[idx] = next
            outVerts.append(vertices[idx])
            return UInt32(next)
        }

        for tri in triangles {
            let i0 = Int(tri.x), i1 = Int(tri.y), i2 = Int(tri.z)
            guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { continue }
            guard i0 != i1, i1 != i2, i0 != i2 else { continue }
            outTris.append(SIMD3<UInt32>(mapVertex(i0), mapVertex(i1), mapVertex(i2)))
        }

        return PrintMesh(vertices: outVerts, triangles: outTris, isZUp: isZUp)
    }

    /// Slices the bottom `cutHeightMM` off a Z-up mesh along a clean horizontal plane
    /// (`Z = minZ + cutHeightMM`) using 3-state vertex classification (reusing on-plane vertices),
    /// clips all straddling triangles without duplicate slivers, and caps nested/hollow cross-sections
    /// with hole-aware downward-facing (`-Z`) ear-clipped triangles.
    func trimmingBottom(byMM cutHeightMM: Float) -> PrintMesh {
        guard !isEmpty, cutHeightMM.isFinite, cutHeightMM > 0.05 else { return self }

        let bounds = boundingBox
        let totalHeight = bounds.max.z - bounds.min.z
        let clampedCut = min(cutHeightMM, totalHeight * 0.75)
        guard clampedCut > 0.05 else { return self }
        let cutZ = bounds.min.z + clampedCut
        let eps: Float = 1e-3

        // 3-state classification: -1 = below, 0 = on plane (snapped cleanly to cutZ), +1 = above.
        var outVerts = vertices
        var side = [Int8](repeating: 0, count: outVerts.count)
        for i in outVerts.indices {
            let dz = outVerts[i].z - cutZ
            if dz > eps {
                side[i] = 1
            } else if dz < -eps {
                side[i] = -1
            } else {
                side[i] = 0
                outVerts[i].z = cutZ
            }
        }

        var outTris: [SIMD3<UInt32>] = []
        outTris.reserveCapacity(triangles.count)

        struct EdgePair: Hashable {
            let a: Int
            let b: Int
        }
        var edgeSplitCache: [EdgePair: UInt32] = [:]

        func splitEdge(_ i0: UInt32, _ i1: UInt32) -> UInt32 {
            let a = Int(i0), b = Int(i1)
            let key = a < b ? EdgePair(a: a, b: b) : EdgePair(a: b, b: a)
            if let cached = edgeSplitCache[key] { return cached }
            let p0 = outVerts[a]
            let p1 = outVerts[b]
            let dz = p1.z - p0.z
            let t = abs(dz) > 1e-9 ? max(0, min(1, (cutZ - p0.z) / dz)) : 0.5
            let p = SIMD3<Float>(
                p0.x + (p1.x - p0.x) * t,
                p0.y + (p1.y - p0.y) * t,
                cutZ
            )
            let idx = UInt32(outVerts.count)
            outVerts.append(p)
            edgeSplitCache[key] = idx
            return idx
        }

        // Directed boundary edges on Z = cutZ with orientation matching the downward (-Z) cap.
        var cutNext: [UInt32: [UInt32]] = [:]

        @inline(__always)
        func recordCapEdge(_ from: UInt32, _ to: UInt32) {
            if from != to {
                cutNext[from, default: []].append(to)
            }
        }

        for tri in triangles {
            let i0 = tri.x, i1 = tri.y, i2 = tri.z
            let s0 = side[Int(i0)], s1 = side[Int(i1)], s2 = side[Int(i2)]

            // Discard triangles completely below or lying flat on the cut plane.
            if s0 <= 0 && s1 <= 0 && s2 <= 0 {
                continue
            }

            // Keep triangles with no vertex strictly below cutZ.
            if s0 >= 0 && s1 >= 0 && s2 >= 0 {
                outTris.append(tri)
                // If an edge lies right on Z = cutZ (two vertices have side == 0 and the 3rd is +1),
                // record the reversed edge so the bottom cap stitches seamlessly onto it.
                if s0 == 0 && s1 == 0 {
                    recordCapEdge(i1, i0)
                } else if s1 == 0 && s2 == 0 {
                    recordCapEdge(i2, i1)
                } else if s2 == 0 && s0 == 0 {
                    recordCapEdge(i0, i2)
                }
                continue
            }

            let aboveCount = (s0 > 0 ? 1 : 0) + (s1 > 0 ? 1 : 0) + (s2 > 0 ? 1 : 0)
            let belowCount = (s0 < 0 ? 1 : 0) + (s1 < 0 ? 1 : 0) + (s2 < 0 ? 1 : 0)

            if aboveCount == 1 && belowCount == 2 {
                // Rotate so `a` is the single vertex above.
                let a: UInt32, b: UInt32, c: UInt32
                if s0 > 0 { a = i0; b = i1; c = i2 }
                else if s1 > 0 { a = i1; b = i2; c = i0 }
                else { a = i2; b = i0; c = i1 }
                let ab = splitEdge(a, b)
                let ca = splitEdge(c, a)
                if a != ab, ab != ca, ca != a {
                    outTris.append(SIMD3(a, ab, ca))
                    recordCapEdge(ca, ab)
                }
            } else if aboveCount == 2 && belowCount == 1 {
                // Rotate so `a` is the single vertex below.
                let a: UInt32, b: UInt32, c: UInt32
                if s0 < 0 { a = i0; b = i1; c = i2 }
                else if s1 < 0 { a = i1; b = i2; c = i0 }
                else { a = i2; b = i0; c = i1 }
                let ab = splitEdge(a, b)
                let ca = splitEdge(c, a)
                if ab != b, b != c, ab != c {
                    outTris.append(SIMD3(ab, b, c))
                }
                if ab != c, c != ca, ab != ca {
                    outTris.append(SIMD3(ab, c, ca))
                }
                recordCapEdge(ab, ca)
            } else {
                // Exactly 1 above (+1), 1 on-plane (0), 1 below (-1).
                // Rotate so `on` is the vertex with side == 0.
                let on: UInt32, nextV: UInt32, prevV: UInt32
                let nextSide: Int8
                if s0 == 0 { on = i0; nextV = i1; prevV = i2; nextSide = s1 }
                else if s1 == 0 { on = i1; nextV = i2; prevV = i0; nextSide = s2 }
                else { on = i2; nextV = i0; prevV = i1; nextSide = s0 }

                let split = splitEdge(nextV, prevV)
                if nextSide > 0 {
                    // nextV is above, prevV is below -> kept triangle is (on, nextV, split).
                    // Its cut-plane edge runs split -> on, so cap edge runs on -> split.
                    if on != nextV, nextV != split, on != split {
                        outTris.append(SIMD3(on, nextV, split))
                        recordCapEdge(on, split)
                    }
                } else {
                    // prevV is above, nextV is below -> kept triangle is (on, split, prevV).
                    // Its cut-plane edge runs on -> split, so cap edge runs split -> on.
                    if on != split, split != prevV, on != prevV {
                        outTris.append(SIMD3(on, split, prevV))
                        recordCapEdge(split, on)
                    }
                }
            }
        }

        // Trace closed planar loops on Z = cutZ and cap with hole-aware 2D triangulation (keeps vases/tubes hollow!).
        let loops = traceLoops(from: cutNext)
        let capTris = triangulatePlanarLoopsWithHolesXY(loops: loops, vertices: outVerts)
        outTris.append(contentsOf: capTris)

        guard !outTris.isEmpty else { return self }
        return PrintMesh(vertices: outVerts, triangles: outTris, isZUp: isZUp).compacted()
    }

    // MARK: - Triangle Deduplication

    private func deduplicatedTriangles(
        from source: [SIMD3<UInt32>],
        remap: [Int],
        vertexCount: Int
    ) -> [SIMD3<UInt32>] {
        struct UnorderedTriKey: Hashable {
            let a: Int
            let b: Int
            let c: Int

            init(_ i0: Int, _ i1: Int, _ i2: Int) {
                var x = i0, y = i1, z = i2
                if x > y { swap(&x, &y) }
                if y > z { swap(&y, &z) }
                if x > y { swap(&x, &y) }
                self.a = x
                self.b = y
                self.c = z
            }
        }

        var seen = Set<UnorderedTriKey>()
        seen.reserveCapacity(source.count)
        var out: [SIMD3<UInt32>] = []
        out.reserveCapacity(source.count)

        for tri in source {
            let i0 = Int(tri.x), i1 = Int(tri.y), i2 = Int(tri.z)
            guard i0 < vertexCount, i1 < vertexCount, i2 < vertexCount else { continue }
            let a = remap[i0], b = remap[i1], c = remap[i2]
            guard a >= 0, b >= 0, c >= 0, a != b, b != c, a != c else { continue }
            if seen.insert(UnorderedTriKey(a, b, c)).inserted {
                out.append(SIMD3<UInt32>(UInt32(a), UInt32(b), UInt32(c)))
            }
        }
        return out
    }

    private func traceLoops(from adjacency: [UInt32: [UInt32]]) -> [[UInt32]] {
        var remaining = adjacency
        for key in remaining.keys {
            remaining[key]?.sort()
        }
        var loops: [[UInt32]] = []

        while let start = remaining.keys.sorted().first(where: { !(remaining[$0]?.isEmpty ?? true) }) {
            var path: [UInt32] = [start]
            var indexInPath: [UInt32: Int] = [start: 0]
            var current = start

            while let nextList = remaining[current], !nextList.isEmpty {
                let next = nextList[0]
                if nextList.count == 1 {
                    remaining.removeValue(forKey: current)
                } else {
                    remaining[current]?.removeFirst()
                }

                if next == start {
                    if path.count >= 3 {
                        loops.append(path)
                    }
                    break
                }

                if let splitIndex = indexInPath[next] {
                    // Pinch vertex (figure-8): extract the closed sub-loop AND continue tracing
                    // from `next` so the prefix edges are never discarded!
                    let subLoop = Array(path[splitIndex...])
                    if subLoop.count >= 3 {
                        loops.append(subLoop)
                    }
                    for removed in path[(splitIndex + 1)...] {
                        indexInPath.removeValue(forKey: removed)
                    }
                    path.removeSubrange((splitIndex + 1)...)
                    current = next
                    continue
                }

                indexInPath[next] = path.count
                path.append(next)
                current = next
            }
        }

        return loops
    }

    // MARK: - Hole-Aware Planar Capping (Earcut-Style Bridge + Ear Clipping)

    private func triangulatePlanarLoopsWithHolesXY(
        loops: [[UInt32]],
        vertices: [SIMD3<Float>]
    ) -> [SIMD3<UInt32>] {
        struct PlanarLoop {
            let vertices: [UInt32]
            let pts: [SIMD2<Float>]
            let signedArea2: Float
        }

        var outers: [PlanarLoop] = []
        var holes: [PlanarLoop] = []

        for loop in loops where loop.count >= 3 {
            let pts = loop.map { SIMD2<Float>(vertices[Int($0)].x, vertices[Int($0)].y) }
            let area2 = signedArea2D(pts)
            guard abs(area2) > 1e-6 else { continue }
            // Downward (-Z) outer cap loops run CW (negative signedArea2); inner holes run CCW (positive).
            if area2 < 0 {
                outers.append(PlanarLoop(vertices: loop, pts: pts, signedArea2: area2))
            } else {
                holes.append(PlanarLoop(vertices: loop, pts: pts, signedArea2: area2))
            }
        }

        // If every loop had positive area (e.g. an inverted shell), cap them conservatively as CW outers.
        if outers.isEmpty && !holes.isEmpty {
            outers = holes.map {
                PlanarLoop(vertices: $0.vertices.reversed(), pts: $0.pts.reversed(), signedArea2: -$0.signedArea2)
            }
            holes.removeAll()
        }

        // Group each inner hole under its smallest containing outer loop.
        var assignedHoles = [[PlanarLoop]](repeating: [], count: outers.count)
        for hole in holes {
            guard let samplePt = hole.pts.first else { continue }
            var bestOuter: Int?
            var smallestAbsArea = Float.greatestFiniteMagnitude
            for (idx, outer) in outers.enumerated() {
                if pointInPolygon2D(samplePt, polygon: outer.pts) {
                    let absArea = abs(outer.signedArea2)
                    if absArea < smallestAbsArea {
                        smallestAbsArea = absArea
                        bestOuter = idx
                    }
                }
            }
            if let bestOuter {
                assignedHoles[bestOuter].append(hole)
            }
        }

        var allTriangles: [SIMD3<UInt32>] = []
        for (idx, outer) in outers.enumerated() {
            var mergedLoop = outer.vertices
            var mergedPts = outer.pts

            // Sort holes right-to-left by maximum X vertex so bridges never cross unprocessed holes.
            let sortedHoles = assignedHoles[idx].sorted { lhs, rhs in
                let maxX1 = lhs.pts.map(\.x).max() ?? -.infinity
                let maxX2 = rhs.pts.map(\.x).max() ?? -.infinity
                return maxX1 > maxX2
            }

            for hole in sortedHoles {
                if let bridged = bridgeHole(
                    outerLoop: mergedLoop,
                    outerPts: mergedPts,
                    holeLoop: hole.vertices,
                    holePts: hole.pts
                ) {
                    mergedLoop = bridged.loop
                    mergedPts = bridged.pts
                }
            }

            let tris = earClip2D(loop: mergedLoop, points2D: mergedPts, desiredCCW: false, preserveWinding: true)
            allTriangles.append(contentsOf: tris)
        }

        return allTriangles
    }

    private func bridgeHole(
        outerLoop: [UInt32],
        outerPts: [SIMD2<Float>],
        holeLoop: [UInt32],
        holePts: [SIMD2<Float>]
    ) -> (loop: [UInt32], pts: [SIMD2<Float>])? {
        guard !outerLoop.isEmpty, !holeLoop.isEmpty else { return nil }

        // Find rightmost vertex in the hole.
        var holeRightIdx = 0
        for i in 1..<holePts.count where holePts[i].x > holePts[holeRightIdx].x {
            holeRightIdx = i
        }
        let hPt = holePts[holeRightIdx]

        // Find closest outer vertex strictly to the right (or nearest overall) to connect cleanly.
        var bestOuterIdx = 0
        var bestDistSq = Float.greatestFiniteMagnitude
        for i in 0..<outerPts.count {
            let oPt = outerPts[i]
            let dx = oPt.x - hPt.x
            let dy = oPt.y - hPt.y
            let distSq = dx * dx + dy * dy
            let penalty: Float = dx >= -1e-4 ? 1.0 : 100.0
            let score = distSq * penalty
            if score < bestDistSq {
                bestDistSq = score
                bestOuterIdx = i
            }
        }

        // Splice: outer[0...bestOuterIdx] + hole rotated from holeRightIdx + hole[holeRightIdx] + outer[bestOuterIdx...]
        var newLoop: [UInt32] = []
        var newPts: [SIMD2<Float>] = []
        newLoop.reserveCapacity(outerLoop.count + holeLoop.count + 2)
        newPts.reserveCapacity(outerPts.count + holePts.count + 2)

        for i in 0...bestOuterIdx {
            newLoop.append(outerLoop[i])
            newPts.append(outerPts[i])
        }
        for step in 0...holeLoop.count {
            let idx = (holeRightIdx + step) % holeLoop.count
            newLoop.append(holeLoop[idx])
            newPts.append(holePts[idx])
        }
        for i in bestOuterIdx..<outerLoop.count {
            newLoop.append(outerLoop[i])
            newPts.append(outerPts[i])
        }
        return (newLoop, newPts)
    }

    /// Projects a 3D boundary loop onto its Newell normal plane and triangulates strictly preserving `loop` winding.
    private func triangulateLoop3DPreservingWinding(loop: [UInt32], vertices: [SIMD3<Float>]) -> [SIMD3<UInt32>] {
        var normal = SIMD3<Float>.zero
        for i in 0..<loop.count {
            let curr = vertices[Int(loop[i])]
            let next = vertices[Int(loop[(i + 1) % loop.count])]
            normal.x += (curr.y - next.y) * (curr.z + next.z)
            normal.y += (curr.z - next.z) * (curr.x + next.x)
            normal.z += (curr.x - next.x) * (curr.y + next.y)
        }
        let len = simd_length(normal)
        guard len.isFinite, len > 1e-8 else { return [] }
        let n = normal / len

        let ref: SIMD3<Float> = abs(n.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        let u = simd_normalize(simd_cross(n, ref))
        let v = simd_cross(n, u)

        let origin = vertices[Int(loop[0])]
        let pts2D: [SIMD2<Float>] = loop.map {
            let d = vertices[Int($0)] - origin
            return SIMD2<Float>(simd_dot(d, u), simd_dot(d, v))
        }

        // Because (u, v, n) is right-handed and `n` is Newell's normal for `loop`,
        // the projected 2D polygon is CCW (`desiredCCW: true`); never reverse `loop`!
        let area2 = signedArea2D(pts2D)
        guard area2 > 0 else { return [] }
        return earClip2D(loop: loop, points2D: pts2D, desiredCCW: true, preserveWinding: true)
    }

    private func signedArea2D(_ pts: [SIMD2<Float>]) -> Float {
        var area2: Float = 0
        for i in 0..<pts.count {
            let a = pts[i]
            let b = pts[(i + 1) % pts.count]
            area2 += (a.x * b.y - b.x * a.y)
        }
        return area2
    }

    private func pointInPolygon2D(_ pt: SIMD2<Float>, polygon: [SIMD2<Float>]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            if ((pi.y > pt.y) != (pj.y > pt.y)) {
                let xIntersect = (pj.x - pi.x) * (pt.y - pi.y) / (pj.y - pi.y) + pi.x
                if pt.x < xIntersect {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    private func earClip2D(
        loop: [UInt32],
        points2D: [SIMD2<Float>],
        desiredCCW: Bool,
        preserveWinding: Bool
    ) -> [SIMD3<UInt32>] {
        guard loop.count >= 3 else { return [] }

        var polyIndices = Array(0..<loop.count)
        if !preserveWinding {
            let isCCW = signedArea2D(points2D) >= 0
            if isCCW != desiredCCW {
                polyIndices.reverse()
            }
        }

        // Scale epsilon relative to polygon bounding size so tiny scaled parts work cleanly.
        var minP = points2D[0], maxP = points2D[0]
        for p in points2D.dropFirst() {
            minP = simd_min(minP, p)
            maxP = simd_max(maxP, p)
        }
        let span = max(maxP.x - minP.x, maxP.y - minP.y, 1e-3)
        let areaEps = span * span * 1e-9

        func cross2D(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }

        func pointInTriangle(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
            let sign: Float = desiredCCW ? 1 : -1
            let d1 = cross2D(a, b, p) * sign
            let d2 = cross2D(b, c, p) * sign
            let d3 = cross2D(c, a, p) * sign
            return d1 >= -areaEps && d2 >= -areaEps && d3 >= -areaEps
        }

        var result: [SIMD3<UInt32>] = []
        result.reserveCapacity(loop.count - 2)

        let sign: Float = desiredCCW ? 1 : -1
        var guardCounter = polyIndices.count * polyIndices.count

        while polyIndices.count > 3 && guardCounter > 0 {
            guardCounter -= 1
            var earFound = false

            for i in 0..<polyIndices.count {
                let prev = polyIndices[(i + polyIndices.count - 1) % polyIndices.count]
                let curr = polyIndices[i]
                let next = polyIndices[(i + 1) % polyIndices.count]

                let a = points2D[prev]
                let b = points2D[curr]
                let c = points2D[next]

                if cross2D(a, b, c) * sign <= areaEps { continue }

                let minX = min(a.x, b.x, c.x) - 1e-5
                let maxX = max(a.x, b.x, c.x) + 1e-5
                let minY = min(a.y, b.y, c.y) - 1e-5
                let maxY = max(a.y, b.y, c.y) + 1e-5

                var containsOther = false
                for j in 0..<polyIndices.count {
                    let test = polyIndices[j]
                    if test == prev || test == curr || test == next { continue }
                    let tp = points2D[test]
                    if tp.x < minX || tp.x > maxX || tp.y < minY || tp.y > maxY { continue }
                    if loop[test] == loop[prev] || loop[test] == loop[curr] || loop[test] == loop[next] { continue }
                    if pointInTriangle(tp, a, b, c) {
                        containsOther = true
                        break
                    }
                }
                if containsOther { continue }

                result.append(SIMD3(loop[prev], loop[curr], loop[next]))
                polyIndices.remove(at: i)
                earFound = true
                break
            }

            if !earFound { break }
        }

        if polyIndices.count == 3 {
            let i0 = loop[polyIndices[0]], i1 = loop[polyIndices[1]], i2 = loop[polyIndices[2]]
            if i0 != i1, i1 != i2, i0 != i2 {
                result.append(SIMD3(i0, i1, i2))
            }
        }

        return result
    }
}
