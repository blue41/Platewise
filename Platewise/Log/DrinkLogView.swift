import SwiftData
import SwiftUI

/// Logs a drink from a preset or by hand. Every figure can be changed before saving.
struct DrinkLogView: View {
    /// The day on screen when the sheet was opened; the drink is logged to it.
    let day: Date
    /// A drink to start from, as when coming from a photo. Nil starts on a preset.
    var starting: Ingredient?
    /// True when the drink came from a canned answer, so it is saved as sample data.
    var isSample = false
    var onSaved: (Meal) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"

    @State private var presetID = DrinkPreset.all[2].id
    @State private var name = ""
    @State private var kind = DrinkKind.water
    /// In the unit on screen.
    @State private var amount = 0.0
    @State private var per100 = Nutrients.zero
    @State private var abvPercent = 0.0
    @State private var hydrationPercent = 100.0
    @State private var saveError: String?
    @State private var didLoad = false
    @FocusState private var editing: Bool

    private static let customID = "custom"

    private var unit: VolumeUnit { VolumeUnit.current(setting: unitSetting) }

    /// The drink as it will be saved.
    private var item: Ingredient {
        var values = per100
        values.alcoholG = Alcohol.gramsPer100Ml(abvPercent: abvPercent)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Ingredient.drink(
            name: trimmed.isEmpty ? kind.label : trimmed,
            kind: kind,
            volumeMl: unit.ml(from: amount),
            per100Ml: values,
            hydrationFactor: hydrationPercent / 100
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Drink", selection: $presetID) {
                        ForEach(DrinkPreset.all) { Text($0.name).tag($0.id) }
                        Text("Custom").tag(Self.customID)
                    }
                    .accessibilityIdentifier("drinkPresetPicker")
                    TextField("Name", text: $name)
                    Picker("Kind", selection: $kind) {
                        ForEach(DrinkKind.allCases) { Text($0.label).tag($0) }
                    }
                    NumberRow(label: "Amount", value: $amount, unit: unit.symbol, focus: $editing)
                } footer: {
                    Text("Pick a drink to fill in typical figures, then change anything that differs.")
                }

                Section("This drink") {
                    let totals = item.nutrients
                    LabeledContent("Calories", value: "\(totals.kcal.wholeText) kcal")
                    LabeledContent("Sugar", value: "\(totals.sugarG.shortText) g")
                    LabeledContent("Caffeine", value: "\(totals.caffeineMg.wholeText) mg")
                    LabeledContent("Alcohol", value: totals.alcoholG > 0 ? totals.alcoholText : "None")
                    LabeledContent("Counts toward water", value: unit.text(ml: totals.hydrationMl))
                }

                Section {
                    NumberRow(label: "Calories", value: $per100.kcal, unit: "kcal", focus: $editing)
                    NumberRow(label: "Carbs", value: $per100.carbsG, unit: "g", focus: $editing)
                    NumberRow(label: "Sugar", value: $per100.sugarG, unit: "g", focus: $editing)
                    NumberRow(label: "Protein", value: $per100.proteinG, unit: "g", focus: $editing)
                    NumberRow(label: "Fat", value: $per100.fatG, unit: "g", focus: $editing)
                    NumberRow(label: "Caffeine", value: $per100.caffeineMg, unit: "mg", focus: $editing)
                } header: {
                    Text("Per 100 mL")
                }

                Section {
                    NumberRow(label: "Alcohol", value: $abvPercent, unit: "% ABV", focus: $editing)
                    NumberRow(label: "Counts toward water", value: $hydrationPercent, unit: "%", focus: $editing)
                } footer: {
                    Text("How much of a drink counts toward your water goal is a rough convention: water counts in full, coffee and sugary drinks a little less, alcohol much less.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log a Drink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(amount <= 0)
                }
            }
            .keyboardDoneBar(isActive: editing) { editing = false }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                if let starting { load(starting) } else { apply(presetID) }
            }
            .onChange(of: presetID) { _, id in apply(id) }
            .onChange(of: kind) { old, new in
                // Follow the new kind unless the user has set their own share.
                if hydrationPercent == old.hydrationFactor * 100 { hydrationPercent = new.hydrationFactor * 100 }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func apply(_ id: String) {
        guard let preset = DrinkPreset.all.first(where: { $0.id == id }) else {
            // Custom keeps what is on screen as the starting point.
            return
        }
        name = preset.name
        kind = preset.kind
        amount = (unit.value(fromMl: preset.servingMl) * 10).rounded() / 10
        if unit == .milliliters { amount = preset.servingMl }
        per100 = preset.per100Ml
        abvPercent = (Alcohol.abvPercent(gramsPer100Ml: preset.per100Ml.alcoholG) * 10).rounded() / 10
        hydrationPercent = preset.kind.hydrationFactor * 100
    }

    /// Starts on Custom with a drink's own figures.
    private func load(_ drink: Ingredient) {
        presetID = Self.customID
        name = drink.name
        kind = drink.drink ?? .other
        amount = unit == .milliliters ? drink.grams.rounded() : (unit.value(fromMl: drink.grams) * 10).rounded() / 10
        per100 = drink.per100g
        abvPercent = (Alcohol.abvPercent(gramsPer100Ml: drink.per100g.alcoholG) * 10).rounded() / 10
        // For a drink, the hydration credit per 100 mL is its percentage.
        hydrationPercent = drink.per100g.hydrationMl
    }

    private func save() {
        editing = false
        let failures = SaveFailures()
        if let meal = DrinkLog.log(item, on: day, in: context, isSample: isSample, failures: failures) {
            onSaved(meal)
            dismiss()
        } else {
            saveError = failures.message
        }
    }
}

/// A labelled number field with its unit.
private struct NumberRow: View {
    let label: String
    @Binding var value: Double
    let unit: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: $value, format: .number.precision(.fractionLength(0...1)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .focused(focus)
                .frame(maxWidth: 110)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}
