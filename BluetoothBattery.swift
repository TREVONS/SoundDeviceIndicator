// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOBluetooth

/// 读取已配对蓝牙设备的电量。
///
/// 数据来源是 IOBluetooth 的私有方法（batteryPercentSingle / Left / Right / Combined），
/// Apple 未公开，App Store 审核会拒绝；本项目为 ad-hoc 签名 + GitHub 分发，不受影响。
/// 读不到时返回空片段，调用方应静默不显示，绝不报错。
///
/// 需要 Info.plist 中的 NSBluetoothAlwaysUsageDescription，否则读取配对列表会触发 TCC 崩溃。
enum BluetoothBattery {
    /// 单个设备的一次电量快照。
    /// 私有方法返回 unsigned char（0...100），0 表示「设备不上报」而非 0% 电量。
    struct Snapshot {
        let single: Int?
        let left: Int?
        let right: Int?
        let combined: Int?

        /// 菜单中要显示的电量片段：(前缀, 百分比)。
        /// 左右耳都有数据时分别展示；抓不到左右时只显示一个百分比
        /// （单值优先，其次充电盒，再退到仅有的单侧）。
        var displayParts: [(label: String, level: Int)] {
            let l = valid(left)
            let r = valid(right)
            if let l, let r {
                return [("左", l), ("右", r)]
            }
            if let single = valid(single) { return [("", single)] }
            if let combined = valid(combined) { return [("", combined)] }
            if let l { return [("", l)] }
            if let r { return [("", r)] }
            return []
        }

        var hasBattery: Bool { !displayParts.isEmpty }

        private func valid(_ raw: Int?) -> Int? {
            guard let raw, raw > 0, raw <= 100 else { return nil }
            return raw
        }
    }

    /// 读取所有已配对设备的电量，按设备名索引。
    /// 每次菜单弹出调用一次即可——IOBluetooth 的读取是本地内存查询，开销极小。
    static func snapshotByDeviceName() -> [String: Snapshot] {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var result: [String: Snapshot] = [:]
        for device in devices {
            guard let name = device.name, !name.isEmpty else { continue }
            let snap = Snapshot(
                single: readPercent(device, "batteryPercentSingle"),
                left: readPercent(device, "batteryPercentLeft"),
                right: readPercent(device, "batteryPercentRight"),
                combined: readPercent(device, "batteryPercentCombined")
            )
            // 只有真的读到至少一个电量值才记录，避免空快照占位
            if snap.hasBattery {
                result[name] = snap
            }
        }
        return result
    }

    /// 用 ObjC runtime 调用私有方法，按方法签名动态取返回值。
    /// 私有 API 在不同 macOS 版本可能签名不同（返回 int 或 NSNumber），这里都兼容。
    private static func readPercent(_ object: AnyObject, _ selectorName: String) -> Int? {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return nil }
        let implementation = method_getImplementation(method)

        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: 32)
        defer { buffer.deallocate() }
        method_getReturnType(method, buffer, 32)
        let returnType = String(cString: buffer)

        var value: Int?
        if ["c", "C", "s", "S", "i", "I", "l", "L", "q", "Q", "B"].contains(returnType) {
            typealias IntegerGetter = @convention(c) (AnyObject, Selector) -> Int
            value = unsafeBitCast(implementation, to: IntegerGetter.self)(object, selector)
        } else if returnType.hasPrefix("@") {
            typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
            if let raw = unsafeBitCast(implementation, to: ObjectGetter.self)(object, selector)?
                .takeUnretainedValue() {
                if let number = raw as? NSNumber {
                    value = number.intValue
                } else if let string = raw as? String {
                    value = Int(string)
                }
            }
        }
        return value
    }
}
