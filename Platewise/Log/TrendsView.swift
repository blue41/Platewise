import Charts
import SwiftData
import SwiftUI

/// Calories and macros for the last seven days.
struct TrendsView: View {
    @Query(sort: \Meal.date) private var meals: [Meal]
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0
    @AppStorage(HealthSync.enabledKey) private var healthEnabled = false
    @AppStorage(HealthSync.addActiveKey) private var addActiveToGoal = true
    @AppStorage(WaterSettings.goalKey) private var waterGoalMl = WaterGoal.defaultMl
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"
    @State private var burned: [Date: DayBurn] = [:]
    @State private var weight: HealthSeries?

    private struct DayTotal: Identifiable {
        let day: Date
        let totals: Nutrients
        /// Meals only: a day with nothing but water logged has no calories to average.
        let mealCount: Int
        let entryCount: Int
        var id: Date { day }
    }

    private var week: [DayTotal] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        // Demo meals are not real food: they are left out of the chart and the averages.
        let meals = meals.counted
        return (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let dayMeals = meals.filter { calendar.isDate($0.date, inSameDayAs: day) }
            return DayTotal(day: day, totals: dayMeals.reduce(.zero) { $0 + $1.totals }, mealCount: dayMeals.filter { !$0.isDrink }.count, entryCount: dayMeals.count)
        }
    }

    /// The same budget the Today screen uses for that day.
    private func budget(for day: Date) -> Double {
        HealthReader.budget(goal: calorieGoal, activeKcal: burned[day]?.activeKcal, addActive: healthEnabled && addActiveToGoal)
    }

    var body: some View {
        let days = week
        let logged = days.filter { $0.mealCount > 0 }
        NavigationStack {
            List {
                Section("Calories, last 7 days") {
                    Chart {
                        ForEach(days) { day in
                            BarMark(
                                x: .value("Day", day.day, unit: .day),
                                y: .value("Calories", day.totals.kcal)
                            )
                            .foregroundStyle(day.totals.kcal > budget(for: day.day) ? Color.orange : Color.accentColor)
                            .cornerRadius(4)
                        }
                        ForEach(days.filter { burned[$0.day] != nil }) { day in
                            // A tick across each bar's column at what was burned that day.
                            RectangleMark(
                                x: .value("Day", day.day, unit: .day),
                                y: .value("Burned", burned[day.day]?.totalKcal ?? 0),
                                height: .fixed(3)
                            )
                            .foregroundStyle(Color.primary.opacity(0.7))
                        }
                        RuleMark(y: .value("Goal", calorieGoal))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(.secondary)
                            .annotation(position: .top, alignment: .trailing) {
                                Text("Goal").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                        }
                    }
                    .frame(height: 200)
                    .padding(.vertical, 8)
                    if !burned.isEmpty {
                        Label("Dark ticks show calories burned (active plus resting) from Apple Health.", systemImage: "minus")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                let unit = VolumeUnit.current(setting: unitSetting)
                let tracked = days.filter { $0.entryCount > 0 }
                Section("Water, last 7 days") {
                    Chart {
                        ForEach(days) { day in
                            BarMark(
                                x: .value("Day", day.day, unit: .day),
                                y: .value("Water", unit.value(fromMl: day.totals.hydrationMl))
                            )
                            .foregroundStyle(MacroColor.water.opacity(day.totals.hydrationMl >= waterGoalMl ? 1 : 0.55))
                            .cornerRadius(4)
                        }
                        RuleMark(y: .value("Goal", unit.value(fromMl: waterGoalMl)))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(.secondary)
                            .annotation(position: .top, alignment: .trailing) {
                                Text("Goal").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                        }
                    }
                    .frame(height: 160)
                    .padding(.vertical, 8)
                    .accessibilityLabel("Water per day in \(unit.symbol), last 7 days")
                }

                Section {
                    if tracked.isEmpty {
                        Text("Log water or a drink to see averages here.").foregroundStyle(.secondary)
                    } else {
                        let count = Double(tracked.count)
                        let sum = tracked.reduce(Nutrients.zero) { $0 + $1.totals }
                        LabeledContent("Water", value: unit.text(ml: sum.hydrationMl / count))
                        LabeledContent("Caffeine", value: "\((sum.caffeineMg / count).wholeText) mg")
                        LabeledContent("Sugar", value: "\((sum.sugarG / count).wholeText) g")
                        LabeledContent("Alcohol", value: (sum.scaled(by: 1 / count)).alcoholText)
                    }
                } header: {
                    Text("Drinks and sugar, daily average")
                } footer: {
                    if !tracked.isEmpty {
                        Text("Averaged over the \(tracked.count) of the last 7 days that have anything logged. Sugar and caffeine include what was in meals.")
                    }
                }

                if let weight, !weight.points.isEmpty {
                    Section("Weight, last 90 days") {
                        Chart(weight.points) { point in
                            LineMark(x: .value("Day", point.date), y: .value("Weight", point.value))
                                .interpolationMethod(.monotone)
                            PointMark(x: .value("Day", point.date), y: .value("Weight", point.value))
                                .symbolSize(18)
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 160)
                        .padding(.vertical, 8)
                        if let first = weight.points.first, let last = weight.points.last {
                            let change = last.value - first.value
                            LabeledContent("Latest", value: "\(last.value.shortText) \(weight.unit)")
                            if weight.points.count > 1 {
                                LabeledContent("Change", value: "\(change > 0 ? "+" : "")\(change.shortText) \(weight.unit)")
                            }
                        }
                    }
                }

                Section {
                    if logged.isEmpty {
                        Text("Log a meal to see averages here.").foregroundStyle(.secondary)
                    } else {
                        let count = Double(logged.count)
                        let sum = logged.reduce(Nutrients.zero) { $0 + $1.totals }
                        LabeledContent("Calories", value: "\((sum.kcal / count).wholeText) kcal")
                        LabeledContent("Protein", value: "\((sum.proteinG / count).wholeText) g")
                        LabeledContent("Carbs", value: "\((sum.carbsG / count).wholeText) g")
                        LabeledContent("Fat", value: "\((sum.fatG / count).wholeText) g")
                        LabeledContent("Fibre", value: "\((sum.fiberG / count).wholeText) g")
                    }
                } header: {
                    Text("Daily average")
                } footer: {
                    if !logged.isEmpty {
                        Text("Averaged over the \(logged.count) of the last 7 days that have meals logged.")
                    }
                }
            }
            .navigationTitle("Trends")
            .task(id: [healthEnabled ? 1 : 0, HealthSync.shared.accessVersion]) {
                burned = healthEnabled ? await HealthReader.energyBurned(lastDays: 7) : [:]
                weight = healthEnabled ? await HealthReader.weightTrend(days: 90) : nil
            }
        }
    }
}
