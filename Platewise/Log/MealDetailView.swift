import Charts
import SwiftData
import SwiftUI

/// A logged meal. Weights stay editable so a portion can be corrected later.
struct MealDetailView: View {
    @Bindable var meal: Meal

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [Ingredient] = []
    @State private var showHeightMap = false
    @State private var confirmDelete = false
    @State private var deleted = false
    @State private var healthRecord: HealthMealRecord?
    @State private var glucose: HealthSeries?
    @FocusState private var focusedItem: UUID?

    var body: some View {
        List {
            if let data = meal.photo, let image = UIImage(data: data) {
                Section {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            if showHeightMap, let geometry = meal.geometry {
                                HeightMapOverlay(geometry: geometry)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: 400)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.black)
                }
            }

            Section {
                TextField("Meal name", text: $meal.dishName).font(.title3.weight(.semibold))
                if !meal.summary.isEmpty {
                    Text(meal.summary).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Tag(text: meal.confidence.label, tint: meal.confidence.tint)
                    if let engine = meal.engine { EngineBadge(engine: engine) }
                    if meal.geometry != nil { Tag(text: "LiDAR sized", tint: .green) }
                    if meal.isSample { Tag(text: "Sample data", tint: .purple) }
                }
                LabeledContent("Logged", value: meal.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
            }

            let totals = items.reduce(Nutrients.zero) { $0 + $1.nutrients }
            Section {
                TotalsCard(totals: totals, grams: meal.isDrink ? nil : items.reduce(0) { $0 + $1.grams })
            }

            if items.contains(where: { $0.drink != nil }) {
                Section("Drink") {
                    DrinkFacts(items: items)
                }
            }

            if totals.hasDetail {
                Section {
                    MoreNutrients(totals: totals)
                } footer: {
                    Text("These come from typical values for each ingredient and are rougher than the calories and macros.")
                }
            }

            if let glucose {
                Section {
                    GlucoseChart(series: glucose, mealTime: meal.date)
                } header: {
                    Text("Blood glucose around this meal")
                } footer: {
                    Text("From Apple Health, half an hour before to three hours after. Shown for your own reference; it is not sent anywhere.")
                }
            }

            Section(meal.isDrink ? "Amount" : "Ingredients (\(items.count))") {
                ForEach($items) { $item in
                    IngredientRow(item: $item, focus: $focusedItem)
                }
                .onDelete { items.remove(atOffsets: $0) }
            }

            if !meal.portionNotes.isEmpty || meal.geometry != nil {
                Section("How portions were sized") {
                    if !meal.portionNotes.isEmpty { Text(meal.portionNotes).font(.subheadline) }
                    if let geometry = meal.geometry {
                        DepthSummary(geometry: geometry)
                        Toggle("Show height map on photo", isOn: $showHeightMap.animation())
                    }
                }
            }

            Section {
                Button(meal.isDrink ? "Delete Drink" : "Delete Meal", role: .destructive) { confirmDelete = true }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(meal.isDrink ? "Drink" : "Meal")
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDoneBar(isActive: focusedItem != nil) { focusedItem = nil }
        .onAppear {
            items = meal.items
            healthRecord = meal.healthRecord
        }
        .onChange(of: items) { _, updated in
            guard updated != meal.items else { return }
            meal.items = updated
            // Autosave can lag by seconds; an edit must survive the app being closed right away.
            SaveFailures.shared.attempt("Saving your change", context.save)
        }
        .task(id: HealthSync.shared.accessVersion) {
            glucose = HealthSync.shared.isEnabled ? await HealthReader.glucose(around: meal.date) : nil
        }
        .onDisappear(perform: saveChanges)
        // The app can be closed from this screen without it ever disappearing.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { saveChanges() }
        }
        .confirmationDialog(meal.isDrink ? "Delete this drink from your log?" : "Delete this meal from your log?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(meal.isDrink ? "Delete Drink" : "Delete Meal", role: .destructive) {
                let id = meal.id
                let action = meal.isDrink ? "Deleting this drink" : "Deleting this meal"
                context.delete(meal)
                guard SaveFailures.shared.attempt(action, context.save) == nil else {
                    // Still in the log, so it stays on screen and in Apple Health.
                    context.rollback()
                    return
                }
                deleted = true
                HealthSync.shared.remove(mealID: id)
                dismiss()
            }
        }
    }

    private func saveChanges() {
        guard !deleted else { return }
        // Apple Health only gets what the log really holds.
        guard SaveFailures.shared.attempt("Saving your changes to this meal", context.save) == nil else { return }
        // Apple Health is written once per change to what it stores, not per keystroke.
        if meal.healthRecord != healthRecord {
            healthRecord = meal.healthRecord
            HealthSync.shared.upsert(meal)
        }
    }
}

/// Glucose readings with the meal time marked.
struct GlucoseChart: View {
    let series: HealthSeries
    let mealTime: Date

    var body: some View {
        let peak = series.points.map(\.value).max() ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(series.points) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Glucose", point.value))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Time", point.date), y: .value("Glucose", point.value))
                        .symbolSize(18)
                }
                RuleMark(x: .value("Meal", mealTime))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) {
                        Text("Meal").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 160)
            Text("Peak \(peak.shortText) \(series.unit)").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Blood glucose around this meal, peak \(peak.shortText) \(series.unit)")
    }
}
