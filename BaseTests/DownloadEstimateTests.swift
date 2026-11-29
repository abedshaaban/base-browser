import Foundation
import Testing
@testable import Base

/// The time left shown for a download that knows its size.
struct DownloadEstimateTests {
    @Test func noTimeUntilSomethingComesIn() {
        var estimate = DownloadEstimate()
        estimate.add(speed: 0)
        #expect(estimate.secondsLeft(remaining: 1_000) == nil)
        estimate.add(speed: 100)
        #expect(estimate.secondsLeft(remaining: 1_000) == 10)
    }

    @Test func aBurstMovesTheSpeedOnlyPartWay() throws {
        var estimate = DownloadEstimate()
        estimate.add(speed: 100)
        estimate.add(speed: 1_100)
        // 100 + (1100 - 100) × 0.3
        #expect(estimate.speed == 400)
        // A stall slows it down, but doesn't make it "forever".
        estimate.add(speed: 0)
        #expect(try #require(estimate.speed) > 0)
    }

    @Test func refreshedOnceASecond() {
        var estimate = DownloadEstimate()
        let start = ContinuousClock.now
        #expect(estimate.isDue(at: start))
        estimate.shown(at: start)
        #expect(!estimate.isDue(at: start.advanced(by: .milliseconds(400))))
        #expect(estimate.isDue(at: start.advanced(by: .seconds(1))))
    }

    @Test(arguments: [
        (3.0, "A few seconds left"),
        (8.0, "About 10 seconds left"),
        (12.0, "About 10 seconds left"),
        (48.0, "About 50 seconds left"),
        (70.0, "About a minute left"),
        (150.0, "About 3 minutes left"),
        (3_000.0, "About 50 minutes left"),
        (3_600.0, "About an hour left"),
        (9_000.0, "About 3 hours left"),
    ])
    func roundedTheWayPeopleSayIt(seconds: Double, text: String) {
        #expect(DownloadEstimate.text(secondsLeft: seconds) == text)
    }
}
