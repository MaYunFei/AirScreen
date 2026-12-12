import Foundation
import XCTest
@testable import AirScreenCore

final class CoreTests: XCTestCase {
    func testUnicodeServiceNameAndPIN() throws {
        XCTAssertEqual(try ReceiverSettings.validName("  会议室  "), "会议室")
        XCTAssertThrowsError(try ReceiverSettings.validName(String(repeating: "中", count: 17)))
        XCTAssertThrowsError(try ReceiverSettings.validName("A\nB"))
        XCTAssertThrowsError(try ReceiverSettings.validName("-n"))
        XCTAssertEqual(try ReceiverSettings.validPIN("0092"), "0092")
        XCTAssertThrowsError(try ReceiverSettings.validPIN("１２３４"))
    }
    func testIdentitySurvivesRenameAndReload() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var config = ReceiverSettings.load(from: defaults, host: String(repeating: "中", count: 100))
        XCTAssertLessThanOrEqual(config.name.utf8.count, 50)
        let id = config.airPlayID
        config.name = "房间"
        config.save(to: defaults)
        let result = ReceiverSettings.load(from: defaults, host: "Other")
        XCTAssertEqual(result.name, "房间")
        XCTAssertEqual(result.airPlayID, id)
        XCTAssertEqual(UInt8(id.prefix(2), radix: 16)! & 3, 2)
    }
    func testFrameBoundsAndTruncation() throws {
        let pipe = Pipe()
        var data = Data([86,0,0,0,0,0,0,3,0,0,0,0,0,0,0,99,1,2,3])
        data.append(contentsOf: [65,8,0,0,0,0,0,2,0,0,0,0,0,0,0,0,1])
        try pipe.fileHandleForWriting.write(contentsOf: data)
        try pipe.fileHandleForWriting.close()
        let reader = FrameReader(pipe.fileHandleForReading)
        let first = try XCTUnwrap(reader.next())
        XCTAssertEqual(first.timestamp, 99)
        XCTAssertEqual(first.data, Data([1,2,3]))
        XCTAssertThrowsError(try reader.next())
    }
}
