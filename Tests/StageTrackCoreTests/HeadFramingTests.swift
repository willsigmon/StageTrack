import CoreGraphics
import XCTest
@testable import StageTrackCore

final class HeadFramingTests: XCTestCase {
    func testFaceIsPreferredAndBodyFallbackIsTheHeadNotTheChest() {
        let body = Person(box: CGRect(x: 0.30, y: 0.16, width: 0.24, height: 0.50), confidence: 0.9)
        let face = Person(box: CGRect(x: 0.36, y: 0.18, width: 0.10, height: 0.12), confidence: 0.8, anchor: .face)
        let framed = HeadFraming.assemble(faces: [face], bodies: [body], upperBody: true)
        XCTAssertEqual(framed.count, 1)
        let head = framed[0]
        XCTAssertEqual(head.anchor, .face)
        XCTAssertLessThan(head.box.midY, body.box.midY - 0.08)
        XCTAssertLessThan(head.box.height, body.box.height * 0.5)
        XCTAssertGreaterThan(head.box.minY, body.box.minY - 0.08)

        let turned = HeadFraming.assemble(faces: [], bodies: [body], upperBody: true)
        XCTAssertEqual(turned.count, 1)
        XCTAssertEqual(turned[0].anchor, .body)
        XCTAssertLessThan(turned[0].box.midY, body.center.y)
        XCTAssertEqual(turned[0].box.minY, body.box.minY, accuracy: 0.0001)
        XCTAssertEqual(turned[0].box.height, body.box.height * 0.36, accuracy: 0.0001)
        let chest = body.box.midY
        XCTAssertLessThan(turned[0].box.maxY, chest)

        let full = HeadFraming.headBox(fromBody: body.box, upperBody: false)
        XCTAssertLessThan(full.height, turned[0].box.height)
        XCTAssertEqual(full.minY, body.box.minY, accuracy: 0.0001)
    }

    func testUnmatchedFaceStillTracksAndASecondPersonStaysSeparate() {
        let speaker = Person(box: CGRect(x: 0.40, y: 0.20, width: 0.16, height: 0.40))
        let guest = Person(box: CGRect(x: 0.70, y: 0.22, width: 0.14, height: 0.36))
        let speakerFace = Person(box: CGRect(x: 0.43, y: 0.21, width: 0.08, height: 0.10), anchor: .face)
        let loneFace = Person(box: CGRect(x: 0.10, y: 0.30, width: 0.06, height: 0.08), anchor: .face)
        let people = HeadFraming.assemble(faces: [loneFace, speakerFace], bodies: [guest, speaker], upperBody: true)
        XCTAssertEqual(people.count, 3)
        XCTAssertEqual(people.filter { $0.anchor == .face }.count, 2)
        XCTAssertEqual(people.filter { $0.anchor == .body }.count, 1)
        let guestHead = people.first { $0.anchor == .body }
        XCTAssertEqual(guestHead?.box.minY ?? -1, guest.box.minY, accuracy: 0.0001)
        XCTAssertTrue(people.contains { $0.box.minX < 0.12 })
    }

    func testExpandedFaceIncludesHairAndStaysInsideTheFrame() {
        let face = CGRect(x: 0.40, y: 0.22, width: 0.10, height: 0.12)
        let head = HeadFraming.headBox(fromFace: face)
        XCTAssertLessThan(head.minY, face.minY)
        XCTAssertGreaterThan(head.maxY, face.maxY)
        XCTAssertGreaterThan(head.minX, -0.001)
        let clipped = HeadFraming.headBox(fromFace: CGRect(x: -0.02, y: -0.03, width: 0.08, height: 0.10))
        XCTAssertGreaterThanOrEqual(clipped.minX, 0)
        XCTAssertGreaterThanOrEqual(clipped.minY, 0)
        XCTAssertLessThanOrEqual(clipped.maxX, 1)
        XCTAssertLessThanOrEqual(clipped.maxY, 1)
        XCTAssertGreaterThan(clipped.width, 0.02)
    }
}
