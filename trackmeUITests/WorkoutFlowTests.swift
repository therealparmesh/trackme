import XCTest

final class WorkoutFlowTests: XCTestCase {
  @MainActor
  func testFinishReviewSaveAndDelete() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["TRACKME_TEST_WORKOUT"] = "paused"
    app.launchEnvironment["TRACKME_TEST_SAVE_FAILURES"] = "2"
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()

    let finish = app.buttons["Finish workout"]
    XCTAssertTrue(finish.waitForExistence(timeout: 10))
    app.buttons["Settings"].tap()
    XCTAssertTrue(app.switches["Haptic feedback"].waitForExistence(timeout: 5))
    app.buttons["Track"].tap()
    finish.tap()
    app.buttons["Discard workout"].tap()
    app.alerts.buttons["Keep paused"].tap()
    finish.tap()
    app.buttons["Save workout"].tap()

    let saveFailureAlert = app.alerts["Could not save workout"]
    XCTAssertTrue(saveFailureAlert.waitForExistence(timeout: 5))
    saveFailureAlert.buttons["Try again"].tap()
    XCTAssertTrue(saveFailureAlert.waitForExistence(timeout: 5))
    saveFailureAlert.buttons["Try again"].tap()

    let row = app.buttons["workout-row"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.tap()
    XCTAssertTrue(app.staticTexts["Summary"].waitForExistence(timeout: 5))
    let delete = app.buttons["Delete workout"]
    delete.tap()
    app.alerts.buttons["Cancel"].tap()
    delete.tap()
    app.alerts.buttons["Delete only from trackme"].tap()
    XCTAssertTrue(app.staticTexts["No workouts yet"].waitForExistence(timeout: 5))
    app.buttons["Go to Track"].tap()
    XCTAssertTrue(app.buttons["start-workout"].waitForExistence(timeout: 5))
  }
}
