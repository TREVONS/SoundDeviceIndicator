# SoundDeviceIndicator

macOS 菜单栏音频设备指示器。在状态栏实时显示当前系统**输出设备**的类型，点击即可快速切换输入/输出设备、调节音量，并在蓝牙设备名后显示剩余电量。

## 功能

- **状态栏图标**（线性风格，自动适配深/浅色菜单栏）
  - 🟠 橙色扬声器 — 当前输出为本机设备（内置扬声器、耳机孔、USB 声卡等）
  - 🔵 蓝色天线 — 当前输出为蓝牙设备（含经典蓝牙与 BLE）
  - 可在设置中开关图标旁的音量百分比文字
- **悬停提示**：鼠标停留在图标上显示当前输出设备名称
- **点击菜单**：
  - 查看当前默认输出设备
  - **输出音量 / 输入音量滑块**：直接在菜单里拖动调节，带文字标签与百分比数值，滑块宽度自适应菜单
  - 列出所有输出设备，点选即切换系统默认输出
  - 列出所有输入设备，点选即切换系统默认输入
  - 每个设备标注 `[蓝牙]` / `[本机]`，当前设备带 `✓` 前缀；设备名最多显示 20 字符
  - **蓝牙设备电量**：名称后按百分比显示剩余电量；左右耳都有数据时分别展示（如 `左80% 右75%`），抓不到左右时只显示一个百分比（如 `80%`）；≤20% 橙色提示，读不到则不显示
  - 设置子菜单可独立开关音量文字、输出滑块、输入滑块
- **输入保护**：macOS 切换默认输出到蓝牙时，系统会连带把默认输入也切过去（HFP 行为）。本 App 会自动还原为你上次选择的输入设备，麦克风不会被"偷换"
- **实时监听**：通过 CoreAudio 属性监听器实时响应设备插拔 / 蓝牙连接断开，图标颜色自动更新；每次打开菜单也会重新枚举设备
- **后台运行**：无 Dock 图标（`LSUIElement`），不占程序坞

## 截图说明

```
状态栏:  [🔵))) ]   ← 正在使用蓝牙输出
菜单:
  当前输出: AirPods Pro
  ────────────────
  🔊 输出音量  [━━━━●━━━] 65%
  🎤 输入音量  [━━●━━━━━] 32%
  ────────────────
  🔊 输出设备:
     ✓ MacBook Pro扬声器 [本机]
       AirPods Pro        蓝牙  左80% 右75%
  ────────────────
  🎤 输入设备:
     ✓ MacBook Pro麦克风  [本机]
       AirPods Pro        蓝牙  左80% 右75%
  ────────────────
  设置…                    ,
  退出                    ⌘Q
```

## 下载安装

1. 到 [Releases](../../releases) 页面下载 `SoundDeviceIndicator-v1.3.zip`
2. 解压后把 `SoundDeviceIndicator.app` 拖入 `/Applications`
3. 首次运行：由于未做开发者签名，Gatekeeper 可能拦截 → **右键 app → 打开 → 确认** 放行一次
4. 首次打开菜单会弹出蓝牙授权 → 点 **允许**，否则读不到电量（不影响设备切换与音量调节）
5. 之后状态栏就会出现音频图标，左键点击即可切换设备、调节音量、查看电量

### 设置开机自启

系统设置 → 通用 → 登录项 → 「登录时打开」→ **+** → 选择 `SoundDeviceIndicator.app`

## 系统要求

- macOS 14.0 (Sonoma) 或更高
- Apple Silicon（arm64）；Intel Mac 需自行调整编译 target

## 从源码构建

源码在 `v1.3/` 目录（仓库中另有 `v1.0/`、`v1.1/`、`v1.2/` 旧版留档）。Xcode 工程的 source root 与 `INFOPLIST_FILE` 均已指向 `v1.3/`：

1. 用 Xcode 16+ 打开 `SoundDeviceIndicator.xcodeproj`
2. 直接 **Cmd + R** 运行，或 **Product → Archive** 后通过
   **Distribute App → Custom → Copy App** 导出 `.app`
3. 把导出的 `SoundDeviceIndicator.app` 拖入 `/Applications`

### 项目关键配置

| 配置项 | 值 |
|--------|-----|
| Info.plist File | `v1.3/Info.plist` |
| Generate Info.plist File | NO |
| Product Bundle Identifier | `com.trevons.sounddeviceindicator` |
| LSUIElement | YES（隐藏 Dock 图标） |
| NSBluetoothAlwaysUsageDescription | YES（读取蓝牙电量的授权文案） |
| LSApplicationCategoryType | `public.app-category.utilities` |
| CFBundleIconFile | `AppIcon` |
| 链接框架 | Cocoa, CoreAudio, IOBluetooth |

