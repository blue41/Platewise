import SwiftData
import SwiftUI

/// Shows the photo while Claude analyses it, then lets the user correct the
/// ingredient list before saving it to the log.
struct AnalysisView: View {
    let draft: MealDraft
    /// The day on screen when Log a Meal was tapped; the meal is logged to it.
    var day: Date = .now
    /// The day's calorie budget and what is already logged, for a food check.
    var budgetKcal: Double?
    var loggedKcal: Double = 0
    var onSaved: () -> Void = {}

    /// A food check shows a verdict and logs nothing unless asked.
    private var isCheck: Bool { draft.purpose == .check }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    private enum Phase: Equatable {
        case analyzing
        case ready
        case notFood(String)
        case failed(message: String, needsKey: Bool)
    }

    @State private var phase = Phase.analyzing
    @State private var analysis = MealAnalysis(dishName: "", summary: "", confidence: .medium, portionNotes: "", items: [])
    @State private var note = ""
    @State private var attempt = 0
    @State private var showHeightMap = false
    @State private var showSettings = false
    /// The ingredients as the last analysis returned them, to tell which weights were edited.
    @State private var baseline: [Ingredient] = []
    @State private var keptEdits = 0
    @State private var lostEdits: [Ingredient] = []
    @State private var saveError: String?
    /// The ingredients the verdict was given for; it goes stale when they change.
    @State private var assessedItems: [Ingredient] = []
    @FocusState private var focusedItem: UUID?
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    photo
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.black)
                }
                switch phase {
                case .analyzing:
                    Section {
                        HStack(spacing: 12) {
                            ProgressView().id(attempt)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isCheck ? "Checking this food…" : "Analysing your meal…").font(.headline)
                                Text(draft.geometry == nil ? "Identifying ingredients and sizing portions from the photo." : "Identifying ingredients and sizing portions with LiDAR measurements.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                case .ready:
                    readySections
                case let .notFood(summary):
                    Section {
                        Label("That doesn't look like food", systemImage: "questionmark.circle").font(.headline)
                        if !summary.isEmpty { Text(summary).foregroundStyle(.secondary) }
                    }
                    refineSection(title: "Tell Claude what it is")
                case let .failed(message, needsKey):
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        if needsKey {
                            Button("Add API Key") { showSettings = true }
                        }
                        Button("Try Again") { attempt += 1 }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isCheck ? "Food Check" : draft.source == .demoDrink ? "Demo Drink" : draft.source == .demo ? "Demo Meal" : analysis.isDrinkOnly ? "New Drink" : "New Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isCheck ? "Done" : "Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCheck ? "Log It" : "Save", action: save)
                        .disabled(phase != .ready || analysis.items.isEmpty)
                }
            }
            .keyboardDoneBar(isActive: focusedItem != nil || noteFocused) {
                focusedItem = nil
                noteFocused = false
            }
            .task(id: attempt) { await analyse() }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .sheet(isPresented: $showSettings, onDismiss: { if APIKeyStore.hasKey { attempt += 1 } }) {
                NavigationStack {
                    SettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } }
                        }
                }
            }
        }
        .interactiveDismissDisabled(phase == .ready && !isCheck)
    }

    private var photo: some View {
        Image(uiImage: draft.image)
            .resizable()
            .scaledToFit()
            .overlay {
                if showHeightMap, let geometry = draft.geometry {
                    HeightMapOverlay(geometry: geometry)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 400)
            .accessibilityLabel("Meal photo")
    }

    @ViewBuilder
    private var readySections: some View {
        Section {
            TextField("Meal name", text: $analysis.dishName)
                .font(.title3.weight(.semibold))
            if !analysis.summary.isEmpty {
                Text(analysis.summary).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Tag(text: analysis.confidence.label, tint: analysis.confidence.tint)
                if draft.geometry != nil { Tag(text: "LiDAR sized", tint: .green) }
                if draft.source.isDemo || AnalyzerFactory.forceDemo { Tag(text: "Sample data", tint: .purple) }
            }
            if !Calendar.current.isDateInToday(day) {
                LabeledContent("Logging to", value: day.formatted(.dateTime.weekday(.wide).day().month()))
                    .font(.subheadline)
            }
        }

        if isCheck {
            if let assessment = analysis.assessment {
                Section {
                    VerdictCard(assessment: assessment)
                    if analysis.items != assessedItems {
                        Label("You changed the amounts, so this verdict may no longer fit.", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Button("Check Again") { attempt += 1 }
                    }
                } footer: {
                    Text("A general guide from a photo. It doesn't know your health or goals and is not medical advice.")
                }
            } else {
                Section {
                    Label("No verdict came back for this one. The nutrition facts below still apply.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }

        Section {
            TotalsCard(totals: analysis.totals, grams: analysis.isDrinkOnly ? nil : analysis.totalGrams)
        } header: {
            if isCheck { Text("Nutrition facts") }
        }

        if isCheck, let budgetKcal {
            Section {
                DayFitRows(fit: DayFit(kcal: analysis.totals.kcal, budgetKcal: budgetKcal, loggedKcal: loggedKcal))
            } header: {
                Text("Against your day")
            } footer: {
                Text("Worked out on this iPhone from your goal and today's log. Nothing is logged unless you tap Log It.")
            }
        }

        if isCheck, let suggestions = analysis.assessment?.suggestions, !suggestions.isEmpty {
            Section("Suggestions") {
                ForEach(suggestions, id: \.self) { suggestion in
                    PointRow(text: suggestion, symbol: "lightbulb.fill", tint: .yellow)
                }
            }
        }

        if analysis.items.contains(where: { $0.drink != nil }) {
            Section("Drink") {
                DrinkFacts(items: analysis.items)
            }
        }

        if analysis.totals.hasDetail {
            Section {
                MoreNutrients(totals: analysis.totals)
            } footer: {
                Text("These come from typical values for each ingredient and are rougher than the calories and macros.")
            }
        }

        Section {
            ForEach(lostEdits) { lost in
                Label("Your \(lost.grams.wholeText) g for \(lost.name) wasn't kept: the new analysis doesn't list it.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            ForEach($analysis.items) { $item in
                IngredientRow(item: $item, focus: $focusedItem)
            }
            .onDelete { analysis.items.remove(atOffsets: $0) }
        } header: {
            Text("Ingredients (\(analysis.items.count))")
        } footer: {
            if keptEdits > 0 {
                Text("Kept the \(keptEdits == 1 ? "weight" : "\(keptEdits) weights") you entered before re-analysing. Change a weight to correct a portion; swipe to remove an ingredient.")
            } else {
                Text("Change a weight to correct a portion; swipe to remove an ingredient. \"Assumed\" items can't be seen in the photo but are likely part of the dish.")
            }
        }

        Section("How portions were sized") {
            if !analysis.portionNotes.isEmpty {
                Text(analysis.portionNotes).font(.subheadline)
            }
            if let geometry = draft.geometry {
                DepthSummary(geometry: geometry)
                Toggle("Show height map on photo", isOn: $showHeightMap.animation())
            } else {
                Label("No LiDAR depth for this photo, so sizes come from visual cues only.", systemImage: "cube.transparent")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        refineSection(title: "Not quite right?")

        Section {
            EmptyView()
        } footer: {
            Text("Nutrition figures are estimates made from a photo, not measurements.")
        }
    }

    private func refineSection(title: String) -> some View {
        Section {
            TextField("e.g. \"it's brown rice and I fried it in butter\"", text: $note, axis: .vertical)
                .lineLimit(1...4)
                .focused($noteFocused)
            Button("Re-analyse with This Note") {
                noteFocused = false
                attempt += 1
            }
            .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text(title)
        }
    }

    private func analyse() async {
        phase = .analyzing
        do {
            let result = try await AnalyzerFactory.make(for: draft)
                .analyze(image: draft.image, geometry: draft.geometry, note: note, purpose: draft.purpose)
            // Weights the user typed survive a re-analysis; the rest is replaced.
            let carried = WeightCarryOver(fresh: result.items, shown: analysis.items, original: baseline)
            baseline = result.items
            analysis = result
            analysis.items = carried.items
            keptEdits = carried.kept
            lostEdits = carried.dropped
            assessedItems = analysis.items
            phase = result.isFood ? .ready : .notFood(result.summary)
        } catch is CancellationError {
            return
        } catch {
            let needsKey: Bool
            if case ClaudeError.missingAPIKey = error {
                needsKey = true
            } else if case ClaudeError.api(401, _, _, _) = error {
                needsKey = true
            } else {
                needsKey = false
            }
            phase = .failed(message: error.localizedDescription, needsKey: needsKey)
        }
    }

    private func save() {
        var result = analysis
        result.items.removeAll { $0.grams <= 0 }
        if result.dishName.trimmingCharacters(in: .whitespaces).isEmpty { result.dishName = "Meal" }
        let stored = draft.image.jpegData(maxLongEdge: 1280, quality: 0.75)
        let isSample = draft.source.isDemo || AnalyzerFactory.forceDemo
        let meal = Meal(date: LogDate.forMeal(loggedOn: day), analysis: result, photo: stored, geometry: draft.geometry, isSample: isSample, isDrink: result.isDrinkOnly)
        context.insert(meal)
        if let failure = SaveFailures.shared.attempt("Saving this meal", show: false, context.save) {
            // Stay on this screen so Save can be tried again without logging the meal twice.
            context.delete(meal)
            saveError = failure
            return
        }
        HealthSync.shared.upsert(meal)
        onSaved()
        dismiss()
    }
}
