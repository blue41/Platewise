import UIKit

/// A drawn sample plate and a canned answer, so the flow can be tried without
/// a camera, an API key or the network. Nothing here is sent anywhere.
struct DemoMealAnalyzer: MealAnalyzer {
    var answer = DemoMeal.analysis
    /// Set only when standing in for an engine in a simulator sample.
    var engine: AnalysisEngine?

    func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis {
        try await Task.sleep(nanoseconds: 900_000_000)
        var result = answer
        // A verdict only comes back when one was asked for, as with the real analysis.
        result.assessment = purpose == .check ? DemoMeal.assessment : nil
        result.engine = engine
        return result
    }
}

/// A drawn iced latte with a canned answer, to try the drink path of the photo flow.
enum DemoDrink {
    static var draft: MealDraft {
        MealDraft(image: image, geometry: nil, source: .demoDrink)
    }

    static let analysis: MealAnalysis = {
        var latte = Ingredient.drink(
            name: "Iced latte",
            kind: .coffee,
            volumeMl: 350,
            per100Ml: Nutrients(kcal: 44, proteinG: 2.4, carbsG: 3.7, fatG: 2.2, fiberG: 0, sugarG: 3.7, sodiumMg: 32, saturatedFatG: 1.4, monoFatG: 0.6, polyFatG: 0.1, cholesterolMg: 8, potassiumMg: 130, calciumMg: 85, magnesiumMg: 9, zincMg: 0.3, vitaminAMcg: 30, vitaminB12Mcg: 0.3, folateMcg: 4, caffeineMg: 22, waterMl: 90, hasDetail: true)
        )
        latte.confidence = .medium
        latte.note = "Tall glass about three-quarters liquid, the rest ice"
        return MealAnalysis(
            dishName: "Iced latte",
            summary: "A tall glass of iced latte made with whole milk.",
            confidence: .medium,
            portionNotes: "Sized from the glass: about 450 mL to the brim, with roughly a quarter of it ice. Whether the milk is whole or skimmed changes the calories most.",
            items: [latte]
        )
    }()

    static let image: UIImage = {
        let size = CGSize(width: 1200, height: 1600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(red: 0.86, green: 0.84, blue: 0.80, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Glass, wider at the top
            let glass = UIBezierPath()
            glass.move(to: CGPoint(x: 360, y: 300))
            glass.addLine(to: CGPoint(x: 840, y: 300))
            glass.addLine(to: CGPoint(x: 780, y: 1300))
            glass.addLine(to: CGPoint(x: 420, y: 1300))
            glass.close()
            cg.setShadow(offset: CGSize(width: 0, height: 24), blur: 50, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            glass.fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)

            // Coffee and milk
            cg.saveGState()
            glass.addClip()
            UIColor(red: 0.78, green: 0.62, blue: 0.46, alpha: 1).setFill()
            cg.fill(CGRect(x: 300, y: 430, width: 600, height: 900))
            UIColor(red: 0.90, green: 0.80, blue: 0.68, alpha: 1).setFill()
            cg.fill(CGRect(x: 300, y: 900, width: 600, height: 430))
            // Ice
            UIColor(white: 1, alpha: 0.55).setFill()
            for (x, y, angle) in [(470.0, 500.0, 0.3), (640.0, 470.0, -0.2), (560.0, 640.0, 0.5), (700.0, 650.0, 0.1)] {
                cg.saveGState()
                cg.translateBy(x: x, y: y)
                cg.rotate(by: angle)
                UIBezierPath(roundedRect: CGRect(x: -65, y: -65, width: 130, height: 130), cornerRadius: 22).fill()
                cg.restoreGState()
            }
            cg.restoreGState()

            UIColor(white: 0.80, alpha: 1).setStroke()
            glass.lineWidth = 10
            glass.stroke()

            // Straw
            UIColor(red: 0.20, green: 0.55, blue: 0.40, alpha: 1).setStroke()
            cg.setLineWidth(26)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 740, y: 150))
            cg.addLine(to: CGPoint(x: 620, y: 1200))
            cg.strokePath()
        }
    }()
}

enum DemoMeal {
    static var draft: MealDraft {
        MealDraft(image: image, geometry: geometry, source: .demo)
    }

    /// The same plate, opened as a food check.
    static var checkDraft: MealDraft {
        MealDraft(image: image, geometry: geometry, source: .demo, purpose: .check)
    }

