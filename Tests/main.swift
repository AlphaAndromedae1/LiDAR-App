import Foundation
import simd

// A 100 x 200 mm triangle (in metres, Y up), moved 0.3 m along Z by its parent.
let usda = """
#usda 1.0
(
    metersPerUnit = 1
    upAxis = "Y"
)
def Xform "root" {
    double3 xformOp:translate = (0, 0, 0.3)
    uniform token[] xformOpOrder = ["xformOp:translate"]
    def Mesh "triangle" {
        int[] faceVertexCounts = [3]
        int[] faceVertexIndices = [0, 1, 2]
        point3f[] points = [(0, 0, 0), (0.1, 0, 0), (0, 0.2, 0)]
    }
}
"""
let folder = FileManager.default.temporaryDirectory
let model = folder.appendingPathComponent("test.usda")
let output = folder.appendingPathComponent("test.stl")
try usda.write(to: model, atomically: true, encoding: .utf8)
try writeSTL(from: model, to: output)

let stl = try Data(contentsOf: output)
precondition(stl.count == 84 + 50, "expected one triangle, got \(stl.count) bytes")
let values: [Float] = stl.withUnsafeBytes { raw in
    (0..<12).map { raw.loadUnaligned(fromByteOffset: 84 + $0 * 4, as: Float.self) }
}
let expected: [Float] = [0, -1, 0, 0, -300, 0, 100, -300, 0, 0, -300, 200]
precondition(zip(values, expected).allSatisfy { abs($0 - $1) < 0.01 }, "wrong values: \(values)")
let height = try writeSTL(from: model, to: output, scale: 2).height
precondition(abs(height - 400) < 0.01, "wrong scaled height: \(height)")
precondition(scaleFactor(model: 100, real: 101) == 1.01)
precondition(scaleFactor(model: 0, real: 5) == nil && scaleFactor(model: 10, real: -10) == nil)
precondition(scaleFactor(model: 100, real: 1000) == nil, "a unit mistake must be refused")

// A cube of side `size` mm, each face split into an n x n grid, normals outward (inward if `flipped`).
func cube(_ size: Float, n: Int = 10, offset: Float = 0, flipped: Bool = false) -> PrintMesh {
    var mesh = PrintMesh(vertices: [], triangles: [])
    let x = SIMD3<Float>(size, 0, 0), y = SIMD3<Float>(0, size, 0), z = SIMD3<Float>(0, 0, size)
    let faces = [(SIMD3<Float>.zero, y, x), (z, x, y), (.zero, x, z), (y, z, x), (.zero, z, y), (x, y, z)]
    for (origin, u, v) in faces {
        let first = UInt32(mesh.vertices.count)
        for j in 0...n {
            for i in 0...n {
                mesh.vertices.append(origin + u * (Float(i) / Float(n)) + v * (Float(j) / Float(n))
                    + SIMD3(repeating: offset))
            }
        }
        for j in 0..<n {
            for i in 0..<n {
                let a = first + UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                mesh.triangles += flipped ? [SIMD3(a, d, b), SIMD3(a, c, d)] : [SIMD3(a, b, d), SIMD3(a, d, c)]
            }
        }
    }
    return mesh
}

func volume(_ mesh: PrintMesh) -> Float {
    mesh.triangles.reduce(0) {
        $0 + simd_dot(mesh.vertices[Int($1.x)],
                      simd_cross(mesh.vertices[Int($1.y)], mesh.vertices[Int($1.z)])) / 6
    }
}

// Cutting 10 mm off a solid cube leaves a closed 100 x 100 x 90 block.
let solid = cube(100).welded()
precondition(solid.health.openEdges == 0, "test cube is open")
let cut = solid.trimmingBottom(byMM: 10)
precondition(cut.health.openEdges == 0, "cut left \(cut.health.openEdges) open edges")
precondition(abs(cut.boundingBox.min.z - 10) < 0.01)
precondition(abs(volume(cut) - 900_000) < 100, "wrong volume \(volume(cut))")

