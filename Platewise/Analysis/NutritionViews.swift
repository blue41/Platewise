import SwiftUI

/// Calories, the three macros and the smaller figures for a set of nutrients.
struct TotalsCard: View {
    let totals: Nutrients
    var grams: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(totals.kcal.wholeText)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("kcal").font(.title3).foregroundStyle(.secondary)
                Spacer()
                if let grams {
                    Text("\(grams.wholeText) g total").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            MacroBar(totals: totals)
            HStack {
                MacroStat(label: "Protein", grams: totals.proteinG, color: MacroColor.protein)
                Spacer()
                MacroStat(label: "Carbs", grams: totals.carbsG, color: MacroColor.carbs)
                Spacer()
                MacroStat(label: "Fat", grams: totals.fatG, color: MacroColor.fat)
            }
            Divider()
            HStack {
                MinorStat(label: "Fibre", value: "\(totals.fiberG.shortText) g")
                Spacer()
                MinorStat(label: "Sugar", value: "\(totals.sugarG.shortText) g")
                Spacer()
                MinorStat(label: "Sodium", value: "\(totals.sodiumMg.wholeText) mg")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// Share of calories coming from protein, carbs and fat.
struct MacroBar: View {
    let totals: Nutrients

    var body: some View {
        let protein = totals.proteinG * 4, carbs = totals.carbsG * 4, fat = totals.fatG * 9
        let sum = max(protein + carbs + fat, 0.001)
        GeometryReader { proxy in
            HStack(spacing: 2) {
                MacroColor.protein.frame(width: max(0, proxy.size.width * protein / sum - 2))
                MacroColor.carbs.frame(width: max(0, proxy.size.width * carbs / sum - 2))
                MacroColor.fat
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
    }
}

struct MacroStat: View {
    let label: String
    let grams: Double
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(grams.wholeText) g").font(.headline).contentTransition(.numericText())
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct MinorStat: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
        .font(.footnote)
    }
}

/// The finer breakdown, folded away by default. Only shown for meals that have it.
struct MoreNutrients: View {
    let totals: Nutrients

    var body: some View {
        DisclosureGroup("More nutrients") {
            row("Saturated fat", totals.saturatedFatG, "g")
            row("Monounsaturated fat", totals.monoFatG, "g")
            row("Polyunsaturated fat", totals.polyFatG, "g")
            row("Cholesterol", totals.cholesterolMg, "mg")
            row("Potassium", totals.potassiumMg, "mg")
            row("Calcium", totals.calciumMg, "mg")
            row("Iron", totals.ironMg, "mg")
            row("Magnesium", totals.magnesiumMg, "mg")
            row("Zinc", totals.zincMg, "mg")
            row("Vitamin A", totals.vitaminAMcg, "µg")
            row("Vitamin C", totals.vitaminCMg, "mg")
            row("Vitamin D", totals.vitaminDMcg, "µg")
            row("Vitamin B12", totals.vitaminB12Mcg, "µg")
            row("Folate", totals.folateMcg, "µg")
            row("Caffeine", totals.caffeineMg, "mg")
            row("Alcohol", totals.alcoholG, "g")
            row("Water", totals.waterMl, "mL")
        }
    }

    private func row(_ label: String, _ value: Double, _ unit: String) -> some View {
        LabeledContent(label, value: "\(value >= 10 ? value.wholeText : value.shortText) \(unit)").font(.subheadline)
    }
}

/// What a drink adds up to: volume, caffeine, sugar, alcohol and how much of it
/// counts toward the water goal. Shown for anything that contains a drink.
struct DrinkFacts: View {
    let items: [Ingredient]
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"

    var body: some View {
        let unit = VolumeUnit.current(setting: unitSetting)
        let drinks = items.filter { $0.drink != nil }
        let totals = drinks.reduce(Nutrients.zero) { $0 + $1.nutrients }
        LabeledContent("Volume", value: unit.text(ml: drinks.reduce(0) { $0 + $1.grams }))
        LabeledContent("Counts toward water", value: unit.text(ml: totals.hydrationMl))
        LabeledContent("Caffeine", value: "\(totals.caffeineMg.wholeText) mg")
        LabeledContent("Sugar", value: "\(totals.sugarG.shortText) g")
        if totals.alcoholG > 0 {
            LabeledContent("Alcohol", value: totals.alcoholText)
        }
    }
}

/// One ingredient with an editable weight. Calories follow the weight.
struct IngredientRow: View {
    @Binding var item: Ingredient
    var focus: FocusState<UUID?>.Binding

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.name).font(.body.weight(.medium))
                    if item.visibility == .inferred { Tag(text: "assumed", tint: .orange) }
                }
                let n = item.nutrients
                Text("P \(n.proteinG.wholeText) · C \(n.carbsG.wholeText) · F \(n.fatG.wholeText) g")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !item.note.isEmpty {
                    Text(item.note).font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 3) {
                    GramsField(grams: $item.grams)
                        .focused(focus, equals: item.id)
                        .accessibilityLabel(item.drink == nil ? "\(item.name) weight in grams" : "\(item.name) volume in millilitres")
                    Text(item.amountUnit).foregroundStyle(.secondary)
                }
                Text("\(item.nutrients.kcal.wholeText) kcal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .padding(.vertical, 2)
    }
}

/// Whole-gram entry. Tapping it clears the field and shows the old weight as a
/// placeholder, so typing replaces the value; leaving it empty keeps the old one.
struct GramsField: View {
    @Binding var grams: Double
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(Self.text(for: grams), text: $text)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .frame(width: 54)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .onAppear { text = Self.text(for: grams) }
            .onChange(of: isFocused) { _, focused in
                text = focused ? "" : Self.text(for: grams)
            }
            .onChange(of: text) { _, entered in
                let digits = String(entered.filter(\.isASCII).filter(\.isNumber).prefix(4))
                if digits != entered { text = digits }
                // An empty field means "not changed yet", not zero grams.
                if isFocused, let value = Double(digits), value != grams { grams = value }
            }
            .onChange(of: grams) { _, updated in
                if !isFocused { text = Self.text(for: updated) }
            }
    }

    private static func text(for grams: Double) -> String {
        String(Int(max(0, min(grams, 9999)).rounded()))
    }
}

/// The LiDAR measurements behind a portion estimate.
struct DepthSummary: View {
    let geometry: PortionGeometry

