import UIKit
import XCTest

final class FirstRun: XCTestCase {
  @MainActor func testLocalTour() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-intro.v2", "NO", "-test.hasEntered", "NO"]
    app.launch()
    func tap(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
      let button = app.buttons[text].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), text, file: file, line: line)
      let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: button)
      wait(for: [ready], timeout: 15)
      button.tap()
    }
    XCTAssertTrue(app.buttons["Studio ausprobieren"].firstMatch.waitForExistence(timeout: 10))
    if !UIAccessibility.isReduceMotionEnabled {
      let first = app.screenshot().pngRepresentation
      Thread.sleep(forTimeInterval: 0.55)
      XCTAssertNotEqual(first, app.screenshot().pngRepresentation, "Startansicht bleibt statisch")
    }
    tap("Studio ausprobieren")
    tap("Weiter")
    let slider = app.sliders.firstMatch
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    slider.adjust(toNormalizedSliderPosition: 0.5)
    tap("Weiter")
    tap("Hier teilen")
    tap("Rückgängig")
    tap("Weiter")
    tap("Bildwechsel finden")
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Stärkster Wechsel'"))
        .firstMatch.waitForExistence(timeout: 45))
    tap("Weiter")
    XCTAssertTrue(app.staticTexts["Credits im Blick"].waitForExistence(timeout: 5))
    tap("Weiter")
    tap("Beispiel exportieren")
    XCTAssertTrue(app.buttons["In Fotos sichern"].waitForExistence(timeout: 90))
    tap("Studio öffnen")
    tap("Profil")
    tap("Tutorial wiederholen")
    XCTAssertTrue(app.staticTexts["Dein Studio"].waitForExistence(timeout: 5))
    tap("Überspringen")
  }
}
