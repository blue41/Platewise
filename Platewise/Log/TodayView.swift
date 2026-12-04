import PhotosUI
import SwiftData
import SwiftUI

struct TodayView: View {
    var openSettings: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Query(sort: \Meal.date, order: .reverse) private var meals: [Meal]
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0
    @AppStorage("proteinGoal") private var proteinGoal = 110.0
    @AppStorage(HealthSync.enabledKey) private var healthEnabled = false
    @AppStorage(HealthSync.addActiveKey) private var addActiveToGoal = true
    @AppStorage(WaterSettings.goalKey) private var waterGoalMl = WaterGoal.defaultMl
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"
    @State private var showDrinkSheet = false
    @State private var showCustomWater = false
    /// What the photo being taken or picked is for. Set at every entry point.
    @State private var capturePurpose = AnalysisPurpose.log
    @State private var menuSource: MenuSource?
    @State private var showMenuPicker = false
    @State private var menuPickerItem: PhotosPickerItem?
    @State private var customWater = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var activity = DayActivity()

    @State private var day = Calendar.current.startOfDay(for: .now)
    /// False once the user has stepped back to an earlier day.
    @State private var followsToday = true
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
                        totals: dayMeals.counted.reduce(.zero) { $0 + $1.totals },
                        calorieGoal: calorieGoal,
                        activeKcal: healthEnabled && addActiveToGoal ? activity.activeKcal : nil,
                        proteinGoal: proteinGoal
                    )
                }

                Section {
                    WaterCard(
                        totals: dayMeals.counted.reduce(.zero) { $0 + $1.totals },
                        goalMl: waterGoalMl,
                        unit: VolumeUnit.current(setting: unitSetting),
                        addWater: { DrinkLog.logWater(ml: $0, on: day, in: context) },
                        addCustom: {
                            customWater = ""
                            showCustomWater = true
                        },
                        addDrink: { showDrinkSheet = true }
                    )
                }

                if healthEnabled, !activity.isEmpty {
                    Section {
                        ActivityRows(activity: activity)
                    } header: {
                        Text("From Apple Health")
                    }
                }

                let drinks = dayMeals.filter(\.isDrink)
                if !drinks.isEmpty {
                    Section("Drinks") {
                        ForEach(drinks) { drink in
                            NavigationLink {
                                MealDetailView(meal: drink)
                            } label: {
                                DrinkRow(drink: drink, unit: VolumeUnit.current(setting: unitSetting))
                            }
                        }
                        .onDelete { offsets in delete(offsets.map { drinks[$0] }) }
                    }
                }

                let foods = dayMeals.filter { !$0.isDrink }
                Section {
                    if foods.isEmpty {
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
                        ForEach(foods) { meal in
                            NavigationLink {
                                MealDetailView(meal: meal)
                            } label: {
                                MealRow(meal: meal)
                            }
                        }
                        .onDelete { offsets in delete(offsets.map { foods[$0] }) }
                    }
                } header: {
                    Text("Meals")
                } footer: {
                    if dayMeals.contains(where: \.isSample) {
                        Text("Sample meals are not counted in the totals above or in Trends.")
                    }
                }
            }
            .navigationTitle(isToday ? "Today" : day.formatted(.dateTime.weekday(.wide).day().month()))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button { menuSource = .camera } label: { Label("Point at a Menu", systemImage: "camera.viewfinder") }
                        Button { showMenuPicker = true } label: { Label("Choose a Menu Photo", systemImage: "photo.on.rectangle") }
                        Button { menuSource = .demo } label: { Label("Try a Demo Menu", systemImage: "sparkles") }
                    } label: {
                        Label("Menu Lens", systemImage: "menucard")
                    }
                    .accessibilityIdentifier("menuLensButton")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { shiftDay(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous day")
                    Button { shiftDay(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(isToday)
                        .accessibilityLabel("Next day")
                }
            }
            .safeAreaInset(edge: .bottom) { addButton }
            .photosPicker(isPresented: $showMenuPicker, selection: $menuPickerItem, matching: .images)
            .onChange(of: menuPickerItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        menuSource = .photo(image)
                    }
                    menuPickerItem = nil
                }
            }
        }
        .fullScreenCover(item: $menuSource) { source in
            MenuLensView(source: source)
        }
        .onAppear { hasKey = APIKeyStore.hasKey }
        // Left on Today overnight, the screen must not keep showing (and logging to) yesterday.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { day = LogDate.shownDay(day, followsToday: followsToday) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            day = LogDate.shownDay(day, followsToday: followsToday)
        }
        .task(id: HealthReload(day: day, enabled: healthEnabled, active: scenePhase == .active, version: HealthSync.shared.accessVersion)) {
            activity = healthEnabled ? await HealthReader.activity(on: day) : DayActivity()
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: {
            // Present the analysis sheet only once the camera has fully gone.
            if let photo = capturedPhoto {
                capturedPhoto = nil
                draft = MealDraft(image: photo.image, geometry: photo.geometry, source: .camera, purpose: capturePurpose)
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
                    draft = MealDraft(image: image, geometry: nil, source: .library, purpose: capturePurpose)
                }
                pickerItem = nil
            }
        }
        .sheet(item: $draft) { draft in
            // Logged to the day on screen, which then stays on screen.
            AnalysisView(
                draft: draft,
                day: day,
                budgetKcal: HealthReader.budget(goal: calorieGoal, activeKcal: healthEnabled && addActiveToGoal ? activity.activeKcal : nil, addActive: true),
                loggedKcal: dayMeals.counted.reduce(0) { $0 + $1.totals.kcal }
            )
        }
        .sheet(isPresented: $showDrinkSheet) {
            DrinkLogView(day: day)
        }
        .alert("Add Water", isPresented: $showCustomWater) {
            TextField(VolumeUnit.current(setting: unitSetting).symbol, text: $customWater)
                .keyboardType(.decimalPad)
            Button("Add") {
                // Parsed with the phone's own decimal separator.
                let unit = VolumeUnit.current(setting: unitSetting)
                if let amount = try? Double(customWater, format: .number), amount > 0 {
                    DrinkLog.logWater(ml: min(unit.ml(from: amount), 5000), on: day, in: context)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("How much water, in \(VolumeUnit.current(setting: unitSetting).symbol)?")
        }
    }

    private var addButton: some View {
        HStack(spacing: 10) {
            checkButton
            logButton
        }
        .padding(.bottom, 10)
    }

    /// Photo check: facts and a verdict to help decide, with nothing logged.
    private var checkButton: some View {
        Menu {
            Button { start(.check) { showCamera = true } } label: { Label("Take Photo", systemImage: "camera") }
            Button { start(.check) { showPicker = true } } label: { Label("Choose from Library", systemImage: "photo.on.rectangle") }
            Button { draft = DemoMeal.checkDraft } label: { Label("Try a Demo Check", systemImage: "sparkles") }
        } label: {
            Label("Check Food", systemImage: "text.magnifyingglass")
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.accentColor.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        }
        .accessibilityIdentifier("checkFoodButton")
    }

    private func start(_ purpose: AnalysisPurpose, _ present: () -> Void) {
        capturePurpose = purpose
        present()
    }

    private var logButton: some View {
        Menu {
            Button { start(.log) { showCamera = true } } label: { Label("Take Photo", systemImage: "camera") }
            Button { start(.log) { showPicker = true } } label: { Label("Choose from Library", systemImage: "photo.on.rectangle") }
            Button { draft = DemoMeal.draft } label: { Label("Try a Demo Meal", systemImage: "sparkles") }
            Button { draft = DemoDrink.draft } label: { Label("Try a Demo Drink", systemImage: "cup.and.saucer") }
            Button { showDrinkSheet = true } label: { Label("Log a Drink", systemImage: "drop") }
        } label: {
            Label("Log a Meal", systemImage: "camera.fill")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.tint, in: Capsule())
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        }
        .accessibilityIdentifier("logMealButton")
    }

    private func delete(_ doomed: [Meal]) {
        let ids = doomed.map(\.id)
        doomed.forEach(context.delete)
        guard SaveFailures.shared.attempt("Deleting this entry", context.save) == nil else {
            context.rollback()
            return
        }
        ids.forEach { HealthSync.shared.remove(mealID: $0) }
    }

    private func shiftDay(_ offset: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: offset, to: day) else { return }
        day = min(next, Calendar.current.startOfDay(for: .now))
        followsToday = Calendar.current.isDateInToday(day)
    }
}