    var body: some View {
        LabeledContent("Camera to table", value: "\(geometry.cameraDistanceCm.shortText) cm")
        if geometry.sceneWidthCm > 0 {
            LabeledContent("Photo covers", value: "\(geometry.sceneWidthCm.wholeText) × \(geometry.sceneHeightCm.wholeText) cm")
        }
        LabeledContent("Tallest point", value: "\(geometry.maxHeightCm.shortText) cm")
        LabeledContent("Volume above table", value: "\(geometry.raisedVolumeMl.wholeText) mL")
    }
}

/// Draws the height grid over the photo: warmer and more opaque means taller.
struct HeightMapOverlay: View {
    let geometry: PortionGeometry

    var body: some View {
        let grid = geometry.heightGridCm
        let peak = max(geometry.maxHeightCm, 1)
        GeometryReader { proxy in
            let rows = grid.count
            let cols = grid.first?.count ?? 0
            if rows > 0, cols > 0 {
                let cellWidth = proxy.size.width / CGFloat(cols)
                let cellHeight = proxy.size.height / CGFloat(rows)
                ForEach(0..<rows, id: \.self) { row in
                    ForEach(0..<cols, id: \.self) { col in
                        let value = grid[row][col]
                        let level = min(1, max(0, value) / peak)
                        ZStack {
                            Rectangle().fill(Color(hue: 0.60 - 0.60 * level, saturation: 0.9, brightness: 1).opacity(value <= 0.2 ? 0.08 : 0.25 + 0.4 * level))
                            if value >= 0.5 {
                                Text(value.shortText)
                                    .font(.system(size: min(cellWidth, cellHeight) * 0.3, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .shadow(radius: 2)
                            }
                        }
                        .frame(width: cellWidth, height: cellHeight)
                        .border(.white.opacity(0.25), width: 0.5)
                        .position(x: (CGFloat(col) + 0.5) * cellWidth, y: (CGFloat(row) + 0.5) * cellHeight)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
