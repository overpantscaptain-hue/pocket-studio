import XCTest

/// Taps through the whole app the way a person would and keeps a picture of every screen.
final class WalkthroughTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-demoSong"]
        app.launch()
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No button named \(name)", file: file, line: line)
        button.tap()
    }

    private func allowMicIfAsked() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
    }

    private func openDemo() {
        let song = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Demo song'")).firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 20))
        song.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
    }

    func testEveryScreen() {
        snap("01 songs")
        openDemo()
        sleep(1)
        snap("02 song")
        // Looping keeps the song going however slow the build server is.
        tap("Loop"); tap("Play"); sleep(3); snap("03 playing")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Playing showed an error")
        tap("Stop")
        tap("Loop"); tap("Record to Vocal")
        // Somewhere inside the first acoustic clip.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.24)).tap()
        XCTAssertTrue(app.buttons["Quick double"].waitForExistence(timeout: 5), "Tapping a clip should select it")
        snap("04 clip")
        tap("Deselect clip")
        tap("Tempo and time signature"); sleep(1); snap("05 tempo"); tap("Close panel")
        tap("Headphones and mic"); sleep(1); snap("06 headphones"); tap("Close panel")
        tap("Tuner"); allowMicIfAsked(); sleep(1); snap("07 tuner"); tap("Close panel")
    }

    func testExport() {
        openDemo()
        tap("More")
        tap("Export song")
        XCTAssertTrue(app.buttons["Save or share"].waitForExistence(timeout: 60))
        snap("08 export")
    }

    func testRecordUndoAndReopen() {
        tap("New song")
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 10))
        tap("Record")
        allowMicIfAsked()
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 10))
        sleep(5)
        snap("09 recording")
        tap("Stop recording")
        XCTAssertTrue(app.buttons["Quick double"].waitForExistence(timeout: 10), "The take should be there and selected")
        snap("10 take")
        tap("Quick double")
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 20), "A double should stop by itself")
        XCTAssertTrue(app.buttons["Mute Track 1 double"].waitForExistence(timeout: 5))
        snap("11 double")
        tap("Undo")
        XCTAssertTrue(app.buttons["Mute Track 1 double"].waitForNonExistence(timeout: 5), "One undo should remove the whole double")
        tap("Songs")
        XCTAssertTrue(app.buttons["New song"].waitForExistence(timeout: 10))
        snap("12 back")
    }
}
