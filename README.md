# SoundDeviceIndicator

macOS 菜单栏音频设备指示器。在状态栏实时显示当前系统**输出设备**的类型，点击即可快速切换输入/输出设备。

## 功能

- **状态栏图标**（线性风格，自动适配深/浅色菜单栏）
  - 🟠 橙色扬声器 — 当前输出为本机设备（内置扬声器、耳机孔、USB 声卡等）
  - 🔵 蓝色天线 — 当前输出为蓝牙设备（含经典蓝牙与 BLE）
- **悬停提示**：鼠标停留在图标上显示当前输出设备名称
- **点击菜单**：
  - 查看当前默认输出设备
  - 列出所有输出设备，点选即切换系统默认输出
  - 列出所有输入设备，点选即切换系统默认输入
  - 每个设备标注 `[蓝牙]` / `[本机]`，当前设备带 `✓` 前缀
- **实时刷新**：每次打开菜单自动重新枚举设备（插入/拔出耳机、连接蓝牙耳机后立即可见）
- **后台运行**：无 Dock 图标（`LSUIElement`），不占程序坞

## 截图说明

```
状态栏:  [🔵))) ]   ← 正在使用蓝牙输出
菜单:
  当前输出: AirPods Pro
  ────────────────
  🔊 输出设备:
     ✓ MacBook Pro扬声器 [本机]
       AirPods Pro        [蓝牙]
  ────────────────
  🎤 输入设备:
     ✓ MacBook Pro麦克风  [本机]
       AirPods Pro        [蓝牙]
  ────────────────
  退出                  ⌘Q
```

## 系统要求

- macOS 14.0 (Sonoma) 或更高
- Apple Silicon（arm64）；Intel Mac 需自行调整编译 target

## 从源码构建

1. 用 Xcode 16+ 打开 `SoundDeviceIndicator.xcodeproj`
2. 直接 **Cmd + R** 运行，或 **Product → Archive** 后通过
   **Distribute App → Custom → Copy App** 导出 `.app`
3. 把导出的 `SoundDeviceIndicator.app` 拖入 `/Applications`

### 项目关键配置

| 配置项 | 值 |
|--------|-----|
| Info.plist File | `v1.0/Info.plist` |
| Generate Info.plist File | NO |
| Product Bundle Identifier | `com.trevons.sounddeviceindicator` |
| LSUIElement | YES（隐藏 Dock 图标） |
| LSApplicationCategoryType | `public.app-category.utilities` |
| CFBundleIconFile | `AppIcon` |
| 链接框架 | Cocoa, CoreAudio |

## 安装后首次运行

由于未做开发者签名，Gatekeeper 可能拦截。右键 app → **打开** → 确认即可放行一次。

## 设置开机自启

系统设置 → 通用 → 登录项 → 「登录时打开」→ **+** → 选择 `SoundDeviceIndicator.app`

## 技术实现

- 基于 **Core Audio C API**（`AudioObjectGetPropertyData` 系列）读取与设置系统默认设备
- 蓝牙判定：读取设备的 `kAudioDevicePropertyTransportType`，匹配
  `kAudioDeviceTransportTypeBluetooth` 或 `kAudioDeviceTransportTypeBluetoothLE`
- 输入/输出设备区分：枚举各设备的 `kAudioDevicePropertyStreams`，按 Output / Input scope 分类
- 状态栏图标使用 SF Symbols（`speaker.wave.2` / `antenna.radiowaves.left.and.right` / `mic`），
  通过 `NSImage.SymbolConfiguration(paletteColors:)` 着色
- 纯 AppKit，无第三方依赖

## 已知限制

- 设备变化采用「打开菜单时刷新」策略，非实时监听（菜单栏颜色可能在设备被其他程序切换后延迟到下次交互才更新）
- 仅显示/切换系统级默认设备，不支持多输出聚合（Aggregate Device）的高级配置

## 许可

GPL-3.0-or-later
