// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import CoreAudio

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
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
    
    // MARK: - Lifecycle
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        refreshDevices()
        buildDeviceMenu()
    }
    
    func applicationWillTerminate(_ notification: Notification) {
    }
    
    // MARK: - Status Bar
    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()
    }
    
    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        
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
        refreshDevices()
        updateStatusIcon()
        
        deviceMenu = NSMenu(title: "Sound Device Indicator")
        
        // Current output device info
        let curInfo = NSMenuItem(title: "当前输出: \(outputDeviceName)", action: nil, keyEquivalent: "")
        curInfo.isEnabled = false
        deviceMenu.addItem(curInfo)
        deviceMenu.addItem(NSMenuItem.separator())
        
        // Output devices header
        let outputHeader = NSMenuItem(title: "🔊 输出设备:", action: nil, keyEquivalent: "")
        outputHeader.attributedTitle = makeAttributedString("🔊 输出设备:", color: .systemGray)
        outputHeader.isEnabled = false
        deviceMenu.addItem(outputHeader)
        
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
            deviceMenu.addItem(menuItem)
        }
        
        if outputDevices.isEmpty {
            deviceMenu.addItem(withTitle: "  未找到输出设备", action: nil, keyEquivalent: "")
        }
        
        deviceMenu.addItem(NSMenuItem.separator())
        
        // Input devices header
        let inputHeader = NSMenuItem(title: "🎤 输入设备:", action: nil, keyEquivalent: "")
        inputHeader.attributedTitle = makeAttributedString("🎤 输入设备:", color: .systemGray)
        inputHeader.isEnabled = false
        deviceMenu.addItem(inputHeader)
        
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
            deviceMenu.addItem(menuItem)
        }
        
        if inputDevices.isEmpty {
            deviceMenu.addItem(withTitle: "  未找到输入设备", action: nil, keyEquivalent: "")
        }
        
        deviceMenu.addItem(NSMenuItem.separator())
        
        // Quit
        let quitItem = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        deviceMenu.addItem(quitItem)
        
        statusItem.menu = deviceMenu
    }
    
    private func makeAttributedString(_ text: String, color: NSColor) -> NSAttributedString {
        return NSAttributedString(string: text, attributes: [.foregroundColor: color])
    }
    
    // MARK: - Actions
    @objc private func selectOutputDevice(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let deviceID = AudioDeviceID(num.uint32Value)
        AudioUtils.setSystemOutputDevice(deviceID)
        currentOutputDevice = deviceID
        outputDeviceName = getDeviceName(for: deviceID)
        outputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        updateStatusIcon()
        buildDeviceMenu()
    }
    
    @objc private func selectInputDevice(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let deviceID = AudioDeviceID(num.uint32Value)
        AudioUtils.setSystemInputDevice(deviceID)
        currentInputDevice = deviceID
        inputDeviceName = getDeviceName(for: deviceID)
        inputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        buildDeviceMenu()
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
