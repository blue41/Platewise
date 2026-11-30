import Charts
import SwiftData
import SwiftUI

/// Calories and macros for the last seven days.
struct TrendsView: View {
    @Query(sort: \Meal.date) private var meals: [Meal]
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0

    private struct DayTotal: Identifiable {
        let day: Date
        let totals: Nutrients
        let mealCount: Int
        var id: Date { day }
    }

    private var week: [DayTotal] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let dayMeals = meals.filter { calendar.isDate($0.date, inSameDayAs: day) }
            return DayTotal(day: day, totals: dayMeals.reduce(.zero) { $0 + $1.totals }, mealCount: dayMeals.count)
        }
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
                            .foregroundStyle(day.totals.kcal > calorieGoal ? Color.orange : Color.accentColor)
                            .cornerRadius(4)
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
        }
    }
}
