// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import CoreAudio

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var deviceMenu: NSMenu!
    
    // MARK: - State
    var currentOutputDevice: AudioDeviceID?
    var currentInputDevice: AudioDeviceID?
    var outputDeviceName: String = ""
    var inputDeviceName: String = ""
    var outputIsBluetooth: Bool = false
    var inputIsBluetooth: Bool = false
    var outputDevices: [(id: AudioDeviceID, name: String, isBluetooth: Bool)] = []
    var inputDevices: [(id: AudioDeviceID, name: String, isBluetooth: Bool)] = []
    
    /// 防止事件风暴的节流任务
    private var pendingRefresh: DispatchWorkItem?
    
    /// macOS 切换默认输出设备时系统会自动把输入也切到同一设备上（HFP 行为）。
    /// 记录用户真正选择的输入设备，用于事后还原。
    private var lastUserChosenInput: AudioDeviceID?
    private var pendingFixup: DispatchWorkItem?
    private var restoringInput = false
    
    // MARK: - Lifecycle
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        refreshDevices()
        buildDeviceMenu()
        setupAudioListener()
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        removeAudioListener()
    }
    
    // MARK: - Status Bar
    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()
    }
    
    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        
        // 每次更新图标前确保读到最新的系统默认输出设备
        if let dev = AudioUtils.getCurrentOutputDevice() {
            currentOutputDevice = dev
            outputDeviceName = getDeviceName(for: dev)
            outputIsBluetooth = AudioUtils.isBluetooth(for: dev)
        }
        
        // 图标只看输出设备：蓝牙 → 蓝色天线，本机 → 橙色扬声器
        let symbolName = outputIsBluetooth ? "antenna.radiowaves.left.and.right" : "speaker.wave.2"
        let color: NSColor = outputIsBluetooth ? .systemBlue : .systemOrange
        
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [color]))
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            image.isTemplate = false
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = outputIsBluetooth ? "BT" : "OUT"
        }
        
        button.toolTip = "输出: \(outputDeviceName)"
    }
    
    // MARK: - Device Menu
    private func buildDeviceMenu() {
        deviceMenu = NSMenu(title: "Sound Device Indicator")
        deviceMenu.delegate = self
        populateMenu(deviceMenu)
        statusItem.menu = deviceMenu
    }
    
    /// 向指定菜单填充所有条目
    private func populateMenu(_ menu: NSMenu) {
        
        // Current output device info
        let curInfo = NSMenuItem(title: "当前输出: \(outputDeviceName)", action: nil, keyEquivalent: "")
        curInfo.isEnabled = false
        menu.addItem(curInfo)
        menu.addItem(NSMenuItem.separator())
        
        // Output devices header
        let outputHeader = NSMenuItem(title: "🔊 输出设备:", action: nil, keyEquivalent: "")
        outputHeader.attributedTitle = makeAttributedString("🔊 输出设备:", color: .systemGray)
        outputHeader.isEnabled = false
        menu.addItem(outputHeader)
        
        for (id, name, isBluetooth) in outputDevices {
            let isSelected = id == currentOutputDevice
            let prefix = isSelected ? "✓ " : "   "
            let btTag = isBluetooth ? " [蓝牙]" : " [本机]"
            let itemTitle = "\(prefix)\(name)\(btTag)"
            let menuItem = NSMenuItem(title: itemTitle, action: #selector(selectOutputDevice(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = NSNumber(value: id)
            if !isSelected {
                menuItem.attributedTitle = makeAttributedString(itemTitle, color: .secondaryLabelColor)
            }
            menu.addItem(menuItem)
        }
        
        if outputDevices.isEmpty {
            menu.addItem(withTitle: "  未找到输出设备", action: nil, keyEquivalent: "")
        }
        
        menu.addItem(NSMenuItem.separator())
        
        // Input devices header
        let inputHeader = NSMenuItem(title: "🎤 输入设备:", action: nil, keyEquivalent: "")
        inputHeader.attributedTitle = makeAttributedString("🎤 输入设备:", color: .systemGray)
        inputHeader.isEnabled = false
        menu.addItem(inputHeader)
        
        for (id, name, isBluetooth) in inputDevices {
            let isSelected = id == currentInputDevice
            let prefix = isSelected ? "✓ " : "   "
            let btTag = isBluetooth ? " [蓝牙]" : " [本机]"
            let itemTitle = "\(prefix)\(name)\(btTag)"
            let menuItem = NSMenuItem(title: itemTitle, action: #selector(selectInputDevice(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = NSNumber(value: id)
            if !isSelected {
                menuItem.attributedTitle = makeAttributedString(itemTitle, color: .secondaryLabelColor)
            }
            menu.addItem(menuItem)
        }
        
        if inputDevices.isEmpty {
            menu.addItem(withTitle: "  未找到输入设备", action: nil, keyEquivalent: "")
        }
        
        menu.addItem(NSMenuItem.separator())
        
        // Quit
        let quitItem = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }
    
    private func makeAttributedString(_ text: String, color: NSColor) -> NSAttributedString {
        return NSAttributedString(string: text, attributes: [.foregroundColor: color])
    }
    
    // MARK: - NSMenuDelegate
    /// 每次菜单即将弹出：同步重读系统当前设备并填充条目，保证打开即准确。
    /// 注意：menuNeedsUpdate 正是 AppKit 设计的"弹空前更新条目"时机，直接操作即可，
    /// 绝不能在其它时机（如点击条目时）修改正在 tracking 的菜单，否则左键失效。
    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            guard menu === self.deviceMenu else { return }
            self.refreshDevices()
            self.updateStatusIcon()
            menu.removeAllItems()
            self.populateMenu(menu)
        }
    }
    
    // MARK: - Actions
    @objc private func selectOutputDevice(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let deviceID = AudioDeviceID(num.uint32Value)
        // 记住用户真正想要的输入设备（之后若被系统连带改掉，就还原成它）
        lastUserChosenInput = currentInputDevice ?? AudioUtils.getCurrentInputDevice()
        AudioUtils.setSystemOutputDevice(deviceID)
        // 立即用新设备更新图标（菜单条目将在下次弹出时由 menuNeedsUpdate 重建）
        currentOutputDevice = deviceID
        outputDeviceName = getDeviceName(for: deviceID)
        outputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        updateStatusIcon()
        // 系统切换默认设备有延迟，稍后校准并还原被连带改掉的输入
        scheduleFixup(after: 0.6)
        scheduleFixup(after: 1.5)
    }
    
    @objc private func selectInputDevice(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let deviceID = AudioDeviceID(num.uint32Value)
        lastUserChosenInput = deviceID
        AudioUtils.setSystemInputDevice(deviceID)
        currentInputDevice = deviceID
        inputDeviceName = getDeviceName(for: deviceID)
        inputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        scheduleRefresh(after: 0.8)
    }
    
    /// 刷新状态 + 把被系统连带改掉的默认输入还原为用户上次选择的输入设备
    private func fixupInputIfNeeded() {
        refreshDevices()
        updateStatusIcon()
        guard let want = lastUserChosenInput, !restoringInput else { return }
        if let actual = AudioUtils.getCurrentInputDevice(), actual != want,
           inputDevices.contains(where: { $0.id == want }) {
            restoringInput = true
            AudioUtils.setSystemInputDevice(want)
            currentInputDevice = want
            inputDeviceName = getDeviceName(for: want)
            inputIsBluetooth = AudioUtils.isBluetooth(for: want)
            // 还原本身也会触发事件，放开锁并再确认一次
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.restoringInput = false
            }
        }
    }
    
    private func scheduleFixup(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            self?.fixupInputIfNeeded()
        }
        pendingFixup?.cancel()
        pendingFixup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    
    // MARK: - Refresh with throttle & settle delay
    /// macOS 在设备插拔/蓝牙连接时会自动切换默认设备，但属性更新是异步的。
    /// 事件到达后先快速刷新，再延迟补一次“稳定值”刷新，避免读到旧设备。
    private func scheduleRefresh(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshDevices()
            self.updateStatusIcon()
            // 菜单若正打开则不重建（避免打断用户操作），下次打开自然最新
        }
        pendingRefresh?.cancel()
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    
    // MARK: - Device Name
    private func getDeviceName(for deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &unmanagedName)
        if status == noErr, let name = unmanagedName?.takeUnretainedValue() {
            return name as String
        }
        return "未知设备"
    }
    
    // MARK: - Audio Device Discovery
    private func refreshDevices() {
        var deviceList = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                       &deviceList, 0, nil, &size)
        
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                   &deviceList, 0, nil, &size, &devices)
        
        var output: [(id: AudioDeviceID, name: String, isBluetooth: Bool)] = []
        var input: [(id: AudioDeviceID, name: String, isBluetooth: Bool)] = []
        
        for deviceID in devices {
            // Check output streams
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(deviceID, &outAddr, 0, nil, &streamSize) == noErr && streamSize > 0 {
                let n = Int(streamSize) / MemoryLayout<AudioObjectID>.size
                var streams = [AudioObjectID](repeating: 0, count: n)
                AudioObjectGetPropertyData(deviceID, &outAddr, 0, nil, &streamSize, &streams)
                if !streams.isEmpty {
                    output.append((deviceID, getDeviceName(for: deviceID), AudioUtils.isBluetooth(for: deviceID)))
                }
            }
            
            // Check input streams
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            streamSize = 0
            if AudioObjectGetPropertyDataSize(deviceID, &inAddr, 0, nil, &streamSize) == noErr && streamSize > 0 {
                let n = Int(streamSize) / MemoryLayout<AudioObjectID>.size
                var streams = [AudioObjectID](repeating: 0, count: n)
                AudioObjectGetPropertyData(deviceID, &inAddr, 0, nil, &streamSize, &streams)
                if !streams.isEmpty {
                    input.append((deviceID, getDeviceName(for: deviceID), AudioUtils.isBluetooth(for: deviceID)))
                }
            }
        }
        
        currentOutputDevice = AudioUtils.getCurrentOutputDevice()
        currentInputDevice = AudioUtils.getCurrentInputDevice()
        outputDeviceName = currentOutputDevice.map { getDeviceName(for: $0) } ?? "未找到"
        inputDeviceName = currentInputDevice.map { getDeviceName(for: $0) } ?? "未找到"
        outputIsBluetooth = AudioUtils.isBluetooth(for: currentOutputDevice)
        inputIsBluetooth = AudioUtils.isBluetooth(for: currentInputDevice)
        
        self.outputDevices = output
        self.inputDevices = input
    }
    
    // MARK: - Core Audio Realtime Listener
    /// C 函数指针回调（无捕获闭包），通过 userData 回到 self
    private static let propertyListener: AudioObjectPropertyListenerProc = { _, _, _, inUserData in
        guard let inUserData else { return noErr }
        let delegate = Unmanaged<AppDelegate>.fromOpaque(inUserData).takeUnretainedValue()
        // 硬件事件可能在任意线程触发，切回主线程处理
        DispatchQueue.main.async {
            delegate.handleHardwareChange()
        }
        return noErr
    }
    
    private func handleHardwareChange() {
        // 硬件事件到达即检查一次（含还原被连带改掉的输入），0.6s 后再校准
        fixupInputIfNeeded()
        scheduleFixup(after: 0.6)
    }
    
    private func setupAudioListener() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDevices
        ]
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject),
                                           &address,
                                           Self.propertyListener,
                                           userData)
        }
    }
    
    private func removeAudioListener() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDevices
        ]
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject),
                                              &address,
                                              Self.propertyListener,
                                              userData)
        }
    }
}

// MARK: - Audio Utilities
struct AudioUtils {
    static func getCurrentOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }
    
    static func getCurrentInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }
    
    static func isBluetooth(for deviceID: AudioDeviceID?) -> Bool {
        guard let deviceID = deviceID else { return false }
        var transportType: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transportType)
        guard status == noErr else { return false }
        return transportType == kAudioDeviceTransportTypeBluetooth ||
               transportType == kAudioDeviceTransportTypeBluetoothLE
    }
    
    static func setSystemOutputDevice(_ deviceID: AudioDeviceID) {
        var mutableDeviceID = deviceID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                   &address, 0, nil,
                                   UInt32(MemoryLayout<AudioDeviceID>.size),
                                   &mutableDeviceID)
    }
    
    static func setSystemInputDevice(_ deviceID: AudioDeviceID) {
        var mutableDeviceID = deviceID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                   &address, 0, nil,
                                   UInt32(MemoryLayout<AudioDeviceID>.size),
                                   &mutableDeviceID)
    }
}
