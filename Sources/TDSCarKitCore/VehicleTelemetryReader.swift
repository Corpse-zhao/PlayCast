import Foundation

/// PlayCast 增量：在 CarWithin 已认证的九号 BLE 会话上读取车辆实时寄存器。
/// 帧格式沿用 VehicleBLEFrame（5A A5），加密沿用 V2Crypto，本文件只负责
/// 「构造只读查询 → 解析回包 → 输出快照」，不发送任何控车指令。
///
/// 寄存器地址来自社区协议文档（NinebotEnhance / ha-ninebot），每条标注
/// 是否已实车验证。未验证的字段在 UI 里显示为 "--" 而非编造数值。

// MARK: - 遥测快照

public struct VehicleTelemetry: Sendable, Equatable {
    public var speedKmh: Double?
    public var powerW: Double?
    public var gear: Int?
    public var voltage: Double?
    public var batteryPercent: Double?
    public var remainingRangeKm: Double?
    public var outsideTempC: Double?
    public var odometerKm: Double?
    public var lastUpdate: Date?

    public init() {}

    /// 全部字段无值时为 false，UI 用它决定是否显示"等待实车数据"。
    public var hasAnyValue: Bool {
        speedKmh != nil || powerW != nil || gear != nil || voltage != nil ||
        batteryPercent != nil || remainingRangeKm != nil || outsideTempC != nil
    }
}

// MARK: - 寄存器定义

public struct TelemetryRegister: Sendable, Equatable {
    public let name: String
    public let address: UInt16
    /// 解析比例：raw * scale + offset
    public let scale: Double
    public let offset: Double
    /// 字节宽度（1/2/4）
    public let width: Int
    /// 是否按有符号解析（rPower 为有符号 16 位，回收时为负）
    public let signed: Bool
    /// 是否已实车核对比例；未核对的字段仍解析，但 UI 可标记待校准
    public let verified: Bool

    public init(name: String, address: UInt16, scale: Double, offset: Double = 0,
                width: Int = 2, signed: Bool = false, verified: Bool = false) {
        self.name = name
        self.address = address
        self.scale = scale
        self.offset = offset
        self.width = width
        self.signed = signed
        self.verified = verified
    }

    /// 只读查询指令 payload：板类型 0x01 + 索引 2 字节。
    /// 与 NinebotEnhance 的 rSpeed/rPower 读取一致，只读、不写。
    public var queryPayload: Data {
        Data([0x01, UInt8(truncatingIfNeeded: address >> 8), UInt8(truncatingIfNeeded: address)])
    }
}

public enum VehicleRegisters {
    /// 车速：rSpeed，NinebotEnhance 源码确认 0.1 km/h per unit
    public static let speed = TelemetryRegister(
        name: "speed", address: 0x0001, scale: 0.1, verified: true)
    /// 电机功率：rPower，有符号 16 位，>32767 表示动能回收（源码确认）
    public static let power = TelemetryRegister(
        name: "power", address: 0x0002, scale: 1, signed: true, verified: true)
    /// 档位：0x01:0x09
    public static let gear = TelemetryRegister(
        name: "gear", address: 0x0009, scale: 1, width: 1, verified: false)
    /// 总线电压：rVrlaVoltage(177)，10 mV per unit（NinebotEnhance 已核对寄存器号）
    public static let voltage = TelemetryRegister(
        name: "voltage", address: 0x00B1, scale: 0.01, verified: true)
    /// 电量：0x25
    public static let battery = TelemetryRegister(
        name: "battery", address: 0x0025, scale: 1, verified: false)
    /// 剩余续航：0xAF 动态精准模式
    public static let range = TelemetryRegister(
        name: "range", address: 0x00AF, scale: 1, verified: false)
    /// 总里程
    public static let odometer = TelemetryRegister(
        name: "odometer", address: 0x0035, scale: 0.001, width: 4, verified: false)

    public static let all: [TelemetryRegister] = [
        speed, power, gear, voltage, battery, range, odometer
    ]
}

// MARK: - 解析器

public enum TelemetryParseError: Error, LocalizedError, Equatable {
    case malformedResponse
    case unexpectedIndex(UInt16)
    case invalidValue

    public var errorDescription: String? {
        switch self {
        case .malformedResponse: return "车辆遥测回包格式不正确"
        case .unexpectedIndex(let i): return "车辆遥测回包索引不匹配: 0x\(String(format: "%04X", i))"
        case .invalidValue: return "车辆遥测数值无效"
        }
    }
}

/// 无状态解析器，可在 macOS 上离线用录制的 BLE 帧做单元测试。
public struct VehicleTelemetryParser: Sendable {

    public init() {}

    /// 解析一条 0x5A 帧的 payload。
    /// 预期布局：[indexLo, indexHi, valueBytes...]（指令回包约定，需实车抓包确认）。
    public func parse(payload: Data) throws -> (address: UInt16, value: Double) {
        guard payload.count >= 3 else { throw TelemetryParseError.malformedResponse }
        let bytes = [UInt8](payload)
        let address = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        let valueBytes = Array(bytes.dropFirst(2))
        guard !valueBytes.isEmpty, valueBytes.count <= 4 else {
            throw TelemetryParseError.invalidValue
        }
        var raw: UInt64 = 0
        for (i, b) in valueBytes.enumerated() {
            raw |= UInt64(b) << (8 * i)   // 小端
        }

        // 有符号字段按实际字节数符号扩展。
        // rPower 是 16 位有符号：0xFC18 (-1000 W) 不能读成 64536。
        if let reg = VehicleRegisters.all.first(where: { $0.address == address }), reg.signed {
            switch valueBytes.count {
            case 1:
                return (address, Double(Int8(bitPattern: UInt8(truncatingIfNeeded: raw))))
            case 2:
                return (address, Double(Int16(bitPattern: UInt16(truncatingIfNeeded: raw))))
            case 4:
                return (address, Double(Int32(bitPattern: UInt32(truncatingIfNeeded: raw))))
            default:
                break
            }
        }
        return (address, Double(raw))
    }

    /// 把解析结果写入快照。返回是否命中了已知寄存器。
    @discardableResult
    public func apply(address: UInt16, raw: Double, to snapshot: inout VehicleTelemetry) -> Bool {
        guard let reg = VehicleRegisters.all.first(where: { $0.address == address }) else { return false }
        let value = raw * reg.scale + reg.offset
        switch reg.name {
        case "speed": snapshot.speedKmh = value
        case "power": snapshot.powerW = value
        case "gear": snapshot.gear = Int(value)
        case "voltage": snapshot.voltage = value
        case "battery": snapshot.batteryPercent = value
        case "range": snapshot.remainingRangeKm = value
        case "odometer": snapshot.odometerKm = value
        default: break
        }
        snapshot.lastUpdate = Date()
        return true
    }
}
