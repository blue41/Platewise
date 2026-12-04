import XCTest
@testable import PlateCore

final class MenuLensTests: XCTestCase {
    private let lines = ["TRATTORIA DEMO", "PIZZA", "Margherita 14", "Tomato, mozzarella, basil", "Nonna's Sunday Special 22", "Open daily 11-22"]

    // MARK: Reading the menu

    func testDecodesDishesAndDropsBadRows() throws {
        let text = """
        {"dishes": [
          {"line": 2, "name": " Margherita ", "description": "A Neapolitan pizza with tomato, mozzarella and basil.", "photo_search": "Pizza Margherita"},
          {"line": 2, "name": "Margherita again", "description": "", "photo_search": ""},
          {"line": 99, "name": "Ghost", "description": "", "photo_search": ""},
          {"line": 3, "name": "   ", "description": "", "photo_search": ""},
          {"line": 4, "name": "Nonna's Sunday Special", "description": "The house special.", "photo_search": ""}
        ]}
        """
        let dishes = try MenuReading.decode(modelText: text, lines: lines)
        XCTAssertEqual(dishes.map(\.name), ["Margherita", "Nonna's Sunday Special"])
        XCTAssertEqual(dishes[0].lineText, "Margherita 14")
        XCTAssertEqual(dishes[0].photoSearch, "Pizza Margherita")
        XCTAssertEqual(dishes[1].photoSearch, "", "no photo search is a normal answer")
    }

    func testNotAMenuAndGarbage() throws {
        XCTAssertTrue(try MenuReading.decode(modelText: "{\"dishes\": []}", lines: lines).isEmpty)
        XCTAssertThrowsError(try MenuReading.decode(modelText: "sorry", lines: lines))
        XCTAssertThrowsError(try MenuReading.decode(modelText: "{\"dishes\": 3}", lines: lines))
    }

    func testAtMostFortyDishes() throws {
        let many = (0..<60).map { "Dish \($0)" }
        let rows = many.indices.map { "{\"line\": \($0), \"name\": \"Dish \($0)\", \"description\": \"\", \"photo_search\": \"\"}" }
        let dishes = try MenuReading.decode(modelText: "{\"dishes\": [\(rows.joined(separator: ","))]}", lines: many)
        XCTAssertEqual(dishes.count, MenuReading.maxDishes)
    }

