import Vision
import XCTest
@testable import Platewise

/// Menu Lens on the drawn sample menu: recognition on the device, the canned
/// reading, and where each dish ends up on screen. No network is used.
@MainActor
final class MenuLensAppTests: XCTestCase {
    func testTextRecognitionReadsTheSampleMenu() async throws {
        let found = await MenuTextReader.lines(in: DemoMenu.image)
        try XCTSkipIf(found.lines.isEmpty, "Text recognition returned nothing here; the demo falls back to the lines it drew.")

        XCTAssertEqual(found.size, DemoMenu.imageSize)
        let dishes = DemoMenu.dishes(in: found.lines.map(\.text))
        XCTAssertEqual(dishes.count, 7, "every dish on the sample menu is recognised: \(found.lines.map(\.text))")

        // Each recognised dish line sits where it was drawn.
        let boxes = MenuMatcher.locate(dishes, in: found.lines)
        for drawn in DemoMenu.drawnLines {
            guard let dish = dishes.first(where: { MenuMatcher.similarity($0.lineText, drawn.text) >= MenuMatcher.sameLine }),
                  let box = boxes[dish.id] else { continue }
            XCTAssertEqual(box.midY, drawn.box.midY, accuracy: 0.015, drawn.text)
            XCTAssertEqual(box.midX, drawn.box.midX, accuracy: 0.03, drawn.text)
        }
    }

