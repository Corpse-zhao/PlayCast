import Foundation

/// PlayCast 增量：BLE 寄存器读取探针。
///
/// 背景：九号读寄存器没有公开的原生帧格式。NinebotEnhance 的做法是往
/// 九号出行 App 的命令配置表注入 `("read", index, width=2)` 条目，由 App
/// 按车型配置动态组帧——所以我们无法离线推出 dst/command/index。
///
/// 本模块在已认证的 BLE 会话上逐个尝试候选帧布局，记录哪些组合有回包，
/// 让用户在车上导出日志后一次性确定真实格式。所有候选都是**只读读取**，
/// 不含任何写寄存器/控车指令。

// MARK: - 候选帧布局

public struct TelemetryProbeCandidate: Sendable, Equatable {
    public let name: String
    public let destination: UInt8
    public let command: UInt8
    public let index: UInt8
    /// payload 生成器：按寄存器 16 位地址构造
    public let payloadBuilder: @Sendable (UInt16) -> Data

    public init(name: String, destination: UInt8, command: UInt8, index: UInt8,
                payloadBuilder: @escaping @Sendable (UInt16) -> Data) {
        self.name = name
        self.destination = destination
        self.command = command
        self.index = index
        self.payloadBuilder = payloadBuilder
    }

    /// 已知车辆会话使用的板号：0x04 = BMS/主控认证板，0x23 = 仪表板。
    /// 候选只覆盖这两块板，避免扫 ecu/mcu 触发异常。
    public static let candidates: [TelemetryProbeCandidate] = {
        var list: [TelemetryProbeCandidate] = []
        // 布局 A：payload = [0x01, addrHi, addrLo]（板类型 1 + 16 位索引）
        for dst: UInt8 in [0x04, 0x23] {
            for cmd: UInt8 in [0x01, 0x03, 0x51] {
                list.append(TelemetryProbeCandidate(
                    name: "A dst=\(hex(dst)) cmd=\(hex(cmd)) [01,hi,lo]",
                    destination: dst, command: cmd, index: 0,
                    payloadBuilder: { addr in
                        Data([0x01, UInt8(truncatingIfNeeded: addr >> 8), UInt8(truncatingIfNeeded: addr)])
                    }))
            }
        }
        // 布局 B：payload = [addrHi, addrLo]（裸 16 位索引）
        for dst: UInt8 in [0x04, 0x23] {
            for cmd: UInt8 in [0x01, 0x03, 0x51] {
                list.append(TelemetryProbeCandidate(
                    name: "B dst=\(hex(dst)) cmd=\(hex(cmd)) [hi,lo]",
                    destination: dst, command: cmd, index: 0,
                    payloadBuilder: { addr in
                        Data([UInt8(truncatingIfNeeded: addr >> 8), UInt8(truncatingIfNeeded: addr)])
                    }))
            }
        }
        // 布局 C：地址放在 index，payload 为空
        for dst: UInt8 in [0x04, 0x23] {
            for cmd: UInt8 in [0x01, 0x03, 0x51] {
                list.append(TelemetryProbeCandidate(
                    name: "C dst=\(hex(dst)) cmd=\(hex(cmd)) index=addr",
                    destination: dst, command: cmd, index: 0,
                    payloadBuilder: { _ in Data() }))
            }
        }
        return list
    }()

    private static func hex(_ v: UInt8) -> String {
        String(format: "%02X", v)
    }

    /// 闭包字段无法自动合成 Equatable，只比较决定帧布局的元数据。
    public static func == (lhs: TelemetryProbeCandidate, rhs: TelemetryProbeCandidate) -> Bool {
        lhs.name == rhs.name && lhs.destination == rhs.destination &&
        lhs.command == rhs.command && lhs.index == rhs.index
    }
}

// MARK: - 探针结果

public struct TelemetryProbeResult: Sendable, Equatable {
    public let candidateName: String
    public let registerName: String
    public let queryHex: String
    public let responseHex: String?
    public let parsedValue: Double?
    public let timestamp: Date

    public init(candidateName: String, registerName: String, queryHex: String,
                responseHex: String?, parsedValue: Double?, timestamp: Date = Date()) {
        self.candidateName = candidateName
        self.registerName = registerName
        self.queryHex = queryHex
        self.responseHex = responseHex
        self.parsedValue = parsedValue
        self.timestamp = timestamp
    }

    /// 导出给用户的单行日志，可直接粘贴回来给我分析。
    public var logLine: String {
        let response = responseHex ?? "none"
        let value = parsedValue.map { String(format: "%.4f", $0) } ?? "nil"
        return "PROBE \(candidateName) reg=\(registerName) tx=\(queryHex) rx=\(response) parsed=\(value)"
    }
}

/// 探针状态机：依次发候选帧、收集回包。
/// 实际收发由 NinebotVehicleConnection 驱动，本类只负责安排顺序与记录。
public struct TelemetryProbePlanner: Sendable {

    public let registers: [TelemetryRegister]
    public let candidates: [TelemetryProbeCandidate]

    public init(registers: [TelemetryRegister] = VehicleRegisters.all,
                candidates: [TelemetryProbeCandidate] = TelemetryProbeCandidate.candidates) {
        self.registers = registers
        self.candidates = candidates
    }

    public var totalSteps: Int { registers.count * candidates.count }

    /// 生成第 n 步要发的查询。index 布局（C）会把地址写进 index。
    public func query(at step: Int) -> (candidate: TelemetryProbeCandidate,
                                        register: TelemetryRegister,
                                        index: UInt8,
                                        payload: Data)? {
        guard step >= 0, step < totalSteps else { return nil }
        let regIndex = step / candidates.count
        let candidateIndex = step % candidates.count
        let reg = registers[regIndex]
        let candidate = candidates[candidateIndex]
        let effectiveIndex: UInt8

        if candidate.name.hasPrefix("C ") {
            effectiveIndex = UInt8(truncatingIfNeeded: reg.address)
        } else {
            effectiveIndex = candidate.index
        }

        return (candidate, reg, effectiveIndex, candidate.payloadBuilder(reg.address))
    }

    public static func hexString(_ data: Data) -> String {
        [UInt8](data).map { String(format: "%02X", $0) }.joined()
    }
}
