import SwiftData
import SwiftUI

/// Shows the photo while Claude analyses it, then lets the user correct the
/// ingredient list before saving it to the log.
struct AnalysisView: View {
    let draft: MealDraft
    var onSaved: () -> Void = {}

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
                                Text("Analysing your meal…").font(.headline)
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
            .navigationTitle(draft.source == .demo ? "Demo Meal" : "New Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(phase != .ready || analysis.items.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedItem = nil
                        noteFocused = false
                    }
                }
            }
            .task(id: attempt) { await analyse() }
            .sheet(isPresented: $showSettings, onDismiss: { if APIKeyStore.hasKey { attempt += 1 } }) {
                NavigationStack {
                    SettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } }
                        }
                }
            }
        }
        .interactiveDismissDisabled(phase == .ready)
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
                if draft.source == .demo || AnalyzerFactory.forceDemo { Tag(text: "Sample data", tint: .purple) }
            }
        }

        Section {
            TotalsCard(totals: analysis.totals, grams: analysis.totalGrams)
        }

        if analysis.totals.hasDetail {
            Section {
                MoreNutrients(totals: analysis.totals)
            } footer: {
                Text("These come from typical values for each ingredient and are rougher than the calories and macros.")
            }
        }

        Section {
            ForEach($analysis.items) { $item in
                IngredientRow(item: $item, focus: $focusedItem)
            }
            .onDelete { analysis.items.remove(atOffsets: $0) }
        } header: {
            Text("Ingredients (\(analysis.items.count))")
        } footer: {
            Text("Change a weight to correct a portion; swipe to remove an ingredient. \"Assumed\" items can't be seen in the photo but are likely part of the dish.")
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
                .analyze(image: draft.image, geometry: draft.geometry, note: note)
            analysis = result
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
        let isSample = draft.source == .demo || AnalyzerFactory.forceDemo
        let meal = Meal(analysis: result, photo: stored, geometry: draft.geometry, isSample: isSample)
        context.insert(meal)
        try? context.save()
        HealthSync.shared.upsert(meal)
        onSaved()
        dismiss()
    }
}