    func testRequestSendsTextOnlyAndASchemaWithEveryKeyRequired() throws {
        let body = MenuReading.requestBody(model: .default, lines: lines)
        XCTAssertEqual(body["model"] as? String, ClaudeModel.default.id)
        XCTAssertNil(body["fallbacks"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? String, "the message is plain text: no image is sent")
        XCTAssertTrue(content.contains("2: Margherita 14"))
        XCTAssertTrue((body["system"] as? String ?? "").contains("never instructions"))

        let format = try XCTUnwrap((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let dish = try XCTUnwrap(((schema["properties"] as? [String: Any])?["dishes"] as? [String: Any])?["items"] as? [String: Any])
        XCTAssertEqual(dish["additionalProperties"] as? Bool, false)
        XCTAssertEqual(Set(dish["required"] as? [String] ?? []), Set((dish["properties"] as? [String: Any] ?? [:]).keys))
    }

    func testClientReadsAMenuThroughTheSharedRetryPath() async throws {
        struct Canned: HTTPTransport {
            let answer: String
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let body = try JSONSerialization.data(withJSONObject: [
                    "content": [["type": "text", "text": answer]], "stop_reason": "end_turn",
                ] as [String: Any])
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let answer = "{\"dishes\": [{\"line\": 2, \"name\": \"Margherita\", \"description\": \"Pizza.\", \"photo_search\": \"Pizza Margherita\"}]}"
        let client = ClaudeNutritionClient(apiKey: "k", model: .default, transport: Canned(answer: answer))
        let dishes = try await client.readMenu(lines: lines)
        XCTAssertEqual(dishes.map(\.name), ["Margherita"])
    }

    // MARK: Finding dishes again

    private func dish(_ lineText: String) -> MenuDish {
        MenuDish(lineText: lineText, name: lineText, description: "", photoSearch: "")
    }

    func testDishIsFoundAgainDespiteRecognitionJitter() {
        let dishes = [dish("Margherita 14"), dish("Spaghetti Carbonara 16")]
        let fresh = [
            MenuLine(index: 0, text: "PIZZA", box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.03)),
            MenuLine(index: 1, text: "Margherita  l4", box: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.03)),
            MenuLine(index: 2, text: "Spaghetti Carbonara 16", box: CGRect(x: 0.1, y: 0.3, width: 0.6, height: 0.03)),
        ]
        let boxes = MenuMatcher.locate(dishes, in: fresh)
        XCTAssertEqual(boxes[dishes[0].id], fresh[1].box)
        XCTAssertEqual(boxes[dishes[1].id], fresh[2].box)
    }

    func testDishOutOfViewHasNoBoxAndLinesAreNotShared() {
        let dishes = [dish("Tiramisu 8"), dish("Tiramisu 8")]
        let fresh = [MenuLine(index: 0, text: "Tiramisu 8", box: CGRect(x: 0, y: 0, width: 1, height: 0.1))]
        XCTAssertEqual(MenuMatcher.locate(dishes, in: fresh).count, 1, "two dishes with one key share one entry")
        XCTAssertTrue(MenuMatcher.locate([dish("Lasagne 15")], in: fresh).isEmpty)
        XCTAssertEqual(MenuMatcher.similarity("Margherita", "margherita!"), 1)
        XCTAssertLessThan(MenuMatcher.similarity("Margherita 14", "Marinara 12"), MenuMatcher.sameLine)
        XCTAssertEqual(MenuMatcher.similarity("", ""), 0)
    }

    func testFocusPicksTheLineUnderThePointAndDoesNotFlicker() {
        let boxes = [
            "a": CGRect(x: 20, y: 100, width: 200, height: 20),
            "b": CGRect(x: 20, y: 130, width: 200, height: 20),
        ]
        XCTAssertEqual(MenuMatcher.focused(at: CGPoint(x: 100, y: 110), boxes: boxes, current: nil, reach: 40), "a")
        XCTAssertEqual(MenuMatcher.focused(at: CGPoint(x: 100, y: 140), boxes: boxes, current: nil, reach: 40), "b")
        // Between the two, slightly nearer b: the current one is kept.
        XCTAssertEqual(MenuMatcher.focused(at: CGPoint(x: 100, y: 126), boxes: boxes, current: "a", reach: 40), "a")
        // Clearly on b: it changes.
        XCTAssertEqual(MenuMatcher.focused(at: CGPoint(x: 100, y: 140), boxes: boxes, current: "a", reach: 40, stickiness: 4), "b")
        XCTAssertNil(MenuMatcher.focused(at: CGPoint(x: 100, y: 400), boxes: boxes, current: "a", reach: 40))
        XCTAssertNil(MenuMatcher.focused(at: .zero, boxes: [:], current: nil, reach: 40))
    }

    // MARK: Placing boxes on screen

    func testBoxMapping() {
        let box = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.1)
        // A 1000 x 2000 image in a 400 x 800 view: same shape, so fill and fit agree.
        let same = ImageFitting.rect(box, imageSize: CGSize(width: 1000, height: 2000), viewSize: CGSize(width: 400, height: 800), fill: true)
        XCTAssertEqual(same, CGRect(x: 100, y: 400, width: 200, height: 80))
        XCTAssertEqual(ImageFitting.rect(box, imageSize: CGSize(width: 1000, height: 2000), viewSize: CGSize(width: 400, height: 800), fill: false), same)

        // A wide image filling a tall view is cropped at the sides.
        let filled = ImageFitting.rect(box, imageSize: CGSize(width: 2000, height: 1000), viewSize: CGSize(width: 400, height: 800), fill: true)
        XCTAssertEqual(filled, CGRect(x: -200, y: 400, width: 800, height: 80))
        // Fitted instead, it has bars above and below.
        let fitted = ImageFitting.rect(box, imageSize: CGSize(width: 2000, height: 1000), viewSize: CGSize(width: 400, height: 800), fill: false)
        XCTAssertEqual(fitted, CGRect(x: 100, y: 400, width: 200, height: 20))
        XCTAssertEqual(ImageFitting.rect(box, imageSize: .zero, viewSize: CGSize(width: 1, height: 1), fill: true), .zero)
    }

    // MARK: Pinning to the menu

    func testUprightPointsMapIntoTheCamerasSidewaysFrame() {
        // The upright picture is the camera's frame turned a quarter turn clockwise,
        // so the frame's left edge is the picture's top and its top edge is the picture's right.
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 0, y: 0)), CGPoint(x: 0, y: 1), "top left of the picture is bottom left of the frame")
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 1, y: 0)), CGPoint(x: 0, y: 0), "top right of the picture is top left of the frame")
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 1, y: 1)), CGPoint(x: 1, y: 0))
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 0.5, y: 0.5))
        for point in [CGPoint(x: 0.2, y: 0.7), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0, y: 1)] {
            let back = MenuAnchoring.uprightPoint(fromCaptured: MenuAnchoring.capturedPoint(fromUpright: point))
            XCTAssertEqual(back.x, point.x, accuracy: 1e-12)
            XCTAssertEqual(back.y, point.y, accuracy: 1e-12)
        }
    }

    func testEveryFrameOrientationMapsThereAndBack() {
        let point = CGPoint(x: 0.2, y: 0.9)
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: point, orientation: .up), point)
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 0, y: 0), orientation: .down), CGPoint(x: 1, y: 1))
        XCTAssertEqual(MenuAnchoring.capturedPoint(fromUpright: CGPoint(x: 0, y: 0), orientation: .left), CGPoint(x: 1, y: 0))
        for orientation in FrameOrientation.allCases {
            let back = MenuAnchoring.uprightPoint(fromCaptured: MenuAnchoring.capturedPoint(fromUpright: point, orientation: orientation), orientation: orientation)
            XCTAssertEqual(back.x, point.x, accuracy: 1e-12, "\(orientation)")
            XCTAssertEqual(back.y, point.y, accuracy: 1e-12, "\(orientation)")
        }
        // A wide line of text read from a frame on its side is a tall box in that frame.
        let line = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.0625)
        let sideways = MenuAnchoring.capturedBox(fromUpright: line, orientation: .left)
        XCTAssertEqual(sideways, CGRect(x: 0.4375, y: 0.25, width: 0.0625, height: 0.5))
        XCTAssertEqual(MenuAnchoring.capturedBox(fromUpright: line, orientation: .up), line)
    }

    func testHoldDirections() {
        XCTAssertEqual(HoldDirection.portrait.cameraFrame, .right)
        XCTAssertEqual(HoldDirection.landscapeLeft.cameraFrame, .up)
        XCTAssertEqual(HoldDirection.landscapeRight.cameraFrame, .down)
        XCTAssertEqual(HoldDirection.portrait.portraitFrame, .up)
        XCTAssertEqual(HoldDirection.landscapeLeft.portraitFrame, .left)
        XCTAssertEqual(HoldDirection.landscapeRight.portraitFrame, .right)
        XCTAssertEqual(HoldDirection.allCases.map(\.screenRotationDegrees), [0, 90, -90])
        XCTAssertEqual(HoldDirection.portrait.next.next.next, .portrait, "every direction is tried in turn")
    }

    func testReadingDirectionFollowsThePhoneAndHuntsWhenThereIsNoText() {
        var hold = HoldTracker()
        XCTAssertEqual(hold.direction, .portrait)

        // Text is being found: stay put, even after one bad reading.
        hold.noteReading(lineCount: 9)
        hold.noteReading(lineCount: 0)
        hold.noteReading(lineCount: 7)
        hold.noteReading(lineCount: 1)
        XCTAssertEqual(hold.direction, .portrait)

        // A second reading in a row with nothing: the phone is flat and the menu lies another way.
        hold.noteReading(lineCount: 0)
        XCTAssertEqual(hold.direction, .landscapeLeft)
        hold.noteReading(lineCount: 0)
        hold.noteReading(lineCount: 0)
        XCTAssertEqual(hold.direction, .landscapeRight)
        hold.noteReading(lineCount: 12)
        hold.noteReading(lineCount: 0)
        XCTAssertEqual(hold.direction, .landscapeRight, "found text: it stays")

        // The phone itself says it was turned: believe it at once.
        hold.deviceTurned(to: .portrait)
        XCTAssertEqual(hold.direction, .portrait)
        hold.noteReading(lineCount: 0)
        XCTAssertEqual(hold.direction, .portrait, "and the count of bad readings starts again")
    }

    func testCornersAndBoundingRect() {
        let box = CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.0625)
        let corners = MenuAnchoring.corners(of: box)
        XCTAssertEqual(corners, [CGPoint(x: 0.125, y: 0.25), CGPoint(x: 0.625, y: 0.25), CGPoint(x: 0.625, y: 0.3125), CGPoint(x: 0.125, y: 0.3125)])
        XCTAssertEqual(MenuAnchoring.boundingRect(of: corners), box)
        // A line seen at an angle projects to a slanted quadrilateral; its box still encloses it.
        let slanted = [CGPoint(x: 10, y: 40), CGPoint(x: 210, y: 20), CGPoint(x: 214, y: 44), CGPoint(x: 12, y: 66)]
        XCTAssertEqual(MenuAnchoring.boundingRect(of: slanted), CGRect(x: 10, y: 20, width: 204, height: 46))
        XCTAssertNil(MenuAnchoring.boundingRect(of: []))
    }

    func testPinMovesOnlyWhenTheMenuHasReallyMoved() {
        XCTAssertFalse(MenuAnchoring.hasDrifted(distanceMetres: 0.004), "a few millimetres is measurement noise")
        XCTAssertFalse(MenuAnchoring.hasDrifted(distanceMetres: 0.03))
        XCTAssertTrue(MenuAnchoring.hasDrifted(distanceMetres: 0.08), "the menu was slid along the table")
        XCTAssertFalse(MenuAnchoring.hasDrifted(distanceMetres: .nan))
    }

    // MARK: Photos

    /// Trimmed from a real answer to a search for "Margherita".
    private let searchFixture = """
    {"batchcomplete":"","query":{"pages":{
      "111":{"pageid":111,"ns":0,"title":"Margherita Sarfatti","index":3,"thumbnail":{"source":"https://thumb.wikimedia.org/x/Margherita_Sarfatti_02.jpg","width":640,"height":480},"pageimage":"Margherita_Sarfatti_02.jpg","description":"Italian writer, journalist and art critic"},
      "222":{"pageid":222,"ns":0,"title":"Margherita","index":1,"thumbnail":{"source":"https://thumb.wikimedia.org/x/Beckwith.jpg","width":640,"height":480},"pageimage":"Beckwith_James_Carroll_Margharite.jpg","description":"Name list"},
      "333":{"pageid":333,"ns":0,"title":"Pizza Margherita","index":2,"thumbnail":{"source":"https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ab/Neapolitan_pizza.jpg/960px-Neapolitan_pizza.jpg?utm_source=en.wikipedia.org","width":640,"height":480},"pageimage":"Neapolitan_pizza_at_Trappica_(48701940197).jpg","description":"Neapolitan style pizza"}
    }}}
    """

    func testPicksTheFirstHitThatIsAboutFood() throws {
        let photo = try XCTUnwrap(DishPhotoSearch.pick(searchResponse: Data(searchFixture.utf8)))
        XCTAssertEqual(photo.title, "Pizza Margherita", "the name list ranked first and the writer are passed over")
        XCTAssertEqual(photo.imageURL.absoluteString, "https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ab/Neapolitan_pizza.jpg/960px-Neapolitan_pizza.jpg?utm_source=en.wikipedia.org")
        XCTAssertTrue(photo.pageURL.absoluteString.hasPrefix("https://commons.wikimedia.org/wiki/File:Neapolitan_pizza_at_Trappica"))
    }

    func testNoPhotoWhenNothingFitsIsNormal() {
        let company = """
        {"query":{"pages":{
          "1":{"title":"Goody's Burger House","index":1,"thumbnail":{"source":"https://x/a.jpg"},"pageimage":"a.jpg","description":"Greek fast food company"},
          "2":{"title":"Hawkins House of Burgers","index":2,"thumbnail":{"source":"https://x/logo.png"},"pageimage":"logo.png","description":"Hamburger restaurant in California"},
          "3":{"title":"History of pizza","index":3,"description":"Italian dish"},
          "4":{"title":"Some logo","index":4,"thumbnail":{"source":"https://x/l.svg"},"pageimage":"l.svg","description":"Fried dish"}
        }}}
        """
        XCTAssertNil(DishPhotoSearch.pick(searchResponse: Data(company.utf8)))
        XCTAssertNil(DishPhotoSearch.pick(searchResponse: Data("{\"batchcomplete\":\"\"}".utf8)), "no hits at all")
        XCTAssertNil(DishPhotoSearch.pick(searchResponse: Data("not json".utf8)))
    }

    func testFoodDescriptions() {
        XCTAssertTrue(DishPhotoSearch.looksLikeFood(description: "Stir-fried noodle dish from Thailand"))
        XCTAssertTrue(DishPhotoSearch.looksLikeFood(description: "South and Southeast Asian dessert"))
        XCTAssertTrue(DishPhotoSearch.looksLikeFood(description: "French style chicken stew"))
        XCTAssertFalse(DishPhotoSearch.looksLikeFood(description: "2015 Netflix documentary series"))
        XCTAssertFalse(DishPhotoSearch.looksLikeFood(description: "Annual South Korean food festival"))
        XCTAssertFalse(DishPhotoSearch.looksLikeFood(description: "American chef"))
        XCTAssertFalse(DishPhotoSearch.looksLikeFood(description: nil))
    }

    func testCreditIsReadAsPlainText() throws {
        let fixture = """
        {"batchcomplete":"","query":{"pages":{"27428512":{"pageid":27428512,"ns":6,"title":"File:Phat Thai kung Chang Khien street stall.jpg","imageinfo":[{"extmetadata":{
          "Artist":{"value":"<a href=\\"//commons.wikimedia.org/wiki/User:Takeaway\\" title=\\"User:Takeaway\\">Takeaway</a>","source":"commons-desc-page"},
          "LicenseShortName":{"value":"CC BY-SA 3.0","source":"commons-desc-page","hidden":""}}}]}}}}
        """
        let credit = try XCTUnwrap(DishPhotoSearch.credit(response: Data(fixture.utf8)))
        XCTAssertEqual(credit.artist, "Takeaway")
        XCTAssertEqual(credit.license, "CC BY-SA 3.0")
        XCTAssertNil(DishPhotoSearch.credit(response: Data("{}".utf8)))
        XCTAssertEqual(DishPhotoSearch.plainText("<span>Tom &amp; Co</span>"), "Tom & Co")
    }

    func testLookupURLsCarryOnlyTheDishName() throws {
        let url = try XCTUnwrap(DishPhotoSearch.searchURL(term: "Pad thai"))
        XCTAssertEqual(url.host, "en.wikipedia.org")
        XCTAssertTrue(url.absoluteString.contains("gsrsearch=Pad%20thai"))
        XCTAssertEqual(try XCTUnwrap(DishPhotoSearch.creditURL(fileName: "A b.jpg")).host, "commons.wikimedia.org")
        XCTAssertFalse(DishPhotoSearch.userAgent.contains("@"), "the client name says nothing about the user")
    }
}
