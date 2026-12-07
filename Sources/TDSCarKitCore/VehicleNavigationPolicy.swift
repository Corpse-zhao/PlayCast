import Foundation

enum VehicleNavigationPolicy {
    /// 探针模式：显式开启后，只允许一组白名单只读查询帧。
    /// 默认 false，正常投屏流程完全不受影响。
    static var probeEnabled = false

    static func permits(_ frame: VehicleBLEFrame, pairing: Bool, authenticated: Bool, wantsNavigation: Bool) -> Bool {
        guard frame.src == 0x3e else { return false }

        // 探针帧优先级最高：仅在显式开启 + 已认证时放行白名单读取。
        // 0x01/0x03/0x51 是候选只读命令，绝不含 0x5C/0x5D/0x71 等写入或控制指令。
        if probeEnabled && authenticated {
            let readCommands: Set<UInt8> = [0x01, 0x03, 0x51]
            if readCommands.contains(frame.command),
               frame.dst == 0x04 || frame.dst == 0x23,
               frame.payload.count <= 8 {
                return true
            }
        }

        switch (frame.dst, frame.command, frame.index) {
        case (0x04, 0x5b, 0):
            return !authenticated && frame.payload.isEmpty
        case (0x04, 0x5c, 0):
            return pairing && !authenticated && frame.payload.count == 32
        case (0x04, 0x5d, 0):
            return !authenticated && (1...64).contains(frame.payload.count)
        case (0x23, 0x71, 0):
            return authenticated && frame.payload == Data([wantsNavigation ? 1 : 0])
        case (0x23, 0x71, 0x30):
            return authenticated && wantsNavigation && frame.payload == Data([1])
        case (0x23, 0x71, 0xff):
            return authenticated && !wantsNavigation && frame.payload.isEmpty
        default:
            return false
        }
    }

    static func isNavigationStartAcknowledgement(_ frame: VehicleBLEFrame) -> Bool {
        frame.src == 0x23 && frame.dst == 0x3e && frame.command == 0x71 && frame.index == 0
            && (frame.payload.isEmpty || frame.payload == Data([0]) || frame.payload == Data([1]))
    }
}