    /// The canned verdict for the demo plate.
    static let assessment = HealthAssessment(
        rating: .healthy,
        headline: "A balanced plate: plenty of protein and healthy fats, with a moderate amount of rice.",
        positives: [
            "About 38 g of protein, mostly from the salmon",
            "Omega-3 fats from the salmon and little saturated fat",
            "Broccoli adds fibre, vitamin C and folate",
        ],
        concerns: [
            "White rice is the main source of calories after the salmon and has little fibre",
        ],
        suggestions: [
            "Swap half the rice for more broccoli to cut about 100 kcal and add fibre",
            "Go easy on any extra sauce: soy sauce would add a lot of sodium",
            "Brown rice instead of white would keep you full for longer",
        ]
    )

    static let analysis = MealAnalysis(
        dishName: "Salmon, rice and broccoli",
        summary: "Grilled salmon fillet with steamed white rice, broccoli and a lemon wedge.",
        confidence: .medium,
        portionNotes: "Sized from the LiDAR span: the plate is about 26 cm across and the rice mound peaks near 4.5 cm. The amount of oil on the salmon is the biggest unknown.",
        items: [
            Ingredient(name: "Grilled salmon fillet", grams: 140, per100g: Nutrients(kcal: 206, proteinG: 22, carbsG: 0, fatG: 13, fiberG: 0, sugarG: 0, sodiumMg: 61, saturatedFatG: 2.5, monoFatG: 4.5, polyFatG: 4, cholesterolMg: 63, potassiumMg: 384, calciumMg: 15, ironMg: 0.3, magnesiumMg: 30, zincMg: 0.4, vitaminAMcg: 15, vitaminDMcg: 13, vitaminB12Mcg: 2.8, folateMcg: 34, hasDetail: true), confidence: .medium, note: "About 12 × 6 cm and 2.5 cm thick"),
            Ingredient(name: "Steamed white rice", grams: 180, per100g: Nutrients(kcal: 130, proteinG: 2.7, carbsG: 28, fatG: 0.3, fiberG: 0.4, sugarG: 0.1, sodiumMg: 1, saturatedFatG: 0.1, monoFatG: 0.1, polyFatG: 0.1, potassiumMg: 35, calciumMg: 10, ironMg: 1.2, magnesiumMg: 12, zincMg: 0.5, folateMcg: 58, hasDetail: true), confidence: .high, note: "Roughly one cup"),
            Ingredient(name: "Steamed broccoli", grams: 85, per100g: Nutrients(kcal: 35, proteinG: 2.4, carbsG: 7.2, fatG: 0.4, fiberG: 3.3, sugarG: 1.4, sodiumMg: 41, saturatedFatG: 0.1, polyFatG: 0.2, potassiumMg: 293, calciumMg: 40, ironMg: 0.7, magnesiumMg: 21, zincMg: 0.45, vitaminAMcg: 77, vitaminCMg: 65, folateMcg: 108, hasDetail: true), confidence: .high),
            Ingredient(name: "Olive oil (cooking)", grams: 7, per100g: Nutrients(kcal: 884, proteinG: 0, carbsG: 0, fatG: 100, fiberG: 0, sugarG: 0, sodiumMg: 2, saturatedFatG: 14, monoFatG: 73, polyFatG: 10.5, potassiumMg: 1, calciumMg: 1, ironMg: 0.6, hasDetail: true), visibility: .inferred, confidence: .low, note: "Sheen on the salmon suggests it was oiled"),
            Ingredient(name: "Lemon wedge", grams: 15, per100g: Nutrients(kcal: 29, proteinG: 1.1, carbsG: 9.3, fatG: 0.3, fiberG: 2.8, sugarG: 2.5, sodiumMg: 2, saturatedFatG: 0, potassiumMg: 138, calciumMg: 26, ironMg: 0.6, magnesiumMg: 8, zincMg: 0.1, vitaminAMcg: 1, vitaminCMg: 53, folateMcg: 11, hasDetail: true), confidence: .high),
        ]
    )

    static let geometry = PortionGeometry(
        cameraDistanceCm: 38.4,
        tiltDegrees: 7.5,
        sceneWidthCm: 34.2,
        sceneHeightCm: 45.6,
        raisedAreaCm2: 548,
        maxHeightCm: 4.6,
        raisedVolumeMl: 720,
        heightGridCm: [
            [0, 0, 0, 0, 0, 0],
            [0, 0.9, 1.4, 1.4, 0.9, 0],
            [0.6, 1.5, 3.2, 2.8, 1.6, 0.5],
            [1.2, 3.1, 4.6, 2.9, 2.4, 1.1],
            [1.2, 3.6, 4.1, 3.4, 3.0, 1.1],
            [0.6, 1.6, 2.6, 3.1, 1.9, 0.5],
            [0, 0.9, 1.4, 1.5, 0.9, 0],
            [0, 0, 0, 0, 0, 0],
        ],
        depthCoverage: 0.98
    )

