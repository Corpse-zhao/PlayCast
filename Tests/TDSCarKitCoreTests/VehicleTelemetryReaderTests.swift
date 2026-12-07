import XCTest
@testable import TDSCarKitCore

final class VehicleTelemetryReaderTests: XCTestCase {

    func testQueryPayloadIsReadOnly() {
        let p = VehicleRegisters.speed.queryPayload
        XCTAssertEqual([UInt8](p), [0x01, 0x00, 0x01])
        XCTAssertEqual([UInt8](VehicleRegisters.voltage.queryPayload), [0x01, 0x00, 0xB1])
    }

    func testParseSpeedLittleEndian() throws {
        // 0x0001 / raw=1234 (=123.4 km/h, rSpeed 单位 0.1)
        let payload = Data([0x01, 0x00, 0xD2, 0x04])
        let parsed = try VehicleTelemetryParser().parse(payload: payload)
        XCTAssertEqual(parsed.address, 0x0001)
        XCTAssertEqual(parsed.value, 1234)

        var snap = VehicleTelemetry()
        XCTAssertTrue(VehicleTelemetryParser().apply(
            address: parsed.address, raw: parsed.value, to: &snap))
        XCTAssertEqual(snap.speedKmh!, 123.4, accuracy: 0.0001)
        XCTAssertNotNil(snap.lastUpdate)
    }

    func testParseVoltageAndPower() throws {
        let parser = VehicleTelemetryParser()
        var snap = VehicleTelemetry()

        // voltage 0x00B1, raw=7910 → 79.10 V
        let v = try parser.parse(payload: Data([0xB1, 0x00, 0xE6, 0x1E]))
        parser.apply(address: v.address, raw: v.value, to: &snap)
        XCTAssertEqual(snap.voltage!, 79.10, accuracy: 0.0001)

        // power 0x0002, raw=2500 → 2500 W
        let p = try parser.parse(payload: Data([0x02, 0x00, 0xC4, 0x09]))
        parser.apply(address: p.address, raw: p.value, to: &snap)
        XCTAssertEqual(snap.powerW!, 2500)
    }

    func testNegativePowerRecovery() throws {
        // raw 0xFC18 = -1000 W，rPower 有符号 16 位
        let parsed = try VehicleTelemetryParser().parse(payload: Data([0x02, 0x00, 0x18, 0xFC]))
        XCTAssertEqual(parsed.value, -1000)
        var snap = VehicleTelemetry()
        VehicleTelemetryParser().apply(address: parsed.address, raw: parsed.value, to: &snap)
        XCTAssertEqual(snap.powerW!, -1000)
    }

    func testMalformed() {
        XCTAssertThrowsError(try VehicleTelemetryParser().parse(payload: Data([0x01]))) {
            XCTAssertEqual($0 as? TelemetryParseError, .malformedResponse)
        }
    }

    func testUnknownRegisterIgnored() {
        var snap = VehicleTelemetry()
        XCTAssertFalse(VehicleTelemetryParser().apply(address: 0xDEAD, raw: 1, to: &snap))
        XCTAssertFalse(snap.hasAnyValue)
    }
}
