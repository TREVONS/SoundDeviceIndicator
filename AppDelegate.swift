// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import CoreAudio

// MARK: - Settings (UserDefaults 持久化)
struct AppSettings {
    private static let defaults = UserDefaults.standard
    static var showVolumeText: Bool {
        get { defaults.object(forKey: "showVolumeText") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showVolumeText") }
    }
    static var showOutputSlider: Bool {
        get { defaults.object(forKey: "showOutputSlider") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showOutputSlider") }
    }
    static var showInputSlider: Bool {
        get { defaults.object(forKey: "showInputSlider") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showInputSlider") }
    }
}

/// 滑块行宽度（菜单内自定义 view 需要明确宽度才能完成布局）
private let kSliderRowWidth: CGFloat = 230

/// 设备名最大显示字符数，超出尾部省略。
private let kDeviceNameMaxChars = 20

// MARK: - Menu Row Views
final class VolumeSliderRowView: NSView {
    let slider = NSSlider()
    private let percentLabel = NSTextField(labelWithString: "50%")
    var onChange: ((Double) -> Void)?
    private var dragging = false

    override func mouseDown(with event: NSEvent) { dragging = true }
    override func mouseUp(with event: NSEvent) { dragging = false }

    init(systemImage: String, text: String, width: CGFloat = kSliderRowWidth) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))

        // 左侧 SF Symbol 图标，作为文字标签的左基准
        let iconTrailing: NSLayoutXAxisAnchor
        if let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: text) {
            img.isTemplate = true
            let iv = NSImageView(image: img)
            iv.contentTintColor = .secondaryLabelColor
            iv.translatesAutoresizingMaskIntoConstraints = false
            addSubview(iv)
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                iv.centerYAnchor.constraint(equalTo: centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                iv.heightAnchor.constraint(equalToConstant: 13),
            ])
            iconTrailing = iv.trailingAnchor
        } else {
            // 图标缺失时给一个固定左基准，布局仍然稳定
            let anchor = NSLayoutGuide()
            addLayoutGuide(anchor)
            NSLayoutConstraint.activate([
                anchor.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                anchor.widthAnchor.constraint(equalToConstant: 16),
            ])
            iconTrailing = anchor.trailingAnchor
        }

        // 文字标签：前后加空格占位，避免与图标、滑块黏在一起
        let label = NSTextField(labelWithString: "  \(text)  ")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        // 滑块本体：起点跟随文字标签右缘
        slider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(slider)

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        percentLabel.textColor = .secondaryLabelColor
        percentLabel.alignment = .right
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(percentLabel)

        slider.minValue = 0
        slider.maxValue = 100
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(sliderMoved(_:))
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: iconTrailing, constant: 2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 2),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.trailingAnchor.constraint(equalTo: percentLabel.leadingAnchor, constant: -8),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            percentLabel.widthAnchor.constraint(equalToConstant: 32),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 外部同步数值（拖动中不回写）
    func setValue(_ value: Double) {
        guard !dragging else { return }
        slider.doubleValue = value * 100
        percentLabel.stringValue = "\(Int((value * 100).rounded()))%"
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        let v = sender.doubleValue / 100
        percentLabel.stringValue = "\(Int(sender.doubleValue.rounded()))%"
        onChange?(v)
    }
}