    static let image: UIImage = {
        let size = CGSize(width: 1200, height: 1600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext

            // Table
            UIColor(red: 0.55, green: 0.39, blue: 0.26, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.48, green: 0.33, blue: 0.21, alpha: 1).setStroke()
            cg.setLineWidth(3)
            for x in stride(from: 0, through: 1200, by: 150) {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x + 30, y: 1600))
            }
            cg.strokePath()

            // Plate with a soft shadow
            let plate = CGRect(x: 130, y: 330, width: 940, height: 940)
            cg.setShadow(offset: CGSize(width: 0, height: 22), blur: 50, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            cg.fillEllipse(in: plate)
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(white: 0.91, alpha: 1).setStroke()
            cg.setLineWidth(6)
            cg.strokeEllipse(in: plate.insetBy(dx: 95, dy: 95))

            // Rice
            UIColor(red: 0.96, green: 0.94, blue: 0.88, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 250, y: 600, width: 400, height: 360))
            UIColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 1).setFill()
            var seed: UInt64 = 11
            func random() -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat((seed >> 33) % 10_000) / 10_000
            }
            for _ in 0..<260 {
                let angle = random() * 2 * .pi, radius = random().squareRoot()
                let x = 450 + cos(angle) * radius * 185, y = 780 + sin(angle) * radius * 165
                cg.saveGState()
                cg.translateBy(x: x, y: y)
                cg.rotate(by: random() * .pi)
                cg.fillEllipse(in: CGRect(x: -11, y: -4, width: 22, height: 8))
                cg.restoreGState()
            }

            // Salmon
            cg.saveGState()
            cg.translateBy(x: 760, y: 720)
            cg.rotate(by: 0.35)
            let fillet = UIBezierPath(roundedRect: CGRect(x: -110, y: -220, width: 220, height: 440), cornerRadius: 70)
            UIColor(red: 0.96, green: 0.52, blue: 0.36, alpha: 1).setFill()
            fillet.fill()
            UIColor(red: 0.99, green: 0.72, blue: 0.58, alpha: 1).setStroke()
            cg.setLineWidth(9)
            for y in stride(from: -170, through: 170, by: 56) {
                cg.move(to: CGPoint(x: -90, y: CGFloat(y) + 22))
                cg.addQuadCurve(to: CGPoint(x: 90, y: CGFloat(y) + 22), control: CGPoint(x: 0, y: CGFloat(y) - 24))
            }
            cg.strokePath()
            cg.restoreGState()

            // Broccoli
            for (x, y) in [(430.0, 1050.0), (560.0, 1090.0), (500.0, 1150.0), (650.0, 1040.0)] {
                UIColor(red: 0.62, green: 0.75, blue: 0.40, alpha: 1).setFill()
                cg.fill(CGRect(x: x - 12, y: y, width: 24, height: 60))
                for (dx, dy, r) in [(0.0, -10.0, 46.0), (-34.0, 8.0, 34.0), (34.0, 8.0, 34.0), (-16.0, -34.0, 30.0), (18.0, -32.0, 30.0)] {
                    UIColor(red: 0.20, green: 0.50, blue: 0.22, alpha: 1).setFill()
                    cg.fillEllipse(in: CGRect(x: x + dx - r, y: y + dy - r, width: r * 2, height: r * 2))
                }
                UIColor(red: 0.30, green: 0.62, blue: 0.30, alpha: 1).setFill()
                cg.fillEllipse(in: CGRect(x: x - 22, y: y - 34, width: 30, height: 30))
            }

            // Lemon wedge
            let lemon = UIBezierPath()
            lemon.move(to: CGPoint(x: 800, y: 1040))
            lemon.addArc(withCenter: CGPoint(x: 800, y: 1040), radius: 95, startAngle: 0.15, endAngle: .pi - 0.15, clockwise: true)
            lemon.close()
            UIColor(red: 0.98, green: 0.85, blue: 0.25, alpha: 1).setFill()
            lemon.fill()
            UIColor(red: 0.99, green: 0.93, blue: 0.60, alpha: 1).setStroke()
            lemon.lineWidth = 10
            lemon.stroke()
        }
    }()
}
