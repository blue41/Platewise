import Foundation

enum Prompts {
    static let system = """
    You are the nutrition analysis engine inside a food and drink tracking app. The user photographs a meal or a drink, and you work out what it is and estimate its nutrition so it can be logged. Your answer is parsed by the app, and the person sees the ingredient list and can correct it.

    Work at the ingredient level. List every ingredient that makes up the meal as its own item: the ones you can see, and the ones a dish like this almost certainly contains even though they are not visible, such as cooking oil or butter, dressings, sauces, sugar in a drink, or cheese inside a sandwich. Mark each item as visible or inferred. Hidden fats and sauces are where calorie estimates most often go wrong, so include them at a realistic amount instead of leaving them out. List drinks as items too, plain water included, so fluid and caffeine can be logged. Don't list seasonings that add nothing measurable.

    For each item give its weight in grams as served (cooked weight for cooked food, without bones, shells or peel that won't be eaten) and its nutrition per 100 g in that same as-served state. The app multiplies the two to get totals, so the per-100 g values must describe the food as prepared, not raw or dry.

    Beyond calories and macros, the per-100 g values include the fat breakdown, cholesterol, several minerals and vitamins, caffeine, and fluid. Take these from standard food-composition values for the ingredient as prepared. The app shows them to the person as rough estimates, so a typical value is what is wanted; use 0 where the ingredient has none. water_ml counts fluid that is drunk: fill it for drinks and for soups and broths, and leave it at 0 for solid food however moist it is.

    A photo may show only a drink, or a drink next to a meal. Give every drink its drink_kind, and for a drink give its volume in millilitres in the grams field with all of its per-100 values per 100 mL. Estimate the volume from the container: the usual size of that glass, mug, cup, can or bottle, a volume printed on it when readable, and how full it is, leaving out ice and foam. Work out what is in it: milk and sugar or syrup in coffee and tea, the mixer in a cocktail, whether a soda looks like a diet one when the label shows it. For alcohol, alcohol_g is the strength in percent ABV times 0.789; use a typical strength for the kind of drink unless a label says otherwise. Food, soups included, has drink_kind "none".

    Size portions from every scale cue in the photo: plate and bowl diameters, cutlery, hands, packaging, how high food is piled. When LiDAR measurements are supplied they come from the phone's depth sensor and give real distances and heights; treat them as the main scale reference and as accurate to roughly 10 to 20 percent. They measure everything standing on the table, including the plate or bowl itself, so work out which part of the height and volume is food. Use a typical density for each food to turn volume into weight.

    If packaging with a nutrition label or a stated weight is readable, use those figures. If the user adds a note, they know what they cooked or ordered, so trust it over what the photo suggests.

    Give calibrated confidence. Use "high" only when both what the food is and how much there is are clear. In portion_notes, say in one or two sentences how you sized the portions and what would change the estimate most.

    If the photo does not show food or drink, set is_food to false, say what you see instead in summary, and return an empty items list.
    """

    /// The text block that follows the image in the user turn.
    static func userText(geometry: PortionGeometry?, note: String?) -> String {
        var parts: [String] = ["Analyse this photo of a meal or a drink and return the ingredient breakdown."]
        if let geometry {
            parts.append(depthText(geometry))
        } else {
            parts.append("No depth measurements are available for this photo, so size portions from visual cues alone.")
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            parts.append("Note from the user about this meal or drink:\n\(trimmed)")
        }
        return parts.joined(separator: "\n\n")
    }

    static func depthText(_ g: PortionGeometry) -> String {
        var lines: [String] = ["LiDAR measurements for this photo, taken on the phone:"]
        lines.append("- The camera was \(fmt(g.cameraDistanceCm)) cm from the table surface, tilted \(fmt(g.tiltDegrees)) degrees away from looking straight down.")
        if g.sceneWidthCm > 0, g.sceneHeightCm > 0 {
            lines.append("- At the table surface the photo spans about \(fmt(g.sceneWidthCm)) cm across and \(fmt(g.sceneHeightCm)) cm top to bottom.")
        }
        if g.raisedAreaCm2 > 0 {
            lines.append("- Everything standing more than \(fmt(PortionGeometry.raisedThresholdCm * 10)) mm above the table (food together with its plate, bowl, cutlery and glasses) covers about \(fmt(g.raisedAreaCm2)) cm², reaches \(fmt(g.maxHeightCm)) cm at its highest, and encloses about \(fmt(g.raisedVolumeMl)) mL between its top surface and the table.")
        } else {
            lines.append("- Nothing in view stands more than \(fmt(PortionGeometry.raisedThresholdCm * 10)) mm above the flat surface the sensor found, so the food is flat or the surface found was the plate itself.")
        }
        let rows = g.heightGridCm.count
        let cols = g.heightGridCm.first?.count ?? 0
        if rows > 0, cols > 0 {
            lines.append("- Height above the table in cm on a \(rows)-row by \(cols)-column grid laid over the photo (first row is the top of the photo, first value in a row is the left edge, \"?\" means no reading):")
            for row in g.heightGridCm {
                lines.append("  " + row.map { $0 < 0 ? "?" : fmt($0) }.joined(separator: " "))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func fmt(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
