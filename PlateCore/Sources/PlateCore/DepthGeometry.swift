import Foundation

/// A depth map with the pinhole intrinsics needed to turn it into 3D points.
struct DepthFrame {
    let width: Int
    let height: Int
    /// Distance along the optical axis in metres, row-major. Non-finite or
    /// non-positive values mean "no reading".
    let depths: [Float]
    /// Intrinsics expressed in depth-map pixels.
    let fx: Float
    let fy: Float
    let cx: Float
    let cy: Float
}

/// Rotation that makes the sensor-oriented depth map line up with the upright photo.
enum ImageRotation: Int, Codable {
    case none, cw90, half, ccw90

    /// Maps an EXIF orientation (1...8) to the rotation it implies. Mirrored
    /// variants are treated as their unmirrored counterparts.
    init(exifOrientation: Int) {
        switch exifOrientation {
        case 3, 4: self = .half
        case 5, 6: self = .cw90
        case 7, 8: self = .ccw90
        default: self = .none
        }
    }
}

/// Real-world measurements of the scene, derived on device from LiDAR depth.
/// These are what the model gets instead of the raw depth map.
struct PortionGeometry: Codable, Equatable {
    /// Perpendicular distance from the camera to the table surface.
    var cameraDistanceCm: Double
    /// 0 means the camera looked straight down at the table.
    var tiltDegrees: Double
    /// Size of the area the photo covers at the table surface (upright photo).
    var sceneWidthCm: Double
    var sceneHeightCm: Double
    /// Area of everything standing more than `raisedThresholdCm` above the table.
    var raisedAreaCm2: Double
    var maxHeightCm: Double
    /// Volume between the table plane and the surfaces above it, including dishes.
    var raisedVolumeMl: Double
    /// Height above the table in cm on a coarse grid matching the upright photo.
    /// Row 0 is the top of the photo. -1 marks a cell with no depth reading.
    var heightGridCm: [[Double]]
    /// Share of depth pixels that had a usable reading (0...1).
    var depthCoverage: Double

    static let raisedThresholdCm = 0.6
}

enum PortionEstimator {
    private static let inlierTolerance: Double = 0.006   // 6 mm
    private static let raisedThreshold: Double = PortionGeometry.raisedThresholdCm / 100
    private static let maxFoodHeight: Double = 0.30
    private static let belowTableLimit: Double = -0.02

