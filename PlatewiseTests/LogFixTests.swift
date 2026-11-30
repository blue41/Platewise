import XCTest
@testable import Platewise

final class LogFixTests: XCTestCase {
    private struct DiskFull: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    @MainActor
    func testFailedSaveIsReportedToTheUser() {
        let failures = SaveFailures()
        let text = failures.attempt("Saving this meal") { throw DiskFull() }

        XCTAssertNotNil(text)
        XCTAssertEqual(failures.message, text)
        XCTAssertTrue(text?.contains("Saving this meal") == true)
        XCTAssertTrue(text?.contains("The disk is full.") == true)
    }

    @MainActor
    func testRepeatedFailuresDoNotReplaceTheAlertOnScreen() {
        let failures = SaveFailures()
        let first = failures.attempt("Saving your change") { throw DiskFull() }
        failures.attempt("Deleting this meal") { throw DiskFull() }
        XCTAssertEqual(failures.message, first)
    }

    @MainActor
    func testSheetCanShowAFailureItself() {
        let failures = SaveFailures()
        XCTAssertNotNil(failures.attempt("Saving this meal", show: false) { throw DiskFull() })
        XCTAssertNil(failures.message)
    }

    @MainActor
    func testSuccessfulSaveReportsNothing() {
        let failures = SaveFailures()
        var saved = false
        XCTAssertNil(failures.attempt("Saving this meal") { saved = true })
        XCTAssertTrue(saved)
        XCTAssertNil(failures.message)
    }

    func testDemoMealsAreLeftOutOfTotals() {
        let real = Meal(analysis: DemoMeal.analysis, photo: nil, geometry: nil)
        let demo = Meal(analysis: DemoMeal.analysis, photo: nil, geometry: nil, isSample: true)

        let counted = [real, demo, demo].counted
        XCTAssertEqual(counted.count, 1)
        XCTAssertEqual(counted.reduce(Nutrients.zero) { $0 + $1.totals }.kcal, DemoMeal.analysis.totals.kcal, accuracy: 0.001)
        XCTAssertTrue([demo].counted.isEmpty)
    }

    func testMealIsDatedToTheDayOnScreen() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 18, minute: 45, second: 10)))
        let saturday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28)))

        // Viewing today: logged at this moment.
        XCTAssertEqual(LogDate.forMeal(loggedOn: calendar.startOfDay(for: now), now: now, calendar: calendar), now)

        // Viewing Saturday: logged on Saturday, at the current time of day.
        let logged = LogDate.forMeal(loggedOn: saturday, now: now, calendar: calendar)
        XCTAssertTrue(calendar.isDate(logged, inSameDayAs: saturday))
        let time = calendar.dateComponents([.hour, .minute, .second], from: logged)
        XCTAssertEqual([time.hour, time.minute, time.second], [18, 45, 10])
    }

    func testTodayScreenMovesToTheNewDayUnlessAnEarlierDayWasChosen() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        let yesterday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 8)))
        let today = calendar.startOfDay(for: morning)

        // Left on Today overnight: breakfast must be logged to the new day.
        let shown = LogDate.shownDay(yesterday, followsToday: true, now: morning, calendar: calendar)
        XCTAssertEqual(shown, today)
        XCTAssertEqual(LogDate.forMeal(loggedOn: shown, now: morning, calendar: calendar), morning)

        // Deliberately looking at an earlier day: it stays.
        XCTAssertEqual(LogDate.shownDay(yesterday, followsToday: false, now: morning, calendar: calendar), yesterday)
    }

    func testBackdatedMealStaysOnItsDayWhenTheClockTimeDoesNotExistThere() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        // 02:30 does not exist on 8 March 2026 in Toronto (clocks go forward).
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 2, minute: 30)))
        let springForward = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))

        let logged = LogDate.forMeal(loggedOn: springForward, now: now, calendar: calendar)
        XCTAssertTrue(calendar.isDate(logged, inSameDayAs: springForward))
    }
}