/// Everything that should make the Today screen read Health again.
private struct HealthReload: Equatable {
    let day: Date
    let enabled: Bool
    let active: Bool
    let version: Int
}

private struct ActivityRows: View {
    let activity: DayActivity

    var body: some View {
        if activity.activeKcal != nil || activity.restingKcal != nil {
            let active = activity.activeKcal ?? 0, resting = activity.restingKcal ?? 0
            LabeledContent {
                Text("\((active + resting).wholeText) kcal")
            } label: {
                Label("Burned", systemImage: "flame.fill")
                if activity.activeKcal != nil, activity.restingKcal != nil {
                    Text("Active \(active.wholeText) · Resting \(resting.wholeText)")
                } else {
                    Text(activity.activeKcal != nil ? "Active only" : "Resting only")
                }
            }
        }
        if let steps = activity.steps {
            LabeledContent { Text(steps.wholeText) } label: { Label("Steps", systemImage: "figure.walk") }
        }
        ForEach(activity.workouts) { workout in
            LabeledContent {
                Text(workout.kcal.map { "\($0.wholeText) kcal" } ?? "")
            } label: {
                Label(workout.name, systemImage: "figure.run")
                Text("\(workout.start.formatted(date: .omitted, time: .shortened)) · \(workout.minutes.wholeText) min")
            }
        }
        if let hours = activity.sleepHours {
            LabeledContent {
                Text("\(Int(hours)) h \(Int((hours - hours.rounded(.down)) * 60)) min")
            } label: {
                Label("Sleep last night", systemImage: "bed.double.fill")
            }
        }
        if let weight = activity.weight {
            LabeledContent {
                Text("\(weight.value.shortText) \(weight.unit)")
            } label: {
                Label("Weight", systemImage: "scalemass.fill")
                if let fat = activity.bodyFatPercent { Text("Body fat \(fat.shortText)%") }
            }
        }
    }
}

