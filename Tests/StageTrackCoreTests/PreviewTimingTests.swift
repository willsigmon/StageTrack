import XCTest
@testable import StageTrackCore

final class PreviewTimingTests: XCTestCase {
    func testRejectsInvalidOrStaleTimesBeforeIntegerConversion() {
        for bad in [Double.nan, .infinity, -.infinity, -.greatestFiniteMagnitude, -1, 1.001] {
            XCTAssertNil(PreviewTiming(receivedAt: bad, now: 1))
        }
        XCTAssertNil(PreviewTiming(receivedAt: 1, now: .nan))
        XCTAssertNil(PreviewTiming(receivedAt: 0, now: PreviewTiming.staleAfter.nextUp))
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: PreviewTiming.staleAfter)?.milliseconds, 550)
    }

    func testDelayIndicationHasHysteresisBeforeTheHardStop() {
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: 0)?.milliseconds, 0)
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: 0.25)?.delayed, false)
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: 0.275)?.delayed, true)
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: 0.25, wasDelayed: true)?.delayed, true)
        XCTAssertEqual(PreviewTiming(receivedAt: 0, now: 0.20, wasDelayed: true)?.delayed, false)
    }
}
