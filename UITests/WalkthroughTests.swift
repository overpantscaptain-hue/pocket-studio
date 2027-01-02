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

    /// The question can take a while to come up on a busy build server.
    private func allowMicIfAsked(until ready: XCUIElement? = nil) {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        let end = Date.now.addingTimeInterval(ready == nil ? 8 : 40)
        while Date.now < end {
            if allow.exists { allow.tap(); return }
            if let ready, ready.exists { return }
            usleep(300_000)
        }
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

    /// The phone's audio hardware can take a long time to answer. Here it takes 20 seconds, and nothing else may wait for it.
    func testSlowSoundKeepsNobodyWaiting() {
        app.terminate()
        app.launchArguments = ["-demoSong", "-slowAudio"]
        app.launch()
        openDemo()
        showTrackControls(false)
        // Editing works before there's any sound.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.56)).tap()
        let whole = clipInfo
        drag("Clip end", by: -80)
        XCTAssertNotEqual(clipInfo, whole, "Trimming shouldn't wait for the sound")
        // Leave while it's still starting, and come back.
        tap("Songs")
        openDemo()
        tap("Play")
        XCTAssertTrue(app.staticTexts["Starting sound…"].waitForExistence(timeout: 10), "It should say what it's waiting for")
        snap("25 starting sound")
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 90), "It should play once the sound is ready")
        XCTAssertFalse(app.staticTexts["Starting sound…"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        // The song really moves.
        let position = app.otherElements["Song position"].firstMatch
        let before = position.value as? String
        sleep(3)
        XCTAssertNotEqual(position.value as? String, before, "The song should be playing")
        tap("Stop")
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

    private var clipInfo: String { app.staticTexts["clip info"].firstMatch.label }

    private func drag(_ name: String, by x: CGFloat, _ y: CGFloat = 0) {
        let part = app.descendants(matching: .any)[name].firstMatch
        XCTAssertTrue(part.waitForExistence(timeout: 5), "Nothing called \(name)")
        let from = part.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: x, dy: y)))
        sleep(1)
    }

    func testReverseAndSpeed() {
        openDemo()
        showTrackControls(false)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.56)).tap()
        let normal = clipInfo
        tap("Reverse clip"); sleep(2)
        XCTAssertTrue(app.buttons["Reverse clip"].firstMatch.isSelected)
        XCTAssertEqual(clipInfo, normal, "Reversing keeps the place and length")
        tap("Clip speed")
        tap("One semitone slower"); sleep(2)
        XCTAssertNotEqual(clipInfo, normal, "Slower is longer")
        drag("Clip speed level", by: -60); sleep(1)
        snap("20 reversed and slowed")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tap("Back to clip tools")
        tap("Undo"); sleep(1); tap("Undo"); sleep(1); tap("Undo"); sleep(1)
        XCTAssertEqual(clipInfo, normal, "Undo brings the original back")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        // The whole song, changed while it plays.
        tap("Deselect clip")
        tap("Loop"); tap("Play"); sleep(1)
        tap("Tempo and time signature")
        tap("One semitone slower"); sleep(1); drag("Song speed", by: -25)
        snap("21 tape speed")
        XCTAssertTrue(app.buttons["Stop"].exists, "It should still be playing")
        tap("Stop"); tap("Close panel")
    }

    func testLoopRecordingKeepsTakes() {
        tap("New song")
        tap("Loop")
        tap("Record")
        allowMicIfAsked(until: app.buttons["Stop recording"])
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 10))
        // A bar of count-in, then four-bar passes of 8 seconds.
        sleep(22)
        snap("22 recording takes")
        tap("Stop recording")
        XCTAssertTrue(app.buttons["Takes"].waitForExistence(timeout: 10), "There should be more than one take")
        snap("23 takes recorded")
        tap("Takes")
        tap("Take 1"); sleep(1)
        XCTAssertTrue(app.buttons["Take 1"].firstMatch.isSelected)
        // A different take for the second half.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.24)).tap(); sleep(1)
        tap("Split clip at playhead"); sleep(1)
        tap("Take 2"); sleep(1)
        snap("24 two takes combined")
        tap("Keep only this take")
        XCTAssertTrue(app.buttons["Takes"].waitForNonExistence(timeout: 5))
    }

    func testEditingClips() {
        openDemo()
        showTrackControls(false)
        // Select the first clip, tap it again to put the playhead there, and cut.
        let spot = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.24))
        spot.tap()
        XCTAssertTrue(app.buttons["Split clip at playhead"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Split clip at playhead"].isEnabled, "Nothing to split at the very start")
        let whole = clipInfo
        sleep(1)
        spot.tap(); sleep(1)
        tap("Split clip at playhead"); sleep(1)
        let right = clipInfo
        XCTAssertNotEqual(right, whole, "The right half should be selected")
        snap("13 split")
        // Pull the right half over the left, which crossfades them.
        let inRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.24))
        inRight.press(forDuration: 0.05, thenDragTo: inRight.withOffset(CGVector(dx: -95, dy: 0)))
        sleep(1)
        XCTAssertNotEqual(clipInfo, right, "Dragging should move the clip")
        snap("14 crossfade")
        tap("Undo"); sleep(1)
        tap("Undo"); sleep(1)
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "One undo each for the move and the split")
        if app.buttons["Deselect clip"].exists { tap("Deselect clip") }

        // The vocal fits on the screen, so its handles are all in reach.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.56)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["Clip Vocal"].firstMatch.waitForExistence(timeout: 5), "The vocal should be selected")
        let fade = app.descendants(matching: .any)["Fade in"].firstMatch
        let noFade = fade.value as? String
        drag("Fade in", by: 90)
        XCTAssertNotEqual(fade.value as? String, noFade)
        let long = clipInfo
        drag("Clip end", by: -80)
        XCTAssertNotEqual(clipInfo, long, "Trimming should shorten the clip")
        let fadeOut = app.descendants(matching: .any)["Fade out"].firstMatch
        let noFadeOut = fadeOut.value as? String
        drag("Fade out", by: -60)
        XCTAssertNotEqual(fadeOut.value as? String, noFadeOut)
        let trimmed = clipInfo
        drag("Clip start", by: 70)
        XCTAssertNotEqual(clipInfo, trimmed, "Trimming the front should move the start")
        snap("15 fades")
        tap("Clip volume"); sleep(1); snap("16 clip volume"); tap("Back to clip tools")
        let original = clipInfo
        tap("Duplicate clip"); sleep(1)
        XCTAssertNotEqual(clipInfo, original, "The copy should be selected")
        snap("17 duplicate")
        // Down one track.
        drag("Clip Vocal", by: 0, 63)
        XCTAssertTrue(app.buttons["Record to Vocal double"].firstMatch.isSelected, "It should land on the next track")
        snap("18 moved down")
        tap("Snap"); sleep(1); snap("19 snap")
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
        tap("More"); tap("Tuner"); allowMicIfAsked(); sleep(1); snap("07 tuner"); tap("Close panel")
    }

    private func value(_ name: String) -> String? { app.descendants(matching: .any)[name].firstMatch.value as? String }

    func testMixerAndEffects() {
        openDemo()
        showTrackControls(false)
        tap("Mixer"); sleep(1); snap("26 mixer")
        // Faders go up and down here.
        let level = value("Volume for Vocal")
        drag("Volume for Vocal", by: 0, 50)
        XCTAssertNotEqual(value("Volume for Vocal"), level, "The fader should move")
        let master = value("Volume for the whole song")
        drag("Volume for the whole song", by: 0, 30)
        XCTAssertNotEqual(value("Volume for the whole song"), master)
        tap("Undo"); sleep(1)
        XCTAssertEqual(value("Volume for the whole song"), master, "One undo for the whole drag")

        tap("Effects on Vocal"); sleep(1); snap("27 choosing effects")
        tap("Tape"); sleep(1)
        let wow = value("Wow")
        XCTAssertNotNil(wow, "Its knobs should show right away")
        drag("Wow", by: 0, -40)
        XCTAssertNotEqual(value("Wow"), wow, "The knob should turn")
        snap("28 tape")
        tap("Add effect"); tap("Reverb"); sleep(1)
        tap("Huge"); sleep(1); snap("29 reverb")
        tap("Options for Reverb"); tap("Move up"); sleep(1)
        XCTAssertEqual(value("Effects on Vocal"), "Reverb, Tape")
        tap("Reverb on"); sleep(1)
        XCTAssertEqual(value("Effects on Vocal"), "Reverb, off, Tape")
        tap("Presets"); sleep(1); snap("30 presets"); tap("Rotten disc"); sleep(1)
        XCTAssertEqual(value("Effects on Vocal"), "Chorus, Reverb, Bitcrusher, Disc rot")
        tap("Open Disc rot"); sleep(1); snap("31 disc rot")

        // Effects on everything, while it plays.
        tap("Effects on the whole song"); sleep(1); tap("Tape echo"); sleep(1); snap("32 echo")
        tap("Loop"); tap("Play"); sleep(3)
        drag("Repeats", by: 0, -30)
        snap("33 playing in the mixer")
        XCTAssertTrue(app.buttons["Stop"].exists, "It should still be playing")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tap("Stop"); tap("Close panel"); sleep(1); tap("Mixer"); sleep(1)

        // The same effects can be reached from a clip and from the track's controls.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.56)).tap()
        tap("Effects on this track"); sleep(1); snap("34 effects from a clip")
        XCTAssertTrue(app.buttons["Close Chorus"].exists || app.buttons["Open Chorus"].exists)
        tap("Close panel"); tap("Deselect clip")
        showTrackControls(true); snap("35 track controls")
        tap("Effects on Vocal")
        XCTAssertTrue(app.buttons["Options for Disc rot"].waitForExistence(timeout: 5))
    }

    private func flip(_ name: String) {
        let toggle = app.switches[name].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "No switch named \(name)")
        toggle.tap()
    }

    func testFreezingATrack() {
        openDemo()
        showTrackControls(false)
        tap("Mixer"); tap("Effects on Acoustic L"); sleep(1)
        flip("Freeze track")
        let toggle = app.switches["Freeze track"].firstMatch
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 60)
        snap("36 frozen")
        tap("Loop"); tap("Play"); sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tap("Stop")
        // Touching an effect thaws it, and undo brings the ice back.
        tap("Tape on"); sleep(1)
        XCTAssertEqual(toggle.value as? String, "0", "It should thaw when an effect changes")
        tap("Undo"); sleep(1)
        XCTAssertEqual(toggle.value as? String, "1")
        // It's still frozen after closing and opening the song.
        tap("Close panel"); tap("Songs"); openDemo()
        tap("Mixer"); tap("Effects on Acoustic L"); sleep(1)
        XCTAssertEqual(toggle.value as? String, "1", "It should stay frozen")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        flip("Freeze track"); sleep(1)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testPlayingLiveThroughEffects() {
        app.terminate()
        app.launchArguments = ["-demoSong", "-allowMonitoring"]
        app.launch()
        openDemo()
        showTrackControls(false)
        tap("Record to Acoustic L")
        tap("Headphones and mic")
        flip("Hear myself")
        let frames = app.staticTexts["live frames"].firstMatch
        allowMicIfAsked(until: frames)
        XCTAssertTrue(frames.waitForExistence(timeout: 20))
        sleep(2)
        let before = Int(frames.label) ?? 0
        sleep(3)
        XCTAssertGreaterThan((Int(frames.label) ?? 0) - before, 48_000, "Sound should be going through the effects")
        snap("37 hearing yourself")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        // Changing effects and recording while listening.
        tap("Close panel"); tap("Mixer"); tap("Effects on Acoustic L"); sleep(1)
        tap("Tape on"); tap("Add effect"); tap("Fuzz"); sleep(1)
        tap("Close panel"); tap("Mixer"); sleep(1)
        tap("Record")
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 10))
        sleep(5)
        tap("Stop recording")
        XCTAssertTrue(app.buttons["Quick double"].waitForExistence(timeout: 10), "The take should be there")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tap("Headphones and mic"); flip("Hear myself"); sleep(1)
        XCTAssertTrue(frames.waitForNonExistence(timeout: 5))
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
        allowMicIfAsked(until: app.buttons["Stop recording"])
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