    /// The camera's frame reaches text recognition on its side, upright or upside
    /// down depending on how the phone is held. For each case this checks, with
    /// real text recognition, that the frame is read upright and that
    /// `capturedPoint(fromUpright:orientation:)` points at the same pixel in it.
    func testFramesHeldAnyWayAreReadUprightAndPointsMapOntoThem() async throws {
        let size = DemoMenu.imageSize
        let marker = CGPoint(x: 0.2, y: 0.9)   // on blank paper, in the upright picture
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { context in
            DemoMenu.image.draw(at: .zero)
            UIColor.red.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: marker.x * size.width - 30, y: marker.y * size.height - 30, width: 60, height: 60))
        }
        /// The upright picture turned so that reading it with `orientation` stands it up again.
        func frame(for orientation: FrameOrientation) -> CGImage? {
            let sideways = orientation == .left || orientation == .right
            let canvas = sideways ? CGSize(width: size.height, height: size.width) : size
            return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
                let cg = context.cgContext
                switch orientation {
                case .up:
                    break
                case .right:   // needs a clockwise turn to stand up, so it lies anticlockwise
                    cg.translateBy(x: 0, y: size.width)
                    cg.rotate(by: -.pi / 2)
                case .down:
                    cg.translateBy(x: size.width, y: size.height)
                    cg.rotate(by: .pi)
                case .left:
                    cg.translateBy(x: size.height, y: 0)
                    cg.rotate(by: .pi / 2)
                }
                upright.draw(at: .zero)
            }.cgImage
        }
        func read(_ image: CGImage, as orientation: FrameOrientation) async -> [MenuLine] {
            await Task.detached { MenuTextReader.lines(with: VNImageRequestHandler(cgImage: image, orientation: orientation.imageOrientation)) }.value
        }
        func matchesTheDrawing(_ lines: [MenuLine]) -> Bool {
            let dishes = DemoMenu.dishes(in: lines.map(\.text))
            let boxes = MenuMatcher.locate(dishes, in: lines)
            guard dishes.count == 7 else { return false }
            return DemoMenu.drawnLines.allSatisfy { drawn in
                guard let dish = dishes.first(where: { MenuMatcher.similarity($0.lineText, drawn.text) >= MenuMatcher.sameLine }) else { return true }
                guard let box = boxes[dish.id] else { return false }
                return abs(box.midY - drawn.box.midY) < 0.02 && abs(box.midX - drawn.box.midX) < 0.04
            }
        }

        for orientation in FrameOrientation.allCases {
            let image = try XCTUnwrap(frame(for: orientation))
            let lines = await read(image, as: orientation)
            try XCTSkipIf(lines.isEmpty && orientation == .up, "Text recognition returned nothing here.")
            XCTAssertTrue(matchesTheDrawing(lines), "\(orientation): every dish is read where it was drawn")

            // The marker's pixel in the frame is where the mapping says it is.
            let mapped = MenuAnchoring.capturedPoint(fromUpright: marker, orientation: orientation)
            let pixel = try XCTUnwrap(colour(in: image, atX: Int(mapped.x * CGFloat(image.width)), y: Int(mapped.y * CGFloat(image.height))))
            XCTAssertGreaterThan(pixel.red, 200, "\(orientation)")
            XCTAssertLessThan(pixel.green, 80, "\(orientation)")
        }

        // Read the wrong way round, a frame must not give the same answer.
        let sideways = try XCTUnwrap(frame(for: .right))
        let wrong = await read(sideways, as: .left)
        XCTAssertFalse(matchesTheDrawing(wrong))
    }

    private func colour(in image: CGImage, atX x: Int, y: Int) -> (red: Int, green: Int, blue: Int)? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Core Graphics counts rows from the bottom; `y` here counts from the top.
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    func testDemoReadingFindsDishesNotHeadingsOrDescriptions() {
        let texts = DemoMenu.drawnLines.map(\.text)
        let dishes = DemoMenu.dishes(in: texts)
        XCTAssertEqual(dishes.map(\.name), ["Margherita", "Spaghetti Carbonara", "Lasagne al Forno", "Nonna's Sunday Special", "Caesar Salad", "Tiramisu", "Espresso"])
        XCTAssertEqual(dishes.first { $0.name == "Margherita" }?.photoSearch, "Pizza Margherita")
        XCTAssertEqual(dishes.first { $0.name == "Nonna's Sunday Special" }?.photoSearch, "", "a house special has no photo to look up")
        XCTAssertTrue(DemoMenu.drawnLines.allSatisfy { CGRect(x: 0, y: 0, width: 1, height: 1).contains($0.box) })

        // Recognition slips don't lose a dish.
        XCTAssertEqual(DemoMenu.dishes(in: ["Margherita l4", "Tiramisu  9"]).map(\.name), ["Margherita", "Tiramisu"])
    }

    func testModelReadsTheDemoMenuAndFocusesTheDishUnderThePoint() async throws {
        let model = MenuLensModel(isDemo: true)
        model.update(lines: DemoMenu.drawnLines, imageSize: DemoMenu.imageSize)
        XCTAssertEqual(model.phase, .looking)
        XCTAssertTrue(model.dishes.isEmpty, "nothing is read until asked")

        await model.readMenu()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.dishes.count, 7)
        XCTAssertEqual(model.boxes.count, 7)

        // The picture fitted in a 400 x 800 view; point at the Tiramisu line.
        let viewSize = CGSize(width: 400, height: 800)
        let tiramisu = try XCTUnwrap(model.dishes.first { $0.name == "Tiramisu" })
        let box = try XCTUnwrap(model.viewBoxes(viewSize: viewSize, fill: false)[tiramisu.id])
        model.focus(at: CGPoint(x: box.midX, y: box.midY), viewSize: viewSize, fill: false)
        XCTAssertEqual(model.focusedDish?.name, "Tiramisu")

        // Far from any line, nothing is focused.
        model.focus(at: CGPoint(x: 200, y: 5), viewSize: viewSize, fill: false)
        XCTAssertNil(model.focusedDish)

        // When the camera moves away the dishes have no box, and come back when the text does.
        model.update(lines: [], imageSize: DemoMenu.imageSize)
        XCTAssertTrue(model.boxes.isEmpty)
        model.update(lines: DemoMenu.drawnLines, imageSize: DemoMenu.imageSize)
        XCTAssertEqual(model.boxes.count, 7)
    }

    func testDishWithNoSearchTermShowsNoPhotoWithoutAnyLookup() {
        let store = DishPhotoStore()
        let special = MenuDish(lineText: "Nonna's Sunday Special 22", name: "Nonna's Sunday Special", description: "", photoSearch: "")
        store.load(for: special)
        if case .none = store.state(for: special) {} else { XCTFail("expected no photo") }
        XCTAssertTrue(store.states.isEmpty, "nothing was requested")
    }
}
