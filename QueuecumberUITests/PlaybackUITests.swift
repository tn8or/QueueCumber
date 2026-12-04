// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest

/// Taps through the player with the app's built-in test library (one show,
/// three 20-second clips) and saves a screenshot at each step.
final class PlaybackUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // A fixed language and region, so labels like "1.5×" don't depend
        // on the Mac running the tests (a Danish one shows "1,5×").
        app.launchArguments = ["-UITestSeed", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func episodeRow(_ index: Int) -> XCUIElement {
        app.buttons["episode-uitest-\(index)"]
    }

    private func waitFor(_ predicate: String, _ element: XCUIElement, timeout: TimeInterval = 10) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed {
            // The whole accessibility tree, so the CI log shows what was on screen.
            print("UI-TREE-BEGIN\n\(app.debugDescription)\nUI-TREE-END")
            screenshot("failure")
        }
        XCTAssertEqual(result, .completed, "\(element) never matched \(predicate)")
    }

    func testPlayingThroughTheQueue() {
        // Up Next lists the three episodes, newest first.
        XCTAssertTrue(episodeRow(0).waitForExistence(timeout: 10))
        XCTAssertTrue(episodeRow(1).exists)
        XCTAssertTrue(episodeRow(2).exists)
        XCTAssertLessThan(episodeRow(0).frame.minY, episodeRow(1).frame.minY)
        screenshot("01 Up Next")

        // Tapping an episode plays it; the mini player follows.
        episodeRow(0).tap()
        let miniInfo = app.descendants(matching: .any)["miniPlayer.info"]
        waitFor("label CONTAINS 'First Episode'", miniInfo)
        waitFor("label == 'Pause'", app.buttons["miniPlayer.playPause"])
        screenshot("02 Playing")

        // The full player.
        miniInfo.tap()
        let title = app.staticTexts["nowPlaying.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "First Episode")
        screenshot("03 Now Playing")

        // Pause and play again.
        let playPause = app.buttons["nowPlaying.playPause"]
        playPause.tap()
        waitFor("label == 'Play'", playPause)
        playPause.tap()
        waitFor("label == 'Pause'", playPause)

        // Speed for this show.
        app.buttons["nowPlaying.speed"].tap()
        app.buttons["1.5×"].tap()
        waitFor("value == '1.5×'", app.buttons["nowPlaying.speed"])
        screenshot("04 Speed 1.5x")

        // Skipping past the end finishes the episode: it's marked played,
        // and with autoplay off the next one waits, paused.
        app.buttons["nowPlaying.skipForward"].tap()
        waitFor("label == 'Second Episode'", title, timeout: 15)
        waitFor("label == 'Play'", playPause)
        screenshot("05 Finished, next waiting")

        // The finished episode has left the queue.
        app.buttons["nowPlaying.close"].tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: episodeRow(0))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        // The list may still be redrawing as the player sheet closes.
        XCTAssertTrue(episodeRow(1).waitForExistence(timeout: 5))
        XCTAssertTrue(episodeRow(2).exists)
        screenshot("06 Queue after")
    }

    func testBrowsingLatestAndLibrary() {
        XCTAssertTrue(episodeRow(0).waitForExistence(timeout: 10))

        // Latest: every episode, newest first.
        app.tabBars.buttons["Latest"].tap()
        let latestFirst = app.buttons["latest-uitest-0"]
        XCTAssertTrue(latestFirst.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["latest-uitest-2"].exists)
        screenshot("07 Latest")

        // Long press: the episode menu.
        latestFirst.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Play Next"].waitForExistence(timeout: 5))
        screenshot("08 Episode menu")
        app.buttons["Mark as Played"].tap()

        // Marked played, it leaves Up Next.
        app.tabBars.buttons["Up Next"].tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: episodeRow(0))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)

        // Library: the show and its page.
        app.tabBars.buttons["Library"].tap()
        let show = app.buttons["show-Test Show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        screenshot("09 Library")
        show.tap()
        XCTAssertTrue(app.staticTexts["Episodes"].waitForExistence(timeout: 5) || app.buttons["Unsubscribe"].exists)
        screenshot("10 Show")

        // Settings.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["library.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        screenshot("11 Settings")

        // The accent colour follows the setting at once.
        app.buttons["settings.accent"].tap()
        app.buttons["Orange"].tap()
        // Picking a color goes back to Settings by itself.
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        screenshot("11b Orange accent")
        app.buttons["settings.done"].tap()

        // After a restart, everything starts in the chosen color.
        app.terminate()
        app.launch()
        app.tabBars.buttons["Library"].tap()
        app.buttons["library.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        screenshot("11c Orange after restart")
        // Back to the default for the tests that follow.
        app.buttons["settings.accent"].tap()
        app.buttons["Cucumber"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        app.buttons["settings.done"].tap()
    }

    func testUpNextLongPressOpensAMenuAndSkips() {
        XCTAssertTrue(episodeRow(2).waitForExistence(timeout: 10))

        // A long press opens the menu instead of playing.
        episodeRow(2).press(forDuration: 1)
        let skip = app.buttons["Skip This Episode"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Less From This Show"].exists)
        screenshot("14 Up Next menu")
        XCTAssertEqual(app.buttons["miniPlayer.playPause"].isEnabled, false, "nothing should be playing")

        // Skipping takes just that episode out.
        skip.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: episodeRow(2))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        XCTAssertTrue(episodeRow(0).exists)
        XCTAssertTrue(episodeRow(1).exists)
    }

    func testVideoGoesFullScreenInLandscape() {
        app.terminate()
        app.launchArguments += ["-UITestVideo"]
        app.launch()

        let row = app.buttons["episode-uitest-video"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let miniInfo = app.descendants(matching: .any)["miniPlayer.info"]
        waitFor("label CONTAINS 'Video Episode'", miniInfo)
        miniInfo.tap()
        XCTAssertTrue(app.staticTexts["nowPlaying.title"].waitForExistence(timeout: 5))
        screenshot("12 Video, portrait")

        // Turned sideways, the video fills the screen.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching: .any)["nowPlaying.fullScreenVideo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["nowPlaying.title"].exists)
        // Let the rotation finish before looking at it.
        let landscape = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let frame = self.app.windows.firstMatch.frame
                return frame.width > frame.height
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
        sleep(1)
        let video = app.descendants(matching: .any)["nowPlaying.fullScreenVideo"].frame
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(video.width, window.width * 0.9, "the video should fill the width")
        screenshot("13 Video, landscape")

        // Back upright, the full player returns.
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["nowPlaying.title"].waitForExistence(timeout: 5))
        app.buttons["nowPlaying.close"].tap()

        // Outside the player the app stays upright.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let upright = app.windows.firstMatch.frame
        XCTAssertGreaterThan(upright.height, upright.width)
        XCUIDevice.shared.orientation = .portrait
    }
}
