import XCTest
@testable import TDSCarKitCore

final class TelemetryProbeTests: XCTestCase {

    func testCandidateCount() {
        XCTAssertEqual(TelemetryProbeCandidate.candidates.count, 18) // 2 dst × 3 cmd × 3 layout
    }

    func testPlannerCoversAllPairs() {
        let planner = TelemetryProbePlanner()
        XCTAssertEqual(planner.totalSteps, VehicleRegisters.all.count * 18)

        let first = planner.query(at: 0)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.register.name, "speed")
        XCTAssertEqual(TelemetryProbePlanner.hexString(first?.payload ?? Data()), "010001")

        let last = planner.query(at: planner.totalSteps - 1)
        XCTAssertEqual(last?.register.name, "odometer")
        XCTAssertTrue(last?.candidate.name.hasPrefix("C ") ?? false)
    }

    func testLayoutCUsesAddressAsIndex() {
        let planner = TelemetryProbePlanner()
        // 第 3 个候选是布局 C 的第一条（每个寄存器 18 个候选，C 从 12 开始）
        let step = 12
        let q = planner.query(at: step)
        XCTAssertNotNil(q)
        XCTAssertTrue(q!.candidate.name.hasPrefix("C "))
        XCTAssertEqual(q!.index, UInt8(truncatingIfNeeded: VehicleRegisters.speed.address))
        XCTAssertEqual(q!.payload.count, 0)
    }

    func testQueryAtOutOfRangeReturnsNil() {
        let planner = TelemetryProbePlanner()
        XCTAssertNil(planner.query(at: -1))
        XCTAssertNil(planner.query(at: planner.totalSteps))
    }

    func testLogLineFormat() {
        let result = TelemetryProbeResult(
            candidateName: "A dst=04 cmd=01 [01,hi,lo]",
            registerName: "speed",
            queryHex: "5AA5033E04010003010001",
            responseHex: "5AA50404033E010001D204",
            parsedValue: 12.34
        )
        let line = result.logLine
        XCTAssertTrue(line.hasPrefix("PROBE "))
        XCTAssertTrue(line.contains("reg=speed"))
        XCTAssertTrue(line.contains("parsed=12.3400"))
    }

    func testAllCandidatesAreReadOnly() {
        // 候选只覆盖 0x01/0x03/0x51，这些在探针里都用作读取；
        // 不含 0x5C（写密钥）、0x71（导航控制）等任何已知写入指令。
        for c in TelemetryProbeCandidate.candidates {
            XCTAssertFalse([0x5C, 0x5D, 0x71].contains(c.command))
            XCTAssertTrue([0x01, 0x03, 0x51].contains(c.command))
        }
    }

    func testPolicyGate() {
        let original = VehicleNavigationPolicy.probeEnabled
        defer { VehicleNavigationPolicy.probeEnabled = original }

        let read = VehicleBLEFrame(src: 0x3e, dst: 0x04, command: 0x01,
                                   index: 0, payload: Data([0x01, 0x00, 0x01]))
        let write = VehicleBLEFrame(src: 0x3e, dst: 0x04, command: 0x5c,
                                    index: 0, payload: Data(repeating: 0, count: 32))

        VehicleNavigationPolicy.probeEnabled = false
        XCTAssertFalse(VehicleNavigationPolicy.permits(read, pairing: false,
                                                       authenticated: true, wantsNavigation: false))

        VehicleNavigationPolicy.probeEnabled = true
        XCTAssertTrue(VehicleNavigationPolicy.permits(read, pairing: false,
                                                      authenticated: true, wantsNavigation: false))
        XCTAssertFalse(VehicleNavigationPolicy.permits(read, pairing: false,
                                                       authenticated: false, wantsNavigation: false))
        // 已认证时探针分支先跑，但 0x5C 不在只读白名单，必须继续走到默认拒绝
        XCTAssertFalse(VehicleNavigationPolicy.permits(write, pairing: false,
                                                       authenticated: true, wantsNavigation: false))
    }
}
