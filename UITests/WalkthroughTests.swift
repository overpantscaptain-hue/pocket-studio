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

    /// The panel remembers how you left it, so start from a known state.
    private func showTrackControls(_ shown: Bool) {
        let button = app.buttons[shown ? "Show track controls" : "Hide track controls"]
        if button.waitForExistence(timeout: 2) { button.tap(); sleep(1) }
    }

    /// Drags sideways across the first track, above its fader.
    private func swipePanel(from: CGFloat, to: CGFloat) {
        let ruler = app.otherElements["Song position"].firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let y = ruler.frame.maxY + 14
        origin.withOffset(CGVector(dx: from, dy: y)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to, dy: y + 2)))
        sleep(1)
    }

    func testSwipingTheTrackPanel() {
        openDemo()
        showTrackControls(false)
        let edge = app.buttons["Show track controls"].frame
        XCTAssertFalse(app.buttons["Mute Vocal"].exists, "Icons only to begin with")
        swipePanel(from: edge.minX - 10, to: edge.minX + 150)
        XCTAssertTrue(app.buttons["Mute Vocal"].waitForExistence(timeout: 5), "Swiping right should open the controls")
        swipePanel(from: edge.minX + 50, to: edge.minX - 60)
        XCTAssertTrue(app.buttons["Mute Vocal"].waitForNonExistence(timeout: 5), "Swiping left should tuck them away")
        // Moving a fader must not move the panel.
        showTrackControls(true)
        let fader = app.descendants(matching: .any)["Volume for Acoustic L"].firstMatch
        let before = fader.value as? String
        fader.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)).press(forDuration: 0.05, thenDragTo: fader.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        XCTAssertNotEqual(fader.value as? String, before, "The fader should move")
        XCTAssertTrue(app.buttons["Mute Vocal"].exists, "The panel should stay open")
    }

    func testEveryScreen() {
        snap("01 songs")
        openDemo()
        showTrackControls(true); sleep(1)
        snap("02 song")
        showTrackControls(false)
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
        showTrackControls(true)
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