## 技术实现

- 基于 **Core Audio C API**（`AudioObjectGetPropertyData` 系列）读取与设置系统默认设备
- 蓝牙判定：读取设备的 `kAudioDevicePropertyTransportType`，匹配
  `kAudioDeviceTransportTypeBluetooth` 或 `kAudioDeviceTransportTypeBluetoothLE`
- 输入/输出设备区分：枚举各设备的 `kAudioDevicePropertyStreams`，按 Output / Input scope 分类
- **音量控制**：按用途显式指定 `kAudioObjectPropertyScopeOutput / Input`，不靠设备有无输出流推断——蓝牙耳机同时具备输入和输出流，推断会把「输入音量」写到输出声道上。写入优先级：主音量元素 → 全部 stream → 左右声道；一旦落到左右声道，必须把同一值成对写入并回读校验，否则单侧写入失败会留下偏音（表现为左声道被调没）
- 音量回写抑制用时间戳记录，避免交替拖动两个滑块时定时器竞态导致音量跳动
- 实时事件：`AudioObjectAddPropertyListener` 监听默认输出 / 默认输入 / 设备列表三个属性；
  回调在非主线程触发，统一派发回主线程处理。由于 macOS 默认设备切换是异步落定的，
  事件后还会延迟补一次"稳定值"重读，避免读到旧设备。监听器挂载与卸载共用同一套
  「设备 + streams × 属性/元素」集合，避免切换设备后残留回调累积
- 输入保护：记录用户真正选择的输入设备，检测到被系统连带改掉且原设备仍在线时静默还原（带防抖锁，避免还原操作自身触发的事件造成来回震荡）
- 菜单刷新只发生在 `NSMenuDelegate.menuNeedsUpdate`（AppKit 设计的弹空前更新时机）；
  任何其它时机修改正在 tracking 的菜单都会导致左键弹出失效——这是本项目踩过的最大的坑
- **蓝牙电量**：通过 IOBluetooth 私有 API（`batteryPercentSingle / Left / Right / Combined`）
  读取已配对设备电量，按设备名与 CoreAudio 设备对应；返回值为 `unsigned char`，`0` 表示设备不上报
  而非 0% 电量。左右耳都有有效值时分别展示，否则按单值 → 充电盒 → 单侧顺序只显示一个百分比；
  每次弹菜单重新读取。用 ObjC runtime 动态调用并兼容 int / NSNumber 两种返回签名，
  读不到就静默不显示。这些是私有 API，App Store 会拒审，本项目为 ad-hoc 签名 + GitHub 分发
- 状态栏图标使用 SF Symbols（`speaker.wave.2` / `antenna.radiowaves.left.and.right`），
  通过 `NSImage.SymbolConfiguration(paletteColors:)` 着色
- 纯 AppKit，无第三方依赖，不引入 SwiftUI / Combine

## 更新日志

### v1.3

- 蓝牙电量改为左右分别展示（`左80% 右75%`）；抓不到左右时只显示一个百分比
- 修正电量字段 `0` 值语义（表示不上报而非 0%）

### v1.2

- 新增蓝牙设备电量显示：设备名后追加剩余百分比，多值取最小，≤20% 橙色提示
- 新增蓝牙权限声明（`NSBluetoothAlwaysUsageDescription`），首次运行弹一次授权

### v1.1

- 新增输出/输入音量滑块、文字标签与百分比，滑块宽度自适应菜单
- 设备名限制 20 字符，菜单宽度相应收窄
- 修复蓝牙设备音量 scope 误判导致单侧声道被调低的问题
- 修复音量监听器卸载不对称造成的回调残留
- 移除未使用的 SwiftUI / Combine 依赖，降低常驻内存

## 已知限制

- 仅显示/切换系统级默认设备，不支持多输出聚合（Aggregate Device）的高级配置
- **蓝牙电量依赖私有 API**，可能随 macOS 升级失效（读不到就静默不显示，不影响其它功能）；不是所有蓝牙设备都上报电量，部分耳机（如走 HFP/A2DP 的普通耳机）可能读不到
- 蓝牙授权绑二进制签名，升级到新版本后需要重新授权一次
- 蓝牙 HFP 场景下部分耳机的麦克风音质会下降，这是蓝牙协议本身的限制；若不希望切换输出时影响录音，本 App 的输入保护会自动把输入还原回原设备
- 与其他菜单栏管理类工具（如 tuck、Bartender）共存时，图标可能被收纳隐藏，属正常现象

## 许可

GPL-3.0-or-later
