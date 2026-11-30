import SwiftData
import SwiftUI

/// A logged meal. Weights stay editable so a portion can be corrected later.
struct MealDetailView: View {
    @Bindable var meal: Meal

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var items: [Ingredient] = []
    @State private var showHeightMap = false
    @State private var confirmDelete = false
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
                    if meal.geometry != nil { Tag(text: "LiDAR sized", tint: .green) }
                }
                LabeledContent("Logged", value: meal.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
            }

            Section {
                TotalsCard(totals: items.reduce(.zero) { $0 + $1.nutrients }, grams: items.reduce(0) { $0 + $1.grams })
            }

            Section("Ingredients (\(items.count))") {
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
                Button("Delete Meal", role: .destructive) { confirmDelete = true }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Meal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedItem = nil }
            }
        }
        .onAppear { items = meal.items }
        .onChange(of: items) { _, updated in
            guard updated != meal.items else { return }
            meal.items = updated
            // Autosave can lag by seconds; an edit must survive the app being closed right away.
            try? context.save()
        }
        .onDisappear { try? context.save() }
        .confirmationDialog("Delete this meal from your log?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Meal", role: .destructive) {
                context.delete(meal)
                try? context.save()
                dismiss()
            }
        }
    }
}
