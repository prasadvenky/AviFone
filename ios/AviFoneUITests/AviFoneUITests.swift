import XCTest

final class AviFoneUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Consent, a recording instead of the microphone, lines on screen, naming a speaker, stop.
    @MainActor
    func testTranscribingARecording() throws {
        let app = XCUIApplication()
        let recording = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "conversation4_16k", withExtension: "wav"))
        app.launchArguments = [
            "-DemoRecording", recording.path(), "-transcribe_consent_local", "NO", "-speech_model", "moonshine-tiny",
        ]
        app.launch()

        app.tabBars.buttons["Transcribe"].tap()
        app.buttons["Start transcribing"].tap()
        app.alerts.buttons["I understand"].tap()
        XCTAssert(app.buttons["Stop transcribing"].waitForExistence(timeout: 10))
        let speaker = app.buttons["Speaker 1"].firstMatch
        XCTAssert(speaker.waitForExistence(timeout: 40))

        speaker.tap()
        let name = app.textFields["Name"]
        XCTAssert(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" (Priya)")
        app.buttons["Save"].tap()
        XCTAssert(app.buttons["Speaker 1 (Priya)"].firstMatch.waitForExistence(timeout: 5))

        app.buttons["Stop transcribing"].tap()
        XCTAssert(app.buttons["Start transcribing"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testListenNeedsHeadphonesAndSettingsListsModels() {
        let app = XCUIApplication()
        app.launch()
        XCTAssert(app.staticTexts["No headphones connected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Start listening"].isEnabled)

        app.tabBars.buttons["Settings"].tap()
        XCTAssert(app.staticTexts["Speech model"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Moonshine tiny'")).firstMatch.exists)
    }
}
