// Circle coverage and print checks, adapted from https://github.com/macrokinetic-ai/lidar-scan-to-print
// (commit 6acbdc0): CircleProgress, ScanPass and EnoughToPrint in Sources/ScanToPrintCore.
// MIT License, Copyright (c) 2026 MacroKinetic MediaTech Limited. See lidar-scan-to-print-LICENSE.txt.
import Foundation

/// Which directions the object was photographed from. Saved with the scan as record.json.
struct ScanRecord: Codable {
    enum Circle: String, Codable {
        case standing, oneSide, otherSide, low, higher

        /// Phone heights that count, in degrees: 0 is level with the object, 90 is straight above.
        var heights: ClosedRange<Double> {
            switch self {
            case .standing: 12...55
            case .oneSide, .otherSide: 5...50
            case .low: -20...30
            case .higher: 35...78
            }
        }

        var title: String {
            switch self {
            case .standing: "standing up"
            case .oneSide: "lying on one side"
            case .otherSide: "lying on its other side"
            case .low: "phone held low"
            case .higher: "phone held high"
            }
        }
    }

    static let sectors = 24
    static let largestAllowedGap = 60 // degrees

    let canTurnOver: Bool
    var photos = 0
    private(set) var current: Circle
    private var covered: [Circle: [Bool]] = [:]

    init(canTurnOver: Bool) {
        self.canTurnOver = canTurnOver
        current = canTurnOver ? .standing : .low
    }

    /// Laying the object on both sides is what shows its underside.
    var plan: [Circle] { canTurnOver ? [.standing, .oneSide, .otherSide] : [.low, .higher] }
    var position: Int { plan.firstIndex(of: current)! + 1 }
    var next: Circle? { position < plan.count ? plan[position] : nil }

    mutating func advance() { current = next ?? current }

    /// Counts for its own 15 degree sector and the nearer neighbour.
    mutating func addPicture(azimuth: Double, elevation: Double) {
        guard current.heights.contains(elevation) else { return }
        var seen = sectors(of: current)
        let width = 360 / Double(Self.sectors)
        for offset in [-width / 2, 0, width / 2] {
            let angle = (azimuth + offset + 720).truncatingRemainder(dividingBy: 360)
            seen[Int(angle / width) % Self.sectors] = true
        }
        covered[current] = seen
    }

    func percent(_ circle: Circle) -> Int {
        sectors(of: circle).filter { $0 }.count * 100 / Self.sectors
    }

    /// Widest unseen stretch of a circle, in degrees.
    func largestGap(_ circle: Circle) -> Int {
        var longest = 0, run = 0
        let seen = sectors(of: circle)
        for missing in (seen + seen).map({ !$0 }) { // twice around, so a gap across 0 degrees counts whole
            run = missing ? run + 1 : 0
            longest = max(longest, run)
        }
        return min(longest, Self.sectors) * 360 / Self.sectors
    }

    private func sectors(of circle: Circle) -> [Bool] {
        covered[circle] ?? [Bool](repeating: false, count: Self.sectors)
    }
}

struct MeshHealth {
    var openEdges = 0
    var tangledEdges = 0 // shared by more than two triangles
    var pieces = 0
}

extension PrintMesh {
    /// Needs welded vertices.
    var health: MeshHealth {
        var uses: [SIMD2<UInt32>: Int] = [:]
        var parent = Array(vertices.indices)
        func root(_ start: Int) -> Int {
            var i = start
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                uses[SIMD2(min(a, b), max(a, b)), default: 0] += 1
                parent[root(Int(a))] = root(Int(b))
            }
        }
        return MeshHealth(openEdges: uses.values.filter { $0 == 1 }.count,
                          tangledEdges: uses.values.filter { $0 > 2 }.count,
                          pieces: Set(triangles.map { root(Int($0.x)) }).count)
    }
}

struct PrintCheck: Hashable {
    let passed: Bool
    let text: String
}

/// Reconstruction invents smooth surface where nothing was photographed, so a closed mesh alone
/// proves little: the camera angles are checked too. Size is not checked.
func printChecks(record: ScanRecord?, mesh: MeshHealth) -> [PrintCheck] {
    var checks: [PrintCheck] = []
    if let record {
        checks.append(PrintCheck(passed: record.photos >= 40, text: "\(record.photos) photos (40 or more needed)"))
        for circle in record.plan {
            let gap = record.largestGap(circle)
            checks.append(PrintCheck(
                passed: gap <= ScanRecord.largestAllowedGap,
                text: gap == 360 ? "Circle \(circle.title): not scanned"
                    : "Circle \(circle.title): \(record.percent(circle))% seen, widest gap \(gap)°"))
        }
    } else {
        checks.append(PrintCheck(passed: false, text: "Camera angles unknown: this scan has no angle record"))
    }
    checks.append(PrintCheck(passed: mesh.openEdges == 0, text: mesh.openEdges == 0
        ? "No holes" : "\(mesh.openEdges) open edges: the mesh has holes"))
    checks.append(PrintCheck(passed: mesh.tangledEdges == 0, text: mesh.tangledEdges == 0
        ? "No tangled surfaces" : "\(mesh.tangledEdges) edges where the surface crosses itself"))
    checks.append(PrintCheck(passed: mesh.pieces == 1, text: mesh.pieces == 1
        ? "One solid piece" : "\(mesh.pieces) separate pieces"))
    return checks
}
