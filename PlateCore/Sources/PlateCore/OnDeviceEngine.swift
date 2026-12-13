import CoreGraphics
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The one way in to Apple's on-device model. Everything that touches
/// FoundationModels is in this file, behind a compile gate and an iOS 27
/// availability check, so the app still builds for and runs on iOS 17.
/// Image input (`Attachment`) starts with iOS 27.
enum OnDeviceModelBridge {
    /// What the system says about the model on this device, right now.
    static var availability: OnDeviceAvailability {
        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .deviceNotEligible
            case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceNotEnabled
            case .unavailable(.modelNotReady): return .modelNotReady
            // A reason added by a later system: not usable, and "still getting ready" is the closest thing to say.
            case .unavailable: return .modelNotReady
            }
        }
        #endif
        return .unsupportedOS
    }

    /// Asks the model about one photo. Nothing leaves the device.
    static func answer(image: CGImage, instructions: String, prompt: String, wantsVerdict: Bool) async throws -> OnDeviceAnswer {
        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            let availability = availability
            guard availability.canRun else { throw OnDeviceError.unavailable(availability) }
            do {
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                let options = GenerationOptions(temperature: 0)
                if wantsVerdict {
                    let response = try await session.respond(generating: GeneratedCheck.self, options: options) {
                        prompt
                        Attachment(image)
                    }
                    return response.content.answer
                }
                let response = try await session.respond(generating: GeneratedMeal.self, options: options) {
                    prompt
                    Attachment(image)
                }
                return response.content.answer
            } catch let error as OnDeviceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw OnDeviceError.failed(error.localizedDescription)
            }
        }
        #endif
        throw OnDeviceError.unavailable(.unsupportedOS)
    }
}

#if canImport(FoundationModels)

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct GeneratedItem {
    @Guide(description: "Ingredient or drink name with how it is prepared, such as grilled salmon fillet or iced latte")
    var name: String
    @Guide(description: "Weight in grams as served. For a drink, its volume in millilitres")
    var amount: Double
    @Guide(description: "none for food. Otherwise the kind of drink", .anyOf(OnDeviceAnalysis.drinkKinds))
    var drinkKind: String
    @Guide(description: "Kilocalories per 100 g, or per 100 mL for a drink")
    var kcalPer100: Double
    @Guide(description: "Protein in grams per 100")
    var proteinPer100: Double
    @Guide(description: "Carbohydrate in grams per 100")
    var carbsPer100: Double
    @Guide(description: "Fat in grams per 100")
    var fatPer100: Double
    @Guide(description: "Fibre in grams per 100")
    var fiberPer100: Double
    @Guide(description: "Sugar in grams per 100")
    var sugarPer100: Double
    @Guide(description: "Sodium in milligrams per 100")
    var sodiumMgPer100: Double
    @Guide(description: "Caffeine in milligrams per 100. 0 when there is none")
    var caffeineMgPer100: Double

    var item: OnDeviceAnswer.Item {
        OnDeviceAnswer.Item(
            name: name, amount: amount, drinkKind: drinkKind, kcal: kcalPer100, proteinG: proteinPer100, carbsG: carbsPer100,
            fatG: fatPer100, fiberG: fiberPer100, sugarG: sugarPer100, sodiumMg: sodiumMgPer100, caffeineMg: caffeineMgPer100
        )
    }
}

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct GeneratedMeal {
    @Guide(description: "False when the photo shows no food or drink")
    var isFood: Bool
    @Guide(description: "Short name for the meal or drink, such as Salmon rice bowl or Iced latte")
    var dishName: String
    @Guide(description: "One sentence describing what the photo shows")
    var summary: String
    @Guide(description: "How sure you are of what it is and how much there is", .anyOf(["low", "medium", "high"]))
    var confidence: String
    @Guide(description: "One sentence on how the amounts were sized")
    var portionNotes: String
    @Guide(description: "Every ingredient and drink. Empty when there is no food or drink", .maximumCount(12))
    var items: [GeneratedItem]

    var answer: OnDeviceAnswer {
        OnDeviceAnswer(isFood: isFood, dishName: dishName, summary: summary, confidence: confidence, portionNotes: portionNotes, items: items.map(\.item))
    }
}

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct GeneratedVerdict {
    @Guide(description: "healthy: a good everyday choice. moderate: fine in a sensible portion. less_healthy: best kept occasional", .anyOf(["healthy", "moderate", "less_healthy"]))
    var rating: String
    @Guide(description: "One plain sentence giving the verdict and its main reason")
    var headline: String
    @Guide(description: "Short points on what is good about it", .maximumCount(3))
    var positives: [String]
    @Guide(description: "Short points on what to watch", .maximumCount(3))
    var concerns: [String]
    @Guide(description: "Practical suggestions, such as a smaller portion or a swap", .maximumCount(3))
    var suggestions: [String]
}

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct GeneratedCheck {
    var meal: GeneratedMeal
    var verdict: GeneratedVerdict

    var answer: OnDeviceAnswer {
        var answer = meal.answer
        answer.verdict = OnDeviceAnswer.Verdict(rating: verdict.rating, headline: verdict.headline, positives: verdict.positives, concerns: verdict.concerns, suggestions: verdict.suggestions)
        return answer
    }
}

#endif
