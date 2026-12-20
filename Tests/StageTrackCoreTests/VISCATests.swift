import XCTest
@testable import StageTrackCore

final class VISCATests: XCTestCase {
    private func verify(_ command: CameraCommand, _ bytes: [UInt8], inquiry: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let type: UInt8 = inquiry ? 0x10 : 0
        let header: [UInt8] = [1, type, 0, UInt8(bytes.count), 0x10, 0xAB, 0xCD, 0xFE]
        XCTAssertEqual(try VISCA.packet(command, transport: .tcp), Data(bytes), file: file, line: line)
        XCTAssertEqual(try VISCA.packet(command, transport: .udp, sequence: 0x10AB_CDFE),
                       Data(header + bytes), file: file, line: line)
        XCTAssertEqual(try VISCA.packet(command, transport: .udp, udpHeader: false),
                       Data(bytes), file: file, line: line)
    }

    func testEightDirectionsAndStop() throws {
        let cases: [(Int, Int, UInt8, UInt8)] = [
            (-4, 6, 1, 1), (0, 6, 3, 1), (4, 6, 2, 1),
            (-4, 0, 1, 3), (0, 0, 3, 3), (4, 0, 2, 3),
            (-4, -6, 1, 2), (0, -6, 3, 2), (4, -6, 2, 2),
        ]
        for (x, y, dx, dy) in cases {
            try verify(.drive(.init(pan: x, tilt: y)),
                       [0x81, 1, 6, 1, x == 0 ? 1 : 4, y == 0 ? 1 : 6, dx, dy, 0xFF])
        }
        try verify(.drive(.init(pan: .max, tilt: .min)), [0x81, 1, 6, 1, 0x18, 0x14, 2, 2, 0xFF])
        try verify(.stop, [0x81, 1, 6, 1, 1, 1, 3, 3, 0xFF])
    }

    func testZoomAllSpeedsAndStop() throws {
        for n in 0...7 {
            try verify(.zoom(.tele, speed: n), [0x81, 1, 4, 7, 0x20 + UInt8(n), 0xFF])
            try verify(.zoom(.wide, speed: n), [0x81, 1, 4, 7, 0x30 + UInt8(n), 0xFF])
        }
        try verify(.zoom(.tele, speed: 42), [0x81, 1, 4, 7, 0x27, 0xFF])
        try verify(.zoom(.wide, speed: -5), [0x81, 1, 4, 7, 0x30, 0xFF])
        try verify(.stopZoom, [0x81, 1, 4, 7, 0, 0xFF])
    }

    func testFocusHomePresetsAndInquiries() throws {
        try verify(.focus(.automatic), [0x81, 1, 4, 0x38, 2, 0xFF])
        try verify(.focus(.manual), [0x81, 1, 4, 0x38, 3, 0xFF])
        try verify(.focus(.onePush), [0x81, 1, 4, 0x18, 1, 0xFF])
        try verify(.focus(.snap), [0x81, 1, 4, 0x38, 4, 0xFF])
        try verify(.focus(.lock), [0x81, 0x0A, 0x04, 0x68, 0x02, 0xFF])
        try verify(.focus(.unlock), [0x81, 0x0A, 0x04, 0x68, 0x03, 0xFF])
        XCTAssertEqual(try VISCA.payload(.preset(.recall, 254), maxPreset: 254),
                       [0x81, 0x01, 0x04, 0x3F, 0x02, 0xFE, 0xFF])
        XCTAssertEqual(try VISCA.payload(.home, address: 3).first, 0x83)
        XCTAssertThrowsError(try VISCA.payload(.preset(.recall, 254)))
        XCTAssertThrowsError(try VISCA.payload(.preset(.recall, 255), maxPreset: 254))
        XCTAssertThrowsError(try VISCA.payload(.home, address: 0))
        XCTAssertThrowsError(try VISCA.payload(.home, address: 8))
        try verify(.home, [0x81, 1, 6, 4, 0xFF])
        try verify(.preset(.recall, 89), [0x81, 1, 4, 0x3F, 2, 0x59, 0xFF])
        try verify(.preset(.set, 27), [0x81, 1, 4, 0x3F, 1, 27, 0xFF])
        try verify(.preset(.clear, 0), [0x81, 1, 4, 0x3F, 0, 0, 0xFF])
        XCTAssertThrowsError(try VISCA.payload(.preset(.recall, 90)))
        XCTAssertThrowsError(try VISCA.payload(.preset(.clear, -1)))
        try verify(.inquiry(.panTilt), [0x81, 9, 6, 0x12, 0xFF], inquiry: true)
        try verify(.inquiry(.zoom), [0x81, 9, 4, 0x47, 0xFF], inquiry: true)
    }

    func testReplyHeaderNibblesSignedPositionsAndStatus() throws {
        let pan = Data([1, 0x11, 0, 11, 0xFE, 0xDC, 0xBA, 0x98,
                        0x90, 0x50, 15, 15, 14, 0, 1, 2, 3, 4, 0xFF])
        let reply = try VISCA.decode(pan, hasHeader: true)
        XCTAssertEqual(reply.sequence, 0xFEDC_BA98)
        XCTAssertEqual(reply.response, .panTilt(pan: -32, tilt: 0x1234))
        XCTAssertEqual(try VISCA.decode(Data([0x90, 0x50, 1, 15, 14, 8, 0xFF])).response, .zoom(0x1FE8))
        XCTAssertEqual(try VISCA.decode(Data([0x90, 0x41, 0xFF])).response, .acknowledgement(socket: 1))
        XCTAssertEqual(try VISCA.decode(Data([0x90, 0x52, 0xFF])).response, .completion(socket: 2))
        XCTAssertEqual(try VISCA.decode(Data([0x90, 0x60, 2, 0xFF])).response, .error(socket: 0, code: 2))
    }

    func testRejectMalformedRepliesAndRecoverTCPFragments() throws {
        for bytes: [UInt8] in [[], [0x90], [0x90, 0x50, 1], [0x80, 0x50, 0xFF],
                               [0x90, 0x50, 0x10, 0, 0, 0, 0xFF], [0x90, 0x51, 0, 1, 2, 3, 0xFF]] {
            XCTAssertThrowsError(try VISCA.decode(Data(bytes)))
        }
        XCTAssertThrowsError(try VISCA.decode(Data([1, 17, 0, 7, 0, 0, 0, 0, 144, 65, 255]), hasHeader: true))
        var parser = VISCAStreamDecoder()
        XCTAssertTrue(parser.append(Data([1, 0x90, 0x41])).isEmpty)
        XCTAssertEqual(parser.append(Data([255, 144, 81, 255, 144, 80, 1])),
                       [Data([144, 65, 255]), Data([144, 81, 255])])
        XCTAssertEqual(parser.append(Data([2, 3, 4, 255])), [Data([144, 80, 1, 2, 3, 4, 255])])
        XCTAssertTrue(parser.append(Data(repeating: 0, count: 2048)).isEmpty)
    }
}
