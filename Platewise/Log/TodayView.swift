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
    @State private var showCustomWater = false
    /// Observed so the key banner and wording follow the toggle as soon as it changes.
    @AppStorage(EngineChoice.settingKey) private var useOnDevice = false
    /// True while the camera or the library is open for a drink, not a meal. Set at every entry point.
    @State private var captureForDrink = false
    /// Set when the camera's library button was tapped; the picker opens once the camera has gone.
    @State private var openLibraryAfterCamera = false
    @State private var drinkPhoto: DrinkPhotoDraft?
    @State private var retakeDrink = false
    /// The drink just logged, shown with Undo.
    @State private var loggedDrink: LoggedDrinkNotice?
    /// What the photo being taken or picked is for. Set at every entry point.
    @State private var capturePurpose = AnalysisPurpose.log
    @State private var menuSource: MenuSource?
    @State private var showMenuPicker = false
    @State private var menuPickerItem: PhotosPickerItem?
    @State private var customWater = ""
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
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

    /// True while photos are analysed on the phone, so no Claude key is needed.
    private var onDeviceActive: Bool {
        // `useOnDevice` is read so the view updates when the toggle changes.
        _ = useOnDevice
        return EngineSettings.engine() == .onDevice
    }

    var body: some View {
        // Read here, not only inside the camera cover's closure, so the cover is
        // always built for what is being photographed now.
        let forDrink = captureForDrink
        NavigationStack {
            ScrollViewReader { scroller in
            List {
                // Not needed while photos are analysed on the phone.
                if !hasKey && !AnalyzerFactory.forceDemo && !onDeviceActive {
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
                        recents: DrinkLog.recents(in: meals, unit: VolumeUnit.current(setting: unitSetting)),
                        addWater: { announce(DrinkLog.logWater(ml: $0, on: day, in: context)) },
                        addCustom: {
                            customWater = ""
                            showCustomWater = true
                        },
                        takePhoto: startDrinkPhoto,
                        logAgain: { announce(DrinkLog.log(RecentDrinks.again($0), on: day, in: context)) }
                    )
                }
                .id(Self.waterCardID)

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
                            Text(onDeviceActive
                                 ? "Photograph a meal to list its ingredients and estimate the nutrition, on this iPhone."
                                 : "Photograph a meal and Claude will list its ingredients and estimate the nutrition.")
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
            // The floating buttons, with the Undo bar above them when a drink was just
            // logged. Both are part of the bottom inset, so the list always has room to
            // scroll its last rows clear of them, however tall they grow at large text sizes.
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let notice = loggedDrink {
                        UndoBar(text: notice.text) { undo(notice) }
                            .transition(.opacity)
                            .task(id: notice.id) {
                                try? await Task.sleep(for: .seconds(Self.undoSeconds))
                                if !Task.isCancelled, loggedDrink?.id == notice.id {
                                    withAnimation { loggedDrink = nil }
                                }
                            }
                    }
                    addButton
                }
            }
            // A drink was logged: bring the water card up clear of the bar and the
            // floating buttons, so its new total, Photo and the recent drinks stay in view.
            .onChange(of: loggedDrink?.id) { _, id in
                guard id != nil else { return }
                // At accessibility sizes the card is taller than the space left, so its top is what shows.
                withAnimation { scroller.scrollTo(Self.waterCardID, anchor: typeSize.isAccessibilitySize ? .top : .center) }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: loggedDrink?.id) { _, new in new != nil }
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
        }
        .fullScreenCover(item: $menuSource) { source in
            MenuLensView(source: source)
        }
        .onAppear {
            hasKey = APIKeyStore.hasKey
            // `-sampleDrinkConfirm` opens the drink confirm screen on a sample, once per launch.
            if let scenario = SampleDrink.launchScenario, !Self.didOpenSampleDrink {
                Self.didOpenSampleDrink = true
                drinkPhoto = SampleDrink.draft(scenario)
            } else if let scenario = SampleOnDeviceModel.launchScenario, !Self.didOpenSampleDrink {
                // `-sampleOnDeviceResult` opens a canned on-device result, once per launch.
                Self.didOpenSampleDrink = true
                captureForDrink = false
                draft = MealDraft(image: DemoMeal.image, geometry: nil, source: .onDeviceSample(scenario))
            } else if let kind = LaunchFlags.string("realOnDevicePhoto"), !Self.didOpenSampleDrink {
                // `-realOnDevicePhoto meal` (or `check`, `drink`) runs a drawn photo through the engine
                // chosen in Settings, with no camera. What it saves is marked Sample. Debug builds only.
                Self.didOpenSampleDrink = true
                captureForDrink = kind == "drink"
                if kind == "drink" {
                    drinkPhoto = DrinkPhotoDraft(image: DemoDrink.image, geometry: nil, source: .debugPhoto)
                } else {
                    draft = MealDraft(image: DemoMeal.image, geometry: nil, source: .debugPhoto, purpose: kind == "check" ? .check : .log)
                }
            }
        }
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
                if captureForDrink {
                    drinkPhoto = DrinkPhotoDraft(image: photo.image, geometry: photo.geometry, source: .camera)
                } else {
                    draft = MealDraft(image: photo.image, geometry: photo.geometry, source: .camera, purpose: capturePurpose)
                }
            } else if openLibraryAfterCamera {
                showPicker = true
            }
            openLibraryAfterCamera = false
        }) {
            CaptureView(
                subject: forDrink ? .drink : .meal,
                onPickLibrary: forDrink ? {
                    openLibraryAfterCamera = true
                    showCamera = false
                } : nil
            ) { photo in
                capturedPhoto = photo
                showCamera = false
            }
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    if captureForDrink {
                        drinkPhoto = DrinkPhotoDraft(image: image, geometry: nil, source: .library)
                    } else {
                        draft = MealDraft(image: image, geometry: nil, source: .library, purpose: capturePurpose)
                    }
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
        .sheet(item: $drinkPhoto, onDismiss: {
            // Reopen the camera only once the confirm sheet has fully gone.
            if retakeDrink {
                retakeDrink = false
                startDrinkPhoto()
            }
        }) { photo in
            // Logged to the day on screen, which then stays on screen.
            DrinkPhotoView(draft: photo, day: day, onLogged: { announce($0) }, onRetake: { retakeDrink = true })
        }
        .alert("Add Water", isPresented: $showCustomWater) {
            TextField(VolumeUnit.current(setting: unitSetting).symbol, text: $customWater)
                .keyboardType(.decimalPad)
            Button("Add") {
                // Parsed with the phone's own decimal separator.
                let unit = VolumeUnit.current(setting: unitSetting)
                if let amount = try? Double(customWater, format: .number), amount > 0 {
                    announce(DrinkLog.logWater(ml: min(unit.ml(from: amount), 5000), on: day, in: context))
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
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    /// Photo check: facts and a verdict to help decide, with nothing logged.
    private var checkButton: some View {
        Menu {
            Button { start(.check) { showCamera = true } } label: { Label("Take Photo", systemImage: "camera") }
            Button { start(.check) { showPicker = true } } label: { Label("Choose from Library", systemImage: "photo.on.rectangle") }
            Button {
                captureForDrink = false
                draft = DemoMeal.checkDraft
            } label: { Label("Try a Demo Check", systemImage: "sparkles") }
        } label: {
            Label("Check Food", systemImage: "text.magnifyingglass")
                .floatingButtonText()
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.accentColor.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        }
        .accessibilityIdentifier("checkFoodButton")
    }

    private func start(_ purpose: AnalysisPurpose, _ present: () -> Void) {
        capturePurpose = purpose
        captureForDrink = false
        present()
    }

    /// The water card's Photo button: straight to the camera, for a drink.
    private func startDrinkPhoto() {
        captureForDrink = true
        showCamera = true
    }

    /// Says what was just logged and offers to take it back.
    private func announce(_ meal: Meal?) {
        guard let meal, let item = meal.items.first else { return }
        let notice = LoggedDrinkNotice(mealID: meal.id, text: DrinkWords.logged(item, unit: VolumeUnit.current(setting: unitSetting)))
        withAnimation { loggedDrink = notice }
        AccessibilityNotification.Announcement("\(notice.text). Undo is available.").post()
    }

    private func undo(_ notice: LoggedDrinkNotice) {
        withAnimation { loggedDrink = nil }
        guard let meal = meals.first(where: { $0.id == notice.mealID }) else { return }
        if DrinkLog.undo(meal, in: context) {
            AccessibilityNotification.Announcement("Removed").post()
        }
    }

    /// How long Undo stays on screen: long enough to read and reach, and longer when
    /// VoiceOver has to get there. `-undoSeconds 60` on the command line overrides it,
    /// for driving the simulator by script.
    private static var undoSeconds: Double {
        let asked = UserDefaults.standard.double(forKey: "undoSeconds")
        if asked > 0 { return asked }
        return UIAccessibility.isVoiceOverRunning ? 20 : 8
    }

    private static let waterCardID = "waterCard"

    /// The launch-argument sample opens once, not every time Today comes back on screen.
    private static var didOpenSampleDrink = false

    private var logButton: some View {
        Menu {
            Button { start(.log) { showCamera = true } } label: { Label("Take Photo", systemImage: "camera") }
            Button { start(.log) { showPicker = true } } label: { Label("Choose from Library", systemImage: "photo.on.rectangle") }
            Button { draft = DemoMeal.draft } label: { Label("Try a Demo Meal", systemImage: "sparkles") }
            Button { draft = DemoDrink.draft } label: { Label("Try a Demo Drink", systemImage: "cup.and.saucer") }
        } label: {
            Label("Log a Meal", systemImage: "camera.fill")
                .floatingButtonText()
                .padding(.horizontal, 16)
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
            // Ring beside the figures when they fit; at large text sizes the
            // figures go under the ring, so no word has to break to fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    ring(remaining: remaining, budget: budget)
                    figures(remaining: remaining, budget: budget)
                }
                VStack(alignment: .leading, spacing: 12) {
                    ring(remaining: remaining, budget: budget)
                    figures(remaining: remaining, budget: budget)
                }
            }
            // The three macros in a row when they fit, one per line otherwise.
            ViewThatFits(in: .horizontal) {
                HStack {
                    MacroStat(label: "Protein", grams: totals.proteinG, color: MacroColor.protein).fixedSize()
                    Spacer()
                    MacroStat(label: "Carbs", grams: totals.carbsG, color: MacroColor.carbs).fixedSize()
                    Spacer()
                    MacroStat(label: "Fat", grams: totals.fatG, color: MacroColor.fat).fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacroStat(label: "Protein", grams: totals.proteinG, color: MacroColor.protein)
                    MacroStat(label: "Carbs", grams: totals.carbsG, color: MacroColor.carbs)
                    MacroStat(label: "Fat", grams: totals.fatG, color: MacroColor.fat)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func ring(remaining: Double, budget: Double) -> some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 12)
            Circle()
                .trim(from: 0, to: min(1, totals.kcal / max(budget, 1)))
                .stroke(remaining < 0 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            // Inside a fixed circle the number shrinks to fit rather than wrap.
            VStack(spacing: 0) {
                Text(totals.kcal.wholeText).font(.system(.title2, design: .rounded).bold())
                Text("kcal").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .padding(.horizontal, 16)
        }
        .frame(width: 112, height: 112)
    }

    private func figures(remaining: Double, budget: Double) -> some View {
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
        // Each line wraps between words; a single word wider than the line shrinks instead of breaking.
        .minimumScaleFactor(0.6)
    }
}

/// Water against the day's goal, quick ways to add more, and the day's
/// caffeine, sugar and alcohol.
private struct WaterCard: View {
    let totals: Nutrients
    let goalMl: Double
    let unit: VolumeUnit
    /// Drinks logged lately, each offered for logging again in one tap.
    let recents: [Ingredient]
    let addWater: (Double) -> Void
    let addCustom: () -> Void
    let takePhoto: () -> Void
    let logAgain: (Ingredient) -> Void

    var body: some View {
        let remaining = WaterGoal.remainingMl(hydrationMl: totals.hydrationMl, goalMl: goalMl)
        VStack(alignment: .leading, spacing: 12) {
            // Side by side when it fits; the total goes under the title at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    waterTitle
                    Spacer()
                    waterTotal
                }
                VStack(alignment: .leading, spacing: 4) {
                    waterTitle
                    waterTotal
                }
            }
            ProgressView(value: WaterGoal.progress(hydrationMl: totals.hydrationMl, goalMl: goalMl))
                .tint(MacroColor.water)
            Text(remaining > 0 ? "\(unit.text(ml: remaining)) to go" : "Goal reached")
                .font(.caption)
                .foregroundStyle(.secondary)
            // Photo first and full width: it is the way to log anything that isn't plain water.
            Button(action: takePhoto) {
                Label("Photo", systemImage: "camera.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(MacroColor.waterStrong)
            .accessibilityLabel("Log a drink by photo")
            .accessibilityIdentifier("drinkPhotoButton")
            // Water by the glass: one row when it fits, one button per row at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { waterButtons }
                VStack(spacing: 8) { waterButtons }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            .tint(MacroColor.water)
            if !recents.isEmpty {
                ChipRow {
                    ForEach(recents) { drink in
                        Button { logAgain(drink) } label: {
                            Label("\(drink.name) · \(unit.text(ml: drink.grams))", systemImage: (drink.drink ?? .other).symbolName)
                        }
                        .buttonStyle(ChipStyle())
                        .accessibilityLabel("Log \(unit.text(ml: drink.grams)) of \(DrinkWords.midSentence(drink.name)) again")
                    }
                }
                .accessibilityIdentifier("recentDrinks")
            }
            Divider()
            // Side by side when they fit; one per line at larger text sizes.
            ViewThatFits(in: .horizontal) {
                HStack {
                    dayStat("Caffeine", "\(totals.caffeineMg.wholeText) mg")
                    Spacer()
                    dayStat("Sugar", "\(totals.sugarG.wholeText) g")
                    Spacer()
                    dayStat("Alcohol", totals.standardDrinksText)
                }
                VStack(alignment: .leading, spacing: 4) {
                    dayStat("Caffeine", "\(totals.caffeineMg.wholeText) mg")
                    dayStat("Sugar", "\(totals.sugarG.wholeText) g")
                    dayStat("Alcohol", totals.standardDrinksText)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func dayStat(_ label: String, _ value: String) -> some View {
        MinorStat(label: label, value: value)
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .combine)
    }

    private var waterTitle: some View {
        Label("Water", systemImage: "drop.fill")
            .font(.headline)
            .foregroundStyle(MacroColor.water)
            .fixedSize()
    }

    private var waterTotal: some View {
        Text("\(unit.text(ml: totals.hydrationMl)) of \(unit.text(ml: goalMl))")
            .font(.subheadline.weight(.semibold))
            .contentTransition(.numericText())
            .accessibilityIdentifier("waterProgressText")
    }

    @ViewBuilder private var waterButtons: some View {
        ForEach(unit.quickAdds, id: \.self) { amount in
            Button { addWater(unit.ml(from: amount)) } label: {
                Text("+\(amount.wholeText) \(unit.symbol)").lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
            }
            .accessibilityLabel("Add \(amount.wholeText) \(unit.symbol) of water")
            .accessibilityIdentifier("addWater\(Int(amount))")
        }
        Button(action: addCustom) {
            Text("Custom").lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
        }
        .accessibilityLabel("Add a custom amount of water")
    }
}

extension View {
    /// The floating Check Food / Log a Meal labels. They grow with Dynamic Type
    /// up to the largest standard size and stop there, on one line, so two of
    /// them always fit side by side without breaking mid-word or growing over
    /// the list. At accessibility sizes, holding a finger on them shows the label
    /// in the large content viewer, as for the tab bar.
    func floatingButtonText() -> some View {
        font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer()
    }
}

/// What was just logged, for the Undo bar.
private struct LoggedDrinkNotice: Identifiable, Equatable {
    let id = UUID()
    let mealID: UUID
    let text: String
}

/// "Logged 250 mL of water" with Undo. Stands in for a confirmation dialog.
private struct UndoBar: View {
    let text: String
    let undo: () -> Void

    var body: some View {
        // Text and Undo side by side when they fit; at large text sizes Undo
        // goes under the text, so words are never broken to make room.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                message
                Spacer(minLength: 8)
                undoButton
            }
            VStack(alignment: .leading, spacing: 0) {
                message
                undoButton
            }
        }
        // Grows with the text up to the second accessibility size, so the bar
        // never takes over the screen above the buttons.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        .padding(.horizontal, 16)
    }

    private var message: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("loggedDrinkText")
    }

    private var undoButton: some View {
        Button(action: undo) {
            Text("Undo")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("undoDrinkButton")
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