private struct DaySummary: View {
    let totals: Nutrients
    let calorieGoal: Double
    var activeKcal: Double?
    let proteinGoal: Double

    var body: some View {
        let budget = HealthReader.budget(goal: calorieGoal, activeKcal: activeKcal, addActive: true)
        let remaining = budget - totals.kcal
        VStack(spacing: 16) {
            HStack(spacing: 20) {
                ZStack {
                    Circle().stroke(Color(.tertiarySystemFill), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: min(1, totals.kcal / max(budget, 1)))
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
                    Text(budget > calorieGoal ? "Goal \(calorieGoal.wholeText) + \((budget - calorieGoal).wholeText) active" : "Goal \(calorieGoal.wholeText) kcal")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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

/// Water against the day's goal, quick ways to add more, and the day's
/// caffeine, sugar and alcohol.
private struct WaterCard: View {
    let totals: Nutrients
    let goalMl: Double
    let unit: VolumeUnit
    let addWater: (Double) -> Void
    let addCustom: () -> Void
    let addDrink: () -> Void

    var body: some View {
        let remaining = WaterGoal.remainingMl(hydrationMl: totals.hydrationMl, goalMl: goalMl)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("Water", systemImage: "drop.fill")
                    .font(.headline)
                    .foregroundStyle(MacroColor.water)
                Spacer()
                Text("\(unit.text(ml: totals.hydrationMl)) of \(unit.text(ml: goalMl))")
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("waterProgressText")
            }
            ProgressView(value: WaterGoal.progress(hydrationMl: totals.hydrationMl, goalMl: goalMl))
                .tint(MacroColor.water)
            Text(remaining > 0 ? "\(unit.text(ml: remaining)) to go" : "Goal reached")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(unit.quickAdds, id: \.self) { amount in
                    Button("+\(amount.wholeText) \(unit.symbol)") { addWater(unit.ml(from: amount)) }
                        .accessibilityIdentifier("addWater\(Int(amount))")
                }
                Button("Custom", action: addCustom)
                Button("Drink", action: addDrink)
                    .accessibilityIdentifier("logDrinkButton")
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .tint(MacroColor.water)
            Divider()
            HStack {
                MinorStat(label: "Caffeine", value: "\(totals.caffeineMg.wholeText) mg")
                Spacer()
                MinorStat(label: "Sugar", value: "\(totals.sugarG.wholeText) g")
                Spacer()
                MinorStat(label: "Alcohol", value: totals.standardDrinksText)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct DrinkRow: View {
    let drink: Meal
    let unit: VolumeUnit

    var body: some View {
        let items = drink.items
        let totals = items.reduce(Nutrients.zero) { $0 + $1.nutrients }
        HStack(spacing: 12) {
            Image(systemName: (items.first?.drink ?? .other).symbolName)
                .foregroundStyle(MacroColor.water)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(drink.dishName).font(.body.weight(.medium)).lineLimit(1)
                    if drink.isSample { Tag(text: "Sample", tint: .purple) }
                }
                Text(detail(totals))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Text(unit.text(ml: items.reduce(0) { $0 + $1.grams })).font(.subheadline.weight(.semibold))
        }
    }

    private func detail(_ totals: Nutrients) -> String {
        var parts = [drink.date.formatted(date: .omitted, time: .shortened)]
        if totals.kcal >= 0.5 { parts.append("\(totals.kcal.wholeText) kcal") }
        if totals.caffeineMg >= 0.5 { parts.append("\(totals.caffeineMg.wholeText) mg caffeine") }
        if totals.alcoholG > 0 { parts.append("\(totals.alcoholG.shortText) g alcohol") }
        // Non-breaking spaces keep each figure with its unit when the line wraps.
        return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " · ")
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
                HStack(spacing: 6) {
                    Text(meal.dishName).font(.body.weight(.medium)).lineLimit(1)
                    if meal.isSample { Tag(text: "Sample", tint: .purple) }
                }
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