    /// Fits the table plane and measures what stands on it. Returns nil when the
    /// depth map is too sparse or has no dominant flat surface.
    static func estimate(frame: DepthFrame, rotation: ImageRotation = .none) -> PortionGeometry? {
        guard frame.width > 8, frame.height > 8,
              frame.depths.count == frame.width * frame.height,
              frame.fx > 0, frame.fy > 0 else { return nil }

        // 1. Back-project a subsampled grid of pixels into camera space.
        let step = max(1, max(frame.width, frame.height) / 200)
        var xs: [Double] = [], ys: [Double] = [], zs: [Double] = []
        var pixelX: [Int] = [], pixelY: [Int] = []
        var sampled = 0
        for y in stride(from: 0, to: frame.height, by: step) {
            for x in stride(from: 0, to: frame.width, by: step) {
                sampled += 1
                let z = frame.depths[y * frame.width + x]
                guard z.isFinite, z > 0.08, z < 3 else { continue }
                let zd = Double(z)
                xs.append((Double(x) - Double(frame.cx)) / Double(frame.fx) * zd)
                ys.append((Double(y) - Double(frame.cy)) / Double(frame.fy) * zd)
                zs.append(zd)
                pixelX.append(x)
                pixelY.append(y)
            }
        }
        let count = xs.count
        let coverage = Double(count) / Double(max(sampled, 1))
        guard count >= 400, coverage >= 0.3 else { return nil }

        // 2. RANSAC for the dominant plane, scored on a thinned set of points.
        var rng = SplitMix64(seed: 0x9E3779B97F4A7C15)
        let scoreStride = max(1, count / 4000)
        var best: (nx: Double, ny: Double, nz: Double, d: Double)?
        var bestScore = 0
        for _ in 0..<240 {
            let i = Int(rng.next() % UInt64(count))
            let j = Int(rng.next() % UInt64(count))
            let k = Int(rng.next() % UInt64(count))
            guard i != j, j != k, i != k else { continue }
            let ax = xs[j] - xs[i], ay = ys[j] - ys[i], az = zs[j] - zs[i]
            let bx = xs[k] - xs[i], by = ys[k] - ys[i], bz = zs[k] - zs[i]
            var nx = ay * bz - az * by
            var ny = az * bx - ax * bz
            var nz = ax * by - ay * bx
            let length = (nx * nx + ny * ny + nz * nz).squareRoot()
            guard length > 1e-9 else { continue }
            nx /= length; ny /= length; nz /= length
            let d = -(nx * xs[i] + ny * ys[i] + nz * zs[i])
            var score = 0
            var p = 0
            while p < count {
                if abs(nx * xs[p] + ny * ys[p] + nz * zs[p] + d) < inlierTolerance { score += 1 }
                p += scoreStride
            }
            if score > bestScore {
                bestScore = score
                best = (nx, ny, nz, d)
            }
        }
        guard let seed = best else { return nil }

        // 3. Refine with least squares z = a·x + b·y + c over the inliers. The
        //    table is never edge-on to the camera, so this form is well conditioned.
        var sxx = 0.0, sxy = 0.0, sx = 0.0, syy = 0.0, sy = 0.0, sxz = 0.0, syz = 0.0, sz = 0.0
        var inliers = 0
        for p in 0..<count where abs(seed.nx * xs[p] + seed.ny * ys[p] + seed.nz * zs[p] + seed.d) < inlierTolerance {
            let x = xs[p], y = ys[p], z = zs[p]
            sxx += x * x; sxy += x * y; sx += x
            syy += y * y; sy += y
            sxz += x * z; syz += y * z; sz += z
            inliers += 1
        }
        guard Double(inliers) / Double(count) >= 0.15,
              let solution = solve3x3(
                [[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, Double(inliers)]],
                [sxz, syz, sz]
              ) else { return nil }
        let (a, b, c) = (solution[0], solution[1], solution[2])
        // Plane a·x + b·y − z + c = 0, normalised and flipped so the camera
        // (the origin) is on the positive side: height = n·p + d.
        let norm = (a * a + b * b + 1).squareRoot()
        var nx = a / norm, ny = b / norm, nz = -1 / norm, d = c / norm
        if d < 0 { nx = -nx; ny = -ny; nz = -nz; d = -d }
        let tilt = acos(min(1, abs(nz))) * 180 / .pi
        guard d > 0.05, tilt < 75 else { return nil }

        // 4. Top-down height field on the plane: project every point onto the
        //    plane, bin into square cells, average the height per cell.
        var ux = 1 - nx * nx, uy = -nx * ny, uz = -nx * nz
        let ulen = (ux * ux + uy * uy + uz * uz).squareRoot()
        ux /= ulen; uy /= ulen; uz /= ulen
        let vx = ny * uz - nz * uy, vy = nz * ux - nx * uz, vz = nx * uy - ny * ux

        let sampleSpacing = d / Double(frame.fx) * Double(step)
        let cell = max(0.004, 2 * sampleSpacing)
        var cells: [Int64: (sum: Double, n: Int)] = [:]
        cells.reserveCapacity(count / 2)

        let wide = frame.width >= frame.height
        let gridCols = wide ? 8 : 6
        let gridRows = wide ? 6 : 8
        var gridSum = [Double](repeating: 0, count: gridCols * gridRows)
        var gridCount = [Int](repeating: 0, count: gridCols * gridRows)

        for p in 0..<count {
            let x = xs[p], y = ys[p], z = zs[p]
            let h = nx * x + ny * y + nz * z + d
            guard h > belowTableLimit, h < maxFoodHeight else { continue }
            let qx = x - h * nx, qy = y - h * ny, qz = z - h * nz
            let s = Int64(((qx * ux + qy * uy + qz * uz) / cell).rounded(.down))
            let t = Int64(((qx * vx + qy * vy + qz * vz) / cell).rounded(.down))
            let key = (s << 32) | (t & 0xFFFF_FFFF)
            let current = cells[key] ?? (0, 0)
            cells[key] = (current.sum + h, current.n + 1)

            let gc = min(gridCols - 1, pixelX[p] * gridCols / frame.width)
            let gr = min(gridRows - 1, pixelY[p] * gridRows / frame.height)
            gridSum[gr * gridCols + gc] += max(0, h)
            gridCount[gr * gridCols + gc] += 1
        }

        var raisedCells = 0
        var volume = 0.0
        var maxHeight = 0.0
        for (_, value) in cells {
            let mean = value.sum / Double(value.n)
            guard mean >= raisedThreshold else { continue }
            raisedCells += 1
            volume += mean * cell * cell
            maxHeight = max(maxHeight, mean)
        }

        // 5. How much table the photo covers: intersect the rays through the
        //    edge midpoints with the plane.
        func hit(_ px: Double, _ py: Double) -> (Double, Double, Double)? {
            let rx = (px - Double(frame.cx)) / Double(frame.fx)
            let ry = (py - Double(frame.cy)) / Double(frame.fy)
            let denominator = nx * rx + ny * ry + nz
            guard denominator < -1e-6 else { return nil }
            let t = -d / denominator
            return (rx * t, ry * t, t)
        }
        func distance(_ p: (Double, Double, Double)?, _ q: (Double, Double, Double)?) -> Double {
            guard let p, let q else { return 0 }
            let dx = p.0 - q.0, dy = p.1 - q.1, dz = p.2 - q.2
            return (dx * dx + dy * dy + dz * dz).squareRoot()
        }
        let w = Double(frame.width - 1), h = Double(frame.height - 1)
        var sceneWidth = distance(hit(0, h / 2), hit(w, h / 2))
        var sceneHeight = distance(hit(w / 2, 0), hit(w / 2, h))
        if rotation == .cw90 || rotation == .ccw90 { swap(&sceneWidth, &sceneHeight) }

        // 6. Coarse height grid aligned with the upright photo.
        var grid: [[Double]] = []
        for r in 0..<gridRows {
            var row: [Double] = []
            for cIndex in 0..<gridCols {
                let n = gridCount[r * gridCols + cIndex]
                row.append(n == 0 ? -1 : round1(gridSum[r * gridCols + cIndex] / Double(n) * 100))
            }
            grid.append(row)
        }

        return PortionGeometry(
            cameraDistanceCm: round1(d * 100),
            tiltDegrees: round1(tilt),
            sceneWidthCm: round1(sceneWidth * 100),
            sceneHeightCm: round1(sceneHeight * 100),
            raisedAreaCm2: (Double(raisedCells) * cell * cell * 10_000).rounded(),
            maxHeightCm: round1(maxHeight * 100),
            raisedVolumeMl: (volume * 1_000_000).rounded(),
            heightGridCm: rotateGrid(grid, by: rotation),
            depthCoverage: (coverage * 100).rounded() / 100
        )
    }

    /// Rotates a row-major grid the same way the image is rotated to stand upright.
    static func rotateGrid(_ grid: [[Double]], by rotation: ImageRotation) -> [[Double]] {
        let rows = grid.count
        guard rows > 0, let cols = grid.first?.count, cols > 0 else { return grid }
        switch rotation {
        case .none:
            return grid
        case .half:
            return grid.reversed().map { Array($0.reversed()) }
        case .cw90:
            return (0..<cols).map { i in (0..<rows).map { j in grid[rows - 1 - j][i] } }
        case .ccw90:
            return (0..<cols).map { i in (0..<rows).map { j in grid[j][cols - 1 - i] } }
        }
    }

    private static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    /// Cramer's rule; returns nil for a singular system.
    private static func solve3x3(_ m: [[Double]], _ r: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
                - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let base = det(m)
        guard abs(base) > 1e-12 else { return nil }
        return (0..<3).map { column in
            var replaced = m
            for row in 0..<3 { replaced[row][column] = r[row] }
            return det(replaced) / base
        }
    }
}

/// Small deterministic generator so plane fitting gives the same answer every run.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
