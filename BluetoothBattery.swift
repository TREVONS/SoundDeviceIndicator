// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOBluetooth

/// 读取已配对蓝牙设备的电量。
///
/// 数据来源是 IOBluetooth 的私有方法（batteryPercentSingle / Left / Right / Combined），
/// Apple 未公开，App Store 审核会拒绝；本项目为 ad-hoc 签名 + GitHub 分发，不受影响。
/// 读不到时返回 nil，调用方应静默不显示，绝不弹权限、不报错。
///
/// 全程不使用 CoreBluetooth，因此不需要蓝牙权限（TCC）弹窗——
/// IOBluetoothDevice.pairedDevices() 读的是 Classic 蓝牙配对列表，无需用户授权。
enum BluetoothBattery {
    /// 单个设备的一次电量快照。
    struct Snapshot {
        let single: Int?
        let left: Int?
        let right: Int?
        let combined: Int?

        /// 合并成一个总电量：取所有有效值里的最小值。
        /// AirPods 会同时给出左右耳与充电盒，最小值能反映「哪块最先没电」。
        /// 单一设备（如 soundcore C50i）只有 single 有值，直接返回它。
        var level: Int? {
            let values = [single, left, right, combined].compactMap { $0 }
                .filter { $0 > 0 && $0 <= 100 }
            return values.min()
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
            if snap.level != nil {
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
