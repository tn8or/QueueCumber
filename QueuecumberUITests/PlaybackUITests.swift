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
        XCTAssertTrue(episodeRow(1).exists)
        XCTAssertTrue(episodeRow(2).exists)
        screenshot("06 Queue after")
    }
}
