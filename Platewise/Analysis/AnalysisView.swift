import SwiftData
import SwiftUI

/// Shows the photo while it is analysed, by Claude or on the phone, then lets
/// the user correct the ingredient list before saving it to the log.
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
    /// Set by "Try with Claude": the next analysis uses that engine whatever Settings says.
    @State private var forcedEngine: AnalysisEngine?
    /// The engine the last analysis was asked of, for when it fails and has no result to carry it.
    @State private var askedEngine: AnalysisEngine?
    /// Why a "Try with Claude" attempt failed. The on-device result stays on screen.
    @State private var claudeFailure: String?
    @State private var hasKey = APIKeyStore.hasKey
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
                        if let engine = analysis.engine { EngineBadge(engine: engine) }
                    }
                    fallbackSection
                    refineSection(title: analysis.engine == .onDevice ? "Say what it is" : "Tell Claude what it is")
                case let .failed(message, needsKey):
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        if needsKey {
                            Button("Add API Key") { showSettings = true }
                        }
                        Button("Try Again") { attempt += 1 }
                    }
                    fallbackSection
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
            .sheet(isPresented: $showSettings, onDismiss: {
                hasKey = APIKeyStore.hasKey
                // A Claude analysis that failed for want of a key runs again once there is one.
                // An on-device result is left alone: Claude is only tried when its button is tapped.
                if case .failed(_, needsKey: true) = phase, hasKey { attempt += 1 }
            }) {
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
            // One row when the tags fit, stacked at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { resultTags }
                VStack(alignment: .leading, spacing: 6) { resultTags }
            }
            if !Calendar.current.isDateInToday(day) {
                LabeledContent("Logging to", value: day.formatted(.dateTime.weekday(.wide).day().month()))
                    .font(.subheadline)
            }
        }

        fallbackSection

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

    @ViewBuilder private var resultTags: some View {
        Tag(text: analysis.confidence.label, tint: analysis.confidence.tint)
        if let engine = analysis.engine { EngineBadge(engine: engine) }
        if draft.geometry != nil { Tag(text: "LiDAR sized", tint: .green) }
        if draft.source.isDemo || AnalyzerFactory.forceDemo { Tag(text: "Sample data", tint: .purple) }
    }

    /// Whether to offer Claude for what is on screen: only under an on-device
    /// result that failed, found nothing, or was not confident.
    private var fallback: ClaudeFallback? {
        switch phase {
        case .analyzing: return nil
        case .ready: return ClaudeFallback.offer(engine: analysis.engine, found: true, confidence: analysis.confidence)
        case .notFood: return ClaudeFallback.offer(engine: analysis.engine, found: false)
        case let .failed(message, _): return ClaudeFallback.offer(engine: askedEngine, failure: message)
        }
    }

    /// A sample has no key to check, so `-sampleHasClaudeKey YES` stands in for one.
    private var canTryClaude: Bool {
        hasKey || (draft.source.isDemo && UserDefaults.standard.bool(forKey: "sampleHasClaudeKey"))
    }

    /// "Try with Claude", offered and never taken for the user: a bordered
    /// button under the result. Tapping it is the only thing that sends this
    /// photo to Claude.
    @ViewBuilder private var fallbackSection: some View {
        if let fallback {
            Section {
                if case .failed = fallback {} else {
                    Label(fallback.message, systemImage: "questionmark.circle")
                        .font(.subheadline)
                        .accessibilityIdentifier("fallbackMessage")
                }
                if let claudeFailure {
                    Label("Claude couldn't do it either. \(claudeFailure)", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button(ClaudeFallback.buttonTitle(hasKey: canTryClaude)) {
                    if canTryClaude {
                        claudeFailure = nil
                        forcedEngine = .claude
                        attempt += 1
                    } else {
                        showSettings = true
                    }
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityHint(canTryClaude ? "Sends this photo to Claude for a second opinion" : "Opens Settings to add a key. Your photo and this result are kept")
                .accessibilityIdentifier("tryWithClaudeButton")
            } footer: {
                Text(canTryClaude ? "This sends the photo to Anthropic. Nothing is sent unless you tap." : "Your photo and this result stay here while you add a key.")
            }
        }
    }

    private func analyse() async {
        // Trying Claude after an on-device result: what is on screen comes back if Claude fails.
        let before = phase
        let secondOpinion = forcedEngine == .claude && before != .analyzing
        let asked = AnalysisRouter().engine(for: draft, forcing: forcedEngine)
        phase = .analyzing
        do {
            let result = try await AnalyzerFactory.make(for: draft, forcing: forcedEngine)
                .analyze(image: draft.image, geometry: draft.geometry, note: note, purpose: draft.purpose)
            askedEngine = asked
            claudeFailure = nil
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
        } catch where secondOpinion && askedEngine == .onDevice {
            // Nothing is lost: the on-device result is shown again, with why Claude failed.
            claudeFailure = error.localizedDescription
            forcedEngine = nil
            phase = before
        } catch {
            askedEngine = asked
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
