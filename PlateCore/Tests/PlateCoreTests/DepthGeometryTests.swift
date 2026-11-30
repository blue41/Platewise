import XCTest
@testable import PlateCore

final class DepthGeometryTests: XCTestCase {
    private let width = 256, height = 192
    private let focal: Float = 200

    /// Ray-casts a table plane with one box standing on it.
    /// - Parameters:
    ///   - distance: perpendicular camera-to-table distance in metres
    ///   - tiltDegrees: rotation of the table about the camera's x axis
    ///   - boxCentre: box centre in camera-space x/y at the table (metres)
    ///   - boxSize: footprint (x, y) and height in metres
    private func scene(
        distance: Double = 0.40,
        tiltDegrees: Double = 0,
        boxCentre: (Double, Double) = (0, 0),
        boxSize: (Double, Double, Double) = (0.10, 0.10, 0.04),
        noise: Double = 0
    ) -> DepthFrame {
        let tilt = tiltDegrees * .pi / 180
        // Unit normal facing the camera; the table is n·p + distance = 0.
        let n = (0.0, sin(tilt), -cos(tilt))
        // In-plane axes used to place the box.
        let u = (1.0, 0.0, 0.0)
        let v = (0.0, cos(tilt), sin(tilt))
        // Where the optical axis meets the table.
        let axisHit = (0.0, 0.0, distance / cos(tilt))
        var rng = SplitMix64(seed: 42)
        var depths = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let r = ((Double(x) - Double(width) / 2) / Double(focal), (Double(y) - Double(height) / 2) / Double(focal), 1.0)
                let nr = n.0 * r.0 + n.1 * r.1 + n.2 * r.2
                var t = -distance / nr
                let tTop = -(distance - boxSize.2) / nr
                let p = (r.0 * tTop - axisHit.0, r.1 * tTop - axisHit.1, r.2 * tTop - axisHit.2)
                let s = p.0 * u.0 + p.1 * u.1 + p.2 * u.2 - boxCentre.0
                let w = p.0 * v.0 + p.1 * v.1 + p.2 * v.2 - boxCentre.1
                if abs(s) <= boxSize.0 / 2, abs(w) <= boxSize.1 / 2 { t = tTop }
                if noise > 0 {
                    let unit = Double(rng.next() % 10_000) / 10_000 - 0.5
                    t += unit * 2 * noise
                }
                depths[y * width + x] = Float(t)
            }
        }
        return DepthFrame(width: width, height: height, depths: depths, fx: focal, fy: focal, cx: Float(width) / 2, cy: Float(height) / 2)
    }

    func testBoxOnTableSeenFromStraightAbove() throws {
        let g = try XCTUnwrap(PortionEstimator.estimate(frame: scene()))
        XCTAssertEqual(g.cameraDistanceCm, 40, accuracy: 0.3)
        XCTAssertEqual(g.tiltDegrees, 0, accuracy: 1)
        XCTAssertEqual(g.maxHeightCm, 4, accuracy: 0.2)
        XCTAssertEqual(g.raisedAreaCm2, 100, accuracy: 15)
        XCTAssertEqual(g.raisedVolumeMl, 400, accuracy: 60)
        XCTAssertEqual(g.sceneWidthCm, 51, accuracy: 1)
        XCTAssertEqual(g.sceneHeightCm, 38.2, accuracy: 1)
        XCTAssertEqual(g.depthCoverage, 1, accuracy: 0.01)
    }

    func testTiltedCameraWithSensorNoise() throws {
        let frame = scene(distance: 0.45, tiltDegrees: 25, boxSize: (0.12, 0.08, 0.05), noise: 0.002)
        let g = try XCTUnwrap(PortionEstimator.estimate(frame: frame))
        XCTAssertEqual(g.cameraDistanceCm, 45, accuracy: 0.5)
        XCTAssertEqual(g.tiltDegrees, 25, accuracy: 1.5)
        XCTAssertEqual(g.maxHeightCm, 5, accuracy: 0.4)
        XCTAssertEqual(g.raisedVolumeMl, 480, accuracy: 100)
    }

    func testEmptyTableHasNothingRaised() throws {
        let g = try XCTUnwrap(PortionEstimator.estimate(frame: scene(boxSize: (0, 0, 0), noise: 0.002)))
        XCTAssertEqual(g.raisedVolumeMl, 0, accuracy: 5)
        XCTAssertEqual(g.raisedAreaCm2, 0, accuracy: 3)
    }

    func testHeightGridFollowsThePhotoOrientation() throws {
        // Box in the top-left of the sensor image.
        let frame = scene(boxCentre: (-0.17, -0.12), boxSize: (0.08, 0.08, 0.06))
        let sensor = try XCTUnwrap(PortionEstimator.estimate(frame: frame, rotation: .none))
        XCTAssertEqual(sensor.heightGridCm.count, 6)
        XCTAssertEqual(sensor.heightGridCm[0].count, 8)
        XCTAssertGreaterThan(sensor.heightGridCm[0][0], 3)
        XCTAssertEqual(sensor.heightGridCm[5][7], 0, accuracy: 0.2)

        // Rotated a quarter turn clockwise to stand upright, the top-left
        // corner of the sensor image becomes the top-right of the photo.
        let upright = try XCTUnwrap(PortionEstimator.estimate(frame: frame, rotation: .cw90))
        XCTAssertEqual(upright.heightGridCm.count, 8)
        XCTAssertEqual(upright.heightGridCm[0].count, 6)
        XCTAssertGreaterThan(upright.heightGridCm[0][5], 3)
        XCTAssertEqual(upright.heightGridCm[0][0], 0, accuracy: 0.2)
        XCTAssertEqual(upright.sceneWidthCm, sensor.sceneHeightCm)
        XCTAssertEqual(upright.sceneHeightCm, sensor.sceneWidthCm)
    }

    func testRotateGrid() {
        let grid: [[Double]] = [[1, 2, 3], [4, 5, 6]]
        XCTAssertEqual(PortionEstimator.rotateGrid(grid, by: .none), grid)
        XCTAssertEqual(PortionEstimator.rotateGrid(grid, by: .cw90), [[4, 1], [5, 2], [6, 3]])
        XCTAssertEqual(PortionEstimator.rotateGrid(grid, by: .ccw90), [[3, 6], [2, 5], [1, 4]])
        XCTAssertEqual(PortionEstimator.rotateGrid(grid, by: .half), [[6, 5, 4], [3, 2, 1]])
    }

    func testExifOrientationMapping() {
        XCTAssertEqual(ImageRotation(exifOrientation: 1), ImageRotation.none)
        XCTAssertEqual(ImageRotation(exifOrientation: 6), .cw90)
        XCTAssertEqual(ImageRotation(exifOrientation: 3), .half)
        XCTAssertEqual(ImageRotation(exifOrientation: 8), .ccw90)
    }

    func testRejectsDepthWithoutAFlatSurface() {
        var rng = SplitMix64(seed: 7)
        let depths = (0..<(width * height)).map { _ in Float(0.2 + Double(rng.next() % 1000) / 1000) }
        let frame = DepthFrame(width: width, height: height, depths: depths, fx: focal, fy: focal, cx: 128, cy: 96)
        XCTAssertNil(PortionEstimator.estimate(frame: frame))
    }

    func testRejectsMostlyMissingDepth() {
        var depths = scene().depths
        for index in depths.indices where index % 5 != 0 { depths[index] = .nan }
        let frame = DepthFrame(width: width, height: height, depths: depths, fx: focal, fy: focal, cx: 128, cy: 96)
        XCTAssertNil(PortionEstimator.estimate(frame: frame))
    }

    func testRejectsMismatchedBuffer() {
        let frame = DepthFrame(width: width, height: height, depths: [1, 2, 3], fx: focal, fy: focal, cx: 128, cy: 96)
        XCTAssertNil(PortionEstimator.estimate(frame: frame))
    }
}