/// 分区标题行（小号灰字 + SF Symbol）
private func makeHosted(_ view: NSView, width: CGFloat = kSliderRowWidth) -> NSView {
    view.frame = NSRect(x: 0, y: 0, width: width, height: view.frame.height)
    return view
}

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
    var outputVolume: Double = 0      // 0...1
    var inputVolume: Double = 0

    /// 防止事件风暴的节流任务
    private var pendingRefresh: DispatchWorkItem?

    /// macOS 切换默认输出设备时系统会自动把输入也切到同一设备上（HFP 行为）。
    /// 记录用户真正选择的输入设备，用于事后还原。
    private var lastUserChosenInput: AudioDeviceID?
    private var pendingFixup: DispatchWorkItem?
    private var restoringInput = false

    /// 正在拖动滑块时暂停外部音量回写，避免跳动。
    /// 用「抑制截止时间」而非 Bool：两行滑块共用同一标志，
    /// 若各自用一个 0.5s 定时器清零，先到时的定时器会误清另一行仍在拖动的抑制。
    private var volumeWritebackSuppressedUntil: Date = .distantPast
    private var suppressVolumeWriteback: Bool { Date() < volumeWritebackSuppressedUntil }
    private func suppressVolumeWriteback(for seconds: TimeInterval) {
        volumeWritebackSuppressedUntil = Date().addingTimeInterval(seconds)
    }

    /// 音量条绑定源（菜单打开时同步刷新）
    var outVolumeBinding: Double = 0
    var inVolumeBinding: Double = 0

    // MARK: - Lifecycle
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        refreshDevices()
        buildDeviceMenu()
        setupAudioListener()
        setupVolumeListener()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeAudioListener()
        detachVolumeListener()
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
        outputVolume = AudioUtils.getVolume(for: currentOutputDevice, scope: kAudioObjectPropertyScopeOutput) ?? outputVolume

        // 图标只看输出设备：蓝牙 → 蓝色天线，本机 → 橙色扬声器
        let symbolName = outputIsBluetooth ? "antenna.radiowaves.left.and.right" : "speaker.wave.2"
        let color: NSColor = outputIsBluetooth ? .systemBlue : .systemOrange

        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [color]))
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            image.isTemplate = false
            button.image = image
        } else {
            button.image = nil
        }

        // 图标右侧音量百分比文字（显式声明图文布局，避免重叠）
        button.imagePosition = AppSettings.showVolumeText && button.image != nil ? .imageLeading : .imageOnly
        button.title = AppSettings.showVolumeText ? "\u{2009}\u{2009}\(Int((outputVolume * 100).rounded()))%" : ""
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusItem.length = NSStatusItem.variableLength
        button.toolTip = "输出: \(outputDeviceName)"
    }

    // MARK: - Device Menu
    private func buildDeviceMenu() {
        deviceMenu = NSMenu(title: "Sound Device Indicator")
        deviceMenu.delegate = self
        populateMenu(deviceMenu)
        statusItem.menu = deviceMenu
    }

    /// 向指定菜单填充所有条目（原生控件行视图；交互全部走 NSMenuItem.action / NSSlider.target-action）
    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        var sliderRows: [VolumeSliderRowView] = []

        // 每次弹菜单取一次蓝牙电量快照（本地查询，开销极小）
        let batteryByDevice = BluetoothBattery.snapshotByDeviceName()

        // 当前输出设备信息
        let shortOutName = outputDeviceName.count > kDeviceNameMaxChars
            ? String(outputDeviceName.prefix(kDeviceNameMaxChars)) + "…"
            : outputDeviceName
        let curInfo = NSMenuItem(title: "当前输出: \(shortOutName)", action: nil, keyEquivalent: "")
        curInfo.isEnabled = false
        menu.addItem(curInfo)
        menu.addItem(NSMenuItem.separator())

        // ── 音量控制区 ──
        inVolumeBinding = AudioUtils.getVolume(for: currentInputDevice, scope: kAudioObjectPropertyScopeInput) ?? inputVolume
        if AppSettings.showOutputSlider {
            let row = VolumeSliderRowView(systemImage: "speaker.wave.2.fill", text: "输出音量")
            sliderRows.append(row)
            row.setValue(outputVolume)
            // 锁定本行对应的设备，拖动全程只写给这台设备
            let targetDevice = self.currentOutputDevice
            row.onChange = { [weak self] v in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.suppressVolumeWriteback(for: 0.5)
                    AudioUtils.setVolume(v, for: targetDevice, scope: kAudioObjectPropertyScopeOutput)
                    self.outputVolume = v
                    self.outVolumeBinding = v
                    self.updateStatusIcon()
                }
            }
            let item = NSMenuItem()
            item.view = makeHosted(row)
            menu.addItem(item)
        }
        if AppSettings.showInputSlider {
            let row = VolumeSliderRowView(systemImage: "mic.fill", text: "输入音量")
            sliderRows.append(row)
            row.setValue(inVolumeBinding)
            // 锁定本行对应的设备，拖动全程只写给这台设备
            let targetDevice = self.currentInputDevice
            row.onChange = { [weak self] v in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.suppressVolumeWriteback(for: 0.5)
                    AudioUtils.setVolume(v, for: targetDevice, scope: kAudioObjectPropertyScopeInput)
                    self.inputVolume = v
                    self.inVolumeBinding = v
                }
            }
            let item = NSMenuItem()
            item.view = makeHosted(row)
            menu.addItem(item)
        }
        if AppSettings.showOutputSlider || AppSettings.showInputSlider {
            menu.addItem(NSMenuItem.separator())
        }

        // Output devices header
        let outputHeader = NSMenuItem(title: "🔊 输出设备", action: nil, keyEquivalent: "")
        outputHeader.isEnabled = false
        menu.addItem(outputHeader)

        for (id, name, isBluetooth) in outputDevices {
            let menuItem = makeDeviceItem(name: name, isBluetooth: isBluetooth,
                                          battery: isBluetooth ? batteryByDevice[name] : nil,
                                          isSelected: id == currentOutputDevice,
                                          action: #selector(selectOutputDevice(_:)), deviceID: id)
            menu.addItem(menuItem)
        }

        if outputDevices.isEmpty {
            menu.addItem(withTitle: "  未找到输出设备", action: nil, keyEquivalent: "")
        }

        menu.addItem(NSMenuItem.separator())

        // Input devices header
        let inputHeader = NSMenuItem(title: "🎤 输入设备", action: nil, keyEquivalent: "")
        inputHeader.isEnabled = false
        menu.addItem(inputHeader)

        for (id, name, isBluetooth) in inputDevices {
            let menuItem = makeDeviceItem(name: name, isBluetooth: isBluetooth,
                                          battery: isBluetooth ? batteryByDevice[name] : nil,
                                          isSelected: id == currentInputDevice,
                                          action: #selector(selectInputDevice(_:)), deviceID: id)
            menu.addItem(menuItem)
        }

        if inputDevices.isEmpty {
            menu.addItem(withTitle: "  未找到输入设备", action: nil, keyEquivalent: "")
        }

        menu.addItem(NSMenuItem.separator())

        // 设置子菜单
        let settingsItem = NSMenuItem(title: "设置…", action: nil, keyEquivalent: ",")
        let settingsMenu = NSMenu(title: "设置")
        settingsMenu.autoenablesItems = false
        settingsMenu.addItem(makeCheckItem("状态栏显示音量文字",
                                          action: #selector(toggleShowVolumeText), checked: AppSettings.showVolumeText))
        settingsMenu.addItem(makeCheckItem("菜单显示输出音量条",
                                           action: #selector(toggleShowOutputSlider), checked: AppSettings.showOutputSlider))
        settingsMenu.addItem(makeCheckItem("菜单显示输入音量条",
                                           action: #selector(toggleShowInputSlider), checked: AppSettings.showInputSlider))
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)

        // Quit
        let quitItem = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        // ── 滑块行自适应菜单宽度 ──
        // 菜单宽度 = max(文字行自然宽, view 宽)。先用初始宽度构建并 update，
        // 读出文字撑出的自然宽度，再把滑块 view 撑到该宽度：
        // 此时菜单宽度不变（view 宽 == 文字宽），滑块自动填满框架，且不随机长设备名循环放大。
        if !sliderRows.isEmpty {
            menu.update()
            let naturalWidth = menu.size.width
            for row in sliderRows {
                row.frame.size.width = naturalWidth
                // item.view 的 frame 已变更，强制菜单重新计算尺寸
                if let item = menu.items.first(where: { $0.view === row }) {
                    item.view = row
                }
            }
            menu.update()
        }
    }

    /// 设备行：名称在前，"本机/蓝牙"标签紧跟其后，蓝牙设备再跟电量（不做右对齐）。
    private func makeDeviceItem(name: String, isBluetooth: Bool, battery: BluetoothBattery.Snapshot?,
                                isSelected: Bool, action: Selector, deviceID: AudioDeviceID) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = NSNumber(value: deviceID)
        item.state = isSelected ? .on : .off

        let tag = isBluetooth ? "蓝牙" : "本机"
        let font = NSFont.menuFont(ofSize: 0)
        let tagFont = NSFont.menuFont(ofSize: 11)
        // 设备名超过上限则截断并加省略号，避免撑宽菜单
        let displayName = name.count > kDeviceNameMaxChars
            ? String(name.prefix(kDeviceNameMaxChars)) + "…"
            : name
        let title = NSMutableAttributedString(string: displayName + "  ", attributes: [
            .font: font,
            .foregroundColor: isSelected ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        title.append(NSAttributedString(string: tag, attributes: [
            .font: tagFont,
            .foregroundColor: isBluetooth ? NSColor.systemBlue : NSColor.systemGray,
        ]))
        // 蓝牙设备读到电量时追加：
        // 左右都有 →「AirPods Pro  蓝牙  左80% 右75%」；只有单值 →「soundcore C50i  蓝牙  80%」。
        // 电量偏低用橙色提示，读不到则完全不显示（不影响菜单宽度）。
        if let parts = battery?.displayParts, !parts.isEmpty {
            for (index, part) in parts.enumerated() {
                let prefix = index == 0 ? "  " : " "
                let text = part.label.isEmpty ? "\(part.level)%" : "\(part.label)\(part.level)%"
                title.append(NSAttributedString(string: prefix + text, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: part.level <= 20 ? NSColor.systemOrange : NSColor.secondaryLabelColor,
                ]))
            }
        }
        item.attributedTitle = title
        return item
    }

    /// 自定义 view 菜单项被点击后可能残留高亮；只清按钮高亮状态，
    /// 绝不能解绑/重绑 statusItem.menu——那会让本次点击的 action 丢失（设备切换失效的根因）。
    private func closeMenuCleanly() {
        statusItem.button?.highlight(false)
    }

    private func makeCheckItem(_ title: String, action: Selector, checked: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        return item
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
        let oldOut = currentOutputDevice
        // 记住用户真正想要的输入设备（之后若被系统连带改掉，就还原成它）
        lastUserChosenInput = currentInputDevice ?? AudioUtils.getCurrentInputDevice()
        AudioUtils.setSystemOutputDevice(deviceID)
        // 立即用新设备更新图标（菜单条目将在下次弹出时由 menuNeedsUpdate 重建）
        currentOutputDevice = deviceID
        outputDeviceName = getDeviceName(for: deviceID)
        outputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        outputVolume = AudioUtils.getVolume(for: deviceID, scope: kAudioObjectPropertyScopeOutput) ?? 0
        outVolumeBinding = outputVolume
        updateStatusIcon()
        remountVolumeListener(oldOutput: oldOut, oldInput: currentInputDevice)
        closeMenuCleanly()
        // 系统切换默认设备有延迟，稍后校准并还原被连带改掉的输入
        scheduleFixup(after: 0.6)
        scheduleFixup(after: 1.5)
    }

    @objc private func selectInputDevice(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let deviceID = AudioDeviceID(num.uint32Value)
        let oldIn = currentInputDevice
        lastUserChosenInput = deviceID
        AudioUtils.setSystemInputDevice(deviceID)
        currentInputDevice = deviceID
        inputDeviceName = getDeviceName(for: deviceID)
        inputIsBluetooth = AudioUtils.isBluetooth(for: deviceID)
        inputVolume = AudioUtils.getVolume(for: deviceID, scope: kAudioObjectPropertyScopeInput) ?? 0
        inVolumeBinding = inputVolume
        remountVolumeListener(oldOutput: currentOutputDevice, oldInput: oldIn)
        closeMenuCleanly()
        scheduleRefresh(after: 0.8)
    }

    @objc private func toggleShowVolumeText() {
        AppSettings.showVolumeText.toggle()
        updateStatusIcon()
    }
    @objc private func toggleShowOutputSlider() {
        AppSettings.showOutputSlider.toggle()
    }
    @objc private func toggleShowInputSlider() {
        AppSettings.showInputSlider.toggle()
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
    /// 事件到达后先快速刷新，再延迟补一次"稳定值"刷新，避免读到旧设备。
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
        outputVolume = AudioUtils.getVolume(for: currentOutputDevice, scope: kAudioObjectPropertyScopeOutput) ?? outputVolume
        inputVolume = AudioUtils.getVolume(for: currentInputDevice, scope: kAudioObjectPropertyScopeInput) ?? inputVolume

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
        let oldOut = currentOutputDevice, oldIn = currentInputDevice
        fixupInputIfNeeded()
        remountVolumeListener(oldOutput: oldOut, oldInput: oldIn)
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

    // MARK: - Volume realtime listener（跟随系统音量变化更新状态栏文字）
    private static let volumeListener: AudioObjectPropertyListenerProc = { _, _, _, inUserData in
        guard let inUserData else { return noErr }
        let delegate = Unmanaged<AppDelegate>.fromOpaque(inUserData).takeUnretainedValue()
        DispatchQueue.main.async {
            delegate.handleVolumeChange()
        }
        return noErr
    }

    private var pendingVolumeSync: DispatchWorkItem?

    private func handleVolumeChange() {
        guard !suppressVolumeWriteback else { return }
        // 连按音量键事件密集，合并到下一帧统一读
        guard pendingVolumeSync == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingVolumeSync = nil
            MainActor.assumeIsolated {
                guard !self.suppressVolumeWriteback else { return }
                self.outputVolume = AudioUtils.getVolume(for: AudioUtils.getCurrentOutputDevice(), scope: kAudioObjectPropertyScopeOutput) ?? self.outputVolume
                self.inputVolume = AudioUtils.getVolume(for: AudioUtils.getCurrentInputDevice(), scope: kAudioObjectPropertyScopeInput) ?? self.inputVolume
                self.outVolumeBinding = self.outputVolume
                self.inVolumeBinding = self.inputVolume
                self.updateStatusIcon()
            }
        }
        pendingVolumeSync = work
        DispatchQueue.main.async(execute: work)
    }

    private func setupVolumeListener() {
        attachVolumeListener()
    }

    /// 设备切换后重挂音量监听（先摘旧的再挂新的，避免重复）
    private func remountVolumeListener(oldOutput: AudioDeviceID?, oldInput: AudioDeviceID?) {
        if let out = oldOutput, out != currentOutputDevice {
            setVolumeListener(attach: false, for: out, scope: kAudioObjectPropertyScopeOutput)
        }
        if let inp = oldInput, inp != currentInputDevice {
            setVolumeListener(attach: false, for: inp, scope: kAudioObjectPropertyScopeInput)
        }
        attachVolumeListener()
    }

    /// 监听当前默认输出/输入设备的音量属性；设备切换后重新挂载。
    /// 参照 vorssaint-utils：只监听 VirtualMainVolume / VolumeScalar 的主元素(0)。
    /// 绝不读写声道(1/2)——那是音量平衡通道，写它才会把声音拉到一边。
    private static let kVirtualMainVolumeL: AudioObjectPropertySelector = 0x76726d76 // 'vrmv'

    private func volumeObjectsToWatch(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var objs = [deviceID]
        // 设备级不支持 → 找有 VolumeScalar 属性的 stream
        var da = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope, mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(deviceID, &da) {
            var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            if AudioObjectGetPropertyDataSize(deviceID, &sa, 0, nil, &size) == noErr, size > 0 {
                let n = Int(size) / MemoryLayout<AudioObjectID>.size
                var arr = [AudioObjectID](repeating: 0, count: n)
                AudioObjectGetPropertyData(deviceID, &sa, 0, nil, &size, &arr)
                objs += arr.filter { st in
                    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                        mScope: scope, mElement: kAudioObjectPropertyElementMain)
                    return AudioObjectHasProperty(st, &a)
                }
            }
        }
        return objs
    }

    /// 挂载/卸载走同一套对象与属性集合，避免设备切换后监听残留累积。
    /// attach=false 时从后往前摘，逻辑与挂载完全对称。
    private func setVolumeListener(attach: Bool, for deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) {
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        let combos: [(AudioObjectPropertySelector, UInt32)] = [
            (Self.kVirtualMainVolumeL, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, UInt32(1)),
            (kAudioDevicePropertyVolumeScalar, UInt32(2)),
        ]
        for obj in volumeObjectsToWatch(deviceID, scope: scope) {
            for (selector, element) in combos {
                var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
                guard AudioObjectHasProperty(obj, &addr) else { continue }
                if attach {
                    AudioObjectAddPropertyListener(obj, &addr, Self.volumeListener, userData)
                } else {
                    AudioObjectRemovePropertyListener(obj, &addr, Self.volumeListener, userData)
                }
            }
        }
    }

    private func attachVolumeListener() {
        if let out = currentOutputDevice {
            setVolumeListener(attach: true, for: out, scope: kAudioObjectPropertyScopeOutput)
        }
        if let inp = currentInputDevice {
            setVolumeListener(attach: true, for: inp, scope: kAudioObjectPropertyScopeInput)
        }
    }

    private func detachVolumeListener() {
        if let out = currentOutputDevice {
            setVolumeListener(attach: false, for: out, scope: kAudioObjectPropertyScopeOutput)
        }
        if let inp = currentInputDevice {
            setVolumeListener(attach: false, for: inp, scope: kAudioObjectPropertyScopeInput)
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

    // MARK: - Volume
    // 参照 vorssaint-utils AppVolumeMixer 的写法：
    // 1) 优先 VirtualMainVolume('vrmv')——HAL 的主音量合成属性，写一次即同步全部声道，
    //    不存在"只写了某个声道导致平衡偏移"的问题；
    // 2) 回退 VolumeScalar 时同样先探测 settable，且绝不盲目逐声道乱写。
    private static let kVirtualMainVolume: AudioObjectPropertySelector = 0x76726d76 // 'vrmv'

    /// 该设备可用的输出/输入音量属性（selector, scope），按优先级排列
    private static func volumeAddress(for deviceID: AudioDeviceID,
                                      scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress? {
        for selector in [kVirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                  mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                  settable.boolValue else { continue }
            return addr
        }
        return nil
    }

    /// 读取音量，直接返回 HAL 给的线性 0...1 值。
    /// 顺序：主元素(vrmv/VolumeScalar el0) → 左右声道(1/2)平均 → stream 级。
    /// scope 必须由调用方显式指定：蓝牙耳机同时有输入/输出流，
    /// 靠 hasOutputStreams 猜会把「输入音量」读成输出音量（反之亦然）。
    static func getVolume(for deviceID: AudioDeviceID?,
                          scope: AudioObjectPropertyScope) -> Double? {
        guard let deviceID = deviceID else { return nil }
        // 1) 主元素
        if let addr = volumeAddress(for: deviceID, scope: scope) {
            var a = addr
            var v: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &a, 0, nil, &size, &v) == noErr {
                return Double(min(max(v, 0), 1))
            }
        }
        // 2) 左右声道平均（大量 USB/蓝牙设备只有声道级属性；取平均与系统面板一致且不会偏音）
        let l = readChannelScalar(deviceID, scope: scope, element: 1)
        let r = readChannelScalar(deviceID, scope: scope, element: 2)
        if let l, let r { return (l + r) / 2 }
        if let l { return l }
        if let r { return r }
        // 3) stream 级
        for stream in streams(of: deviceID, scope: scope) {
            if let addr = volumeAddress(for: stream, scope: scope) {
                var a = addr
                var v: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(stream, &a, 0, nil, &size, &v) == noErr {
                    return Double(min(max(v, 0), 1))
                }
            }
        }
        return nil
    }

    private static func readChannelScalar(_ deviceID: AudioDeviceID,
                                          scope: AudioObjectPropertyScope,
                                          element: UInt32) -> Double? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                           mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &a) else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &a, 0, nil, &size, &v) == noErr else { return nil }
        return Double(min(max(v, 0), 1))
    }

    private static func streams(of objectID: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let n = Int(size) / MemoryLayout<AudioObjectID>.size
        var arr = [AudioObjectID](repeating: 0, count: n)
        AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &arr)
        return arr
    }

    /// 设置音量 0...1。
    /// scope 必须由调用方显式指定：蓝牙耳机同时有输入/输出流，
    /// 猜 scope 会把「输入音量」写到输出声道上（左声道被调没的根因）。
    /// 写入策略：主元素优先 → 全部 stream → 左右声道成对写。
    /// 只要涉及左右声道，就必须把同一值写进全部声道；只写一个会造成偏音。
    @discardableResult
    static func setVolume(_ value: Double, for deviceID: AudioDeviceID?,
                          scope: AudioObjectPropertyScope) -> Bool {
        guard let deviceID = deviceID else { return false }
        let clamped = min(max(value, 0), 1)
        // 1) 主元素：HAL 一次同步全部声道
        if var addr = volumeAddress(for: deviceID, scope: scope) {
            var v = Float32(clamped)
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil,
                                          UInt32(MemoryLayout<Float32>.size), &v) == noErr {
                return true
            }
        }
        // 2) 所有 stream 都要写，不能第一个成功就返回（多 stream 设备会只剩一个声道被调）
        var streamOK = false
        for stream in streams(of: deviceID, scope: scope) {
            if var addr = volumeAddress(for: stream, scope: scope) {
                var v = Float32(clamped)
                if AudioObjectSetPropertyData(stream, &addr, 0, nil,
                                              UInt32(MemoryLayout<Float32>.size), &v) == noErr {
                    streamOK = true
                }
            }
        }
        if streamOK { return true }
        // 3) 左右声道：先确认两侧都可用，再一次性写成同一个值。
        //    只写一侧（或一侧写失败却返回成功）都会让声音偏到一边。
        var channels: [UInt32] = []
        for element: UInt32 in [1, 2] {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                               mScope: scope, mElement: element)
            guard AudioObjectHasProperty(deviceID, &a) else { continue }
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(deviceID, &a, &settable) == noErr,
                  settable.boolValue else { continue }
            channels.append(element)
        }
        guard !channels.isEmpty else { return false }
        var allOK = true
        for element in channels {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                               mScope: scope, mElement: element)
            var v = Float32(clamped)
            if AudioObjectSetPropertyData(deviceID, &a, 0, nil,
                                          UInt32(MemoryLayout<Float32>.size), &v) != noErr {
                allOK = false
            }
        }
        // 回读校验：左右声道值必须一致，否则补写一次，避免留下偏音状态
        if channels.count == 2 {
            for _ in 0..<2 {
                let l = readChannelScalar(deviceID, scope: scope, element: 1)
                let r = readChannelScalar(deviceID, scope: scope, element: 2)
                if let l, let r, abs(l - r) < 0.001 { return allOK }
                for element in channels {
                    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                       mScope: scope, mElement: element)
                    var v = Float32(clamped)
                    if AudioObjectSetPropertyData(deviceID, &a, 0, nil,
                                                  UInt32(MemoryLayout<Float32>.size), &v) == noErr {
                        allOK = true
                    }
                }
            }
        }
        return allOK
    }


}

