import Foundation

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
let height = try writeSTL(from: model, to: output, scale: 2)
precondition(abs(height - 400) < 0.01, "wrong scaled height: \(height)")
precondition(scaleFactor(model: 100, real: 101) == 1.01)
precondition(scaleFactor(model: 0, real: 5) == nil && scaleFactor(model: 10, real: -10) == nil)
precondition(scaleFactor(model: 100, real: 1000) == nil, "a unit mistake must be refused")
print("STL check passed")
