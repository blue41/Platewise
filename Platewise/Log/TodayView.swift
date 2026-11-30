import PhotosUI
import SwiftData
import SwiftUI

struct TodayView: View {
    var openSettings: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Query(sort: \Meal.date, order: .reverse) private var meals: [Meal]
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0
    @AppStorage("proteinGoal") private var proteinGoal = 110.0

    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var draft: MealDraft?
    @State private var showCamera = false
    @State private var capturedPhoto: CapturedPhoto?
    @State private var showPicker = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var hasKey = APIKeyStore.hasKey

    private var dayMeals: [Meal] {
        meals.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        NavigationStack {
            List {
                if !hasKey && !AnalyzerFactory.forceDemo {
                    Section {
                        Button(action: openSettings) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Add your Claude API key").font(.subheadline.weight(.semibold))
                                    Text("Needed to analyse your own photos. You can try the demo meal without one.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "key.fill")
                            }
                        }
                        .tint(.primary)
                    }
                }

                Section {
                    DaySummary(
                        totals: dayMeals.reduce(.zero) { $0 + $1.totals },
                        calorieGoal: calorieGoal,
                        proteinGoal: proteinGoal
                    )
                }

                Section {
                    if dayMeals.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "camera.viewfinder").font(.largeTitle).foregroundStyle(.tint)
                            Text(isToday ? "No meals logged yet" : "Nothing logged this day").font(.headline)
                            Text("Photograph a meal and Claude will list its ingredients and estimate the nutrition.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        ForEach(dayMeals) { meal in
                            NavigationLink {
                                MealDetailView(meal: meal)
                            } label: {
                                MealRow(meal: meal)
                            }
                        }
                        .onDelete { offsets in
                            let doomed = offsets.map { dayMeals[$0] }
                            doomed.forEach(context.delete)
                            try? context.save()
                        }
                    }
                } header: {
                    Text("Meals")
                }
            }
            .navigationTitle(isToday ? "Today" : day.formatted(.dateTime.weekday(.wide).day().month()))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { shiftDay(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous day")
                    Button { shiftDay(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(isToday)
                        .accessibilityLabel("Next day")
                }
            }
            .safeAreaInset(edge: .bottom) { addButton }
        }
        .onAppear { hasKey = APIKeyStore.hasKey }
        .fullScreenCover(isPresented: $showCamera, onDismiss: {
            // Present the analysis sheet only once the camera has fully gone.
            if let photo = capturedPhoto {
                capturedPhoto = nil
                draft = MealDraft(image: photo.image, geometry: photo.geometry, source: .camera)
            }
        }) {
            CaptureView { photo in
                capturedPhoto = photo
                showCamera = false
            }
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    draft = MealDraft(image: image, geometry: nil, source: .library)
                }
                pickerItem = nil
            }
        }
        .sheet(item: $draft) { draft in
            AnalysisView(draft: draft) {
                day = Calendar.current.startOfDay(for: .now)
            }
        }
    }

    private var addButton: some View {
        Menu {
            Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
            Button { showPicker = true } label: { Label("Choose from Library", systemImage: "photo.on.rectangle") }
            Button { draft = DemoMeal.draft } label: { Label("Try a Demo Meal", systemImage: "sparkles") }
        } label: {
            Label("Log a Meal", systemImage: "camera.fill")
                .font(.headline)
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .background(.tint, in: Capsule())
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        }
        .padding(.bottom, 10)
        .accessibilityIdentifier("logMealButton")
    }

    private func shiftDay(_ offset: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: offset, to: day) else { return }
        day = min(next, Calendar.current.startOfDay(for: .now))
    }
}

private struct DaySummary: View {
    let totals: Nutrients
    let calorieGoal: Double
    let proteinGoal: Double

    var body: some View {
        let remaining = calorieGoal - totals.kcal
        VStack(spacing: 16) {
            HStack(spacing: 20) {
                ZStack {
                    Circle().stroke(Color(.tertiarySystemFill), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: min(1, totals.kcal / max(calorieGoal, 1)))
                        .stroke(remaining < 0 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(totals.kcal.wholeText).font(.system(.title2, design: .rounded).bold())
                        Text("kcal").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 112, height: 112)

                VStack(alignment: .leading, spacing: 6) {
                    Text(remaining >= 0 ? "\(remaining.wholeText) kcal left" : "\((-remaining).wholeText) kcal over")
                        .font(.headline)
                    Text("Goal \(calorieGoal.wholeText) kcal").font(.subheadline).foregroundStyle(.secondary)
                    ProgressView(value: min(totals.proteinG, proteinGoal), total: max(proteinGoal, 1))
                        .tint(MacroColor.protein)
                    Text("Protein \(totals.proteinG.wholeText) of \(proteinGoal.wholeText) g")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                MacroStat(label: "Protein", grams: totals.proteinG, color: MacroColor.protein)
                Spacer()
                MacroStat(label: "Carbs", grams: totals.carbsG, color: MacroColor.carbs)
                Spacer()
                MacroStat(label: "Fat", grams: totals.fatG, color: MacroColor.fat)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct MealRow: View {
    let meal: Meal

    var body: some View {
        let totals = meal.totals
        HStack(spacing: 12) {
            Group {
                if let data = meal.photo, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color(.tertiarySystemFill).overlay(Image(systemName: "fork.knife").foregroundStyle(.secondary))
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text(meal.dishName).font(.body.weight(.medium)).lineLimit(1)
                Text("\(meal.date.formatted(date: .omitted, time: .shortened)) · P \(totals.proteinG.wholeText) · C \(totals.carbsG.wholeText) · F \(totals.fatG.wholeText) g")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(totals.kcal.wholeText).font(.headline)
                Text("kcal").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