// A hollow cube must stay hollow: the cap is a ring, not a filled square.
var shell = cube(100)
let inner = cube(60, offset: 20, flipped: true)
let first = UInt32(shell.vertices.count)
shell.vertices += inner.vertices
shell.triangles += inner.triangles.map { $0 &+ first }
let ring = shell.welded().trimmingBottom(byMM: 50)
precondition(ring.health.openEdges == 0, "hollow cut left \(ring.health.openEdges) open edges")
precondition(abs(volume(ring) - (500_000 - 108_000)) < 500, "wrong hollow volume \(volume(ring))")

// Smoothing leaves a clean cube alone, corners included.
for level in [Smoothing.light, .medium] {
    let moved = zip(solid.denoised(level).vertices, solid.vertices).map { simd_distance($0, $1) }.max()!
    precondition(moved < 0.2, "\(level) moved a clean cube by \(moved) mm")
}

// Smoothing flattens noise on a face and keeps the cube's corners.
var noisy = solid
for i in noisy.vertices.indices {
    let v = noisy.vertices[i]
    if abs(v.z - 100) < 0.01 && v.x > 0 && v.x < 100 && v.y > 0 && v.y < 100 {
        noisy.vertices[i].z += i % 2 == 0 ? 0.8 : -0.8
    }
}
func roughness(_ mesh: PrintMesh) -> Float {
    var sum: Float = 0
    for (i, v) in mesh.vertices.enumerated() {
        let o = solid.vertices[i]
        if abs(o.z - 100) < 0.01 { sum += abs(v.z - 100) }
    }
    return sum
}
let smooth = noisy.denoised(.medium)
precondition(roughness(smooth) < roughness(noisy) / 2, "noise \(roughness(noisy)) -> \(roughness(smooth))")
let size = smooth.boundingBox.max - smooth.boundingBox.min
precondition(simd_reduce_max(simd_abs(size - 100)) < 1, "corners moved: \(size)")

// Loose parts and holes are found.
precondition(solid.health.pieces == 1 && shell.welded().health.pieces == 2)
var holed = solid
holed.triangles.removeLast()
precondition(holed.health.openEdges == 3)

// A full standing circle at the right height counts; the wrong height does not.
var record = ScanRecord(canTurnOver: true)
for angle in stride(from: -180.0, to: 180, by: 15) { record.addPicture(azimuth: angle, elevation: 80) }
precondition(record.percent(.standing) == 0 && record.largestGap(.standing) == 360)
for angle in stride(from: -180.0, to: 180, by: 15) { record.addPicture(azimuth: angle, elevation: 30) }
precondition(record.percent(.standing) == 100 && record.largestGap(.standing) == 0)
record.photos = 60
precondition(!printChecks(record: record, mesh: solid.health).allSatisfy(\.passed), "the underside was never seen")

// A gap across 0 degrees is measured whole, and fails.
record.advance()
for angle in stride(from: 60.0, through: 300, by: 15) { record.addPicture(azimuth: angle, elevation: 30) }
precondition(record.current == .oneSide && record.largestGap(.oneSide) == 90, "gap \(record.largestGap(.oneSide))")

// All circles done and a closed mesh is enough, also after saving and loading.
for angle in stride(from: 0.0, to: 360, by: 15) { record.addPicture(azimuth: angle, elevation: 30) }
record.advance()
for angle in stride(from: 0.0, to: 360, by: 15) { record.addPicture(azimuth: angle, elevation: 30) }
precondition(record.next == nil)
let loaded = try JSONDecoder().decode(ScanRecord.self, from: JSONEncoder().encode(record))
precondition(printChecks(record: loaded, mesh: solid.health).allSatisfy(\.passed))
precondition(!printChecks(record: loaded, mesh: holed.health).allSatisfy(\.passed))
precondition(!printChecks(record: nil, mesh: solid.health).allSatisfy(\.passed))
print("Checks passed")
