// headset-key — 把 3.5mm 有线耳机的线控按键变成任意快捷键
//
// 关键点：不经过 IOHIDManager 打开设备。IOHIDManagerOpen 会以共享方式打开所有
// 匹配到的设备，之后再 IOHIDDeviceOpen(seize) 只是引用计数 +1，独占根本不生效。
// 这里直接用 IOService 枚举 HID 设备，第一次打开就申请 kIOHIDOptionsTypeSeizeDevice，
// 从而让 rcd / Siri 完全看不到这个按键。
//
// 用法:
//   HeadsetKey devices            列出 HID 设备及按键元素
//   HeadsetKey watch              不独占，只打印事件
//   HeadsetKey run [--no-seize]   独占并执行配置里的动作

import Foundation
import AppKit
import IOKit
import IOKit.hid
import CoreGraphics

var mode = "run"

// MARK: - 日志

let logFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

let logFileURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/HeadsetKey.log")

func log(_ s: String) {
    let line = "[\(logFormatter.string(from: Date()))] \(s)\n"
    let data = line.data(using: .utf8)!
    FileHandle.standardError.write(data)
    if isatty(STDERR_FILENO) == 0 { return }
    if !FileManager.default.fileExists(atPath: logFileURL.path) {
        FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
    }
    if let h = try? FileHandle(forWritingTo: logFileURL) {
        h.seekToEndOfFile()
        h.write(data)
        try? h.close()
    }
}

// MARK: - 设备信息

let usageNames: [Int: String] = [
    0xCD: "play/pause", 0xB0: "play", 0xB1: "pause", 0xB2: "record",
    0xB3: "fast-forward", 0xB4: "rewind", 0xB5: "next", 0xB6: "prev",
    0xB7: "stop", 0xE2: "mute", 0xE9: "vol+", 0xEA: "vol-",
]

func devString(_ d: IOHIDDevice, _ key: String) -> String {
    (IOHIDDeviceGetProperty(d, key as CFString) as? String) ?? ""
}

func devInt(_ d: IOHIDDevice, _ key: String) -> Int {
    (IOHIDDeviceGetProperty(d, key as CFString) as? Int) ?? -1
}

struct DeviceInfo {
    var name = ""
    var transport = ""
    var hasConsumer = false
    var hasKeyboard = false
    var hasMouse = false
    var usages: Set<Int> = []
}

func inspect(_ d: IOHIDDevice) -> DeviceInfo {
    var info = DeviceInfo()
    info.name = devString(d, kIOHIDProductKey)
    info.transport = devString(d, kIOHIDTransportKey)
    guard let elems = IOHIDDeviceCopyMatchingElements(d, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else {
        return info
    }
    for e in elems {
        let page = IOHIDElementGetUsagePage(e)
        let usage = Int(IOHIDElementGetUsage(e))
        let type = IOHIDElementGetType(e)
        let isInput = type == kIOHIDElementTypeInput_Button
            || type == kIOHIDElementTypeInput_Misc
            || type == kIOHIDElementTypeInput_Axis
        if page == 0x0C && isInput {
            info.hasConsumer = true
            info.usages.insert(usage)
        }
        if page == 0x01 && usage == 0x06 { info.hasKeyboard = true }
        if page == 0x01 && usage == 0x02 { info.hasMouse = true }
    }
    return info
}

// 只接管内置 3.5mm 插孔上的线控耳机（transport = Audio）。
func isHeadsetCandidate(_ info: DeviceInfo) -> Bool {
    guard info.hasConsumer, !info.hasKeyboard, !info.hasMouse else { return false }
    if info.transport == "Audio" { return true }
    if info.transport == "Built-In" && info.name.lowercased().contains("headset") { return true }
    return false
}

// MARK: - 配置

struct ActionDef: Decodable {
    var keys: String?
    var holdKeys: String?
    var media: String?
    var exec: String?
}

struct Config: Decodable {
    var longPressMs: Int?
    var gapMs: Int?
    var patterns: [String: ActionDef]
}

let defaultConfigJSON = """
{
  "longPressMs": 500,
  "gapMs": 250,
  "patterns": {
    ".":  { "keys": "rcmd+o" },
    "-":  { "keys": "rcmd+o" }
  }
}
"""

func configURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/headset-key/config.json")
}

func loadConfig() -> Config {
    let url = configURL()
    if !FileManager.default.fileExists(atPath: url.path) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? defaultConfigJSON.write(to: url, atomically: true, encoding: .utf8)
        log("已写入默认配置: \(url.path)")
    }
    do {
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
    } catch {
        log("配置读取失败 (\(error))")
        return (try? JSONDecoder().decode(Config.self, from: defaultConfigJSON.data(using: .utf8)!))
            ?? Config(longPressMs: 300, gapMs: 250, patterns: [:])
    }
}

// MARK: - 按键发送

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
    "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "return": 36, "tab": 48, "space": 49, "escape": 53, "delete": 51,
    "forwarddelete": 117, "left": 123, "right": 124, "down": 125, "up": 126,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
    "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
]

// 第三个值是「设备相关修饰位」，用来区分左右键：
// 0x01 左ctrl 0x02 左shift 0x04 右shift 0x08 左cmd 0x10 右cmd
// 0x20 左opt  0x40 右opt   0x2000 右ctrl
// 输入法这类会区分左右键的 App 读的就是这些位，只设通用位它认不出来。
let modKeyCodes: [String: (CGKeyCode, CGEventFlags, UInt64)] = [
    "rcmd": (54, .maskCommand, 0x10), "rightcmd": (54, .maskCommand, 0x10), "rightcommand": (54, .maskCommand, 0x10),
    "lcmd": (55, .maskCommand, 0x08), "leftcmd": (55, .maskCommand, 0x08),
    "cmd": (55, .maskCommand, 0x08), "command": (55, .maskCommand, 0x08),
    "shift": (56, .maskShift, 0x02), "lshift": (56, .maskShift, 0x02), "rshift": (60, .maskShift, 0x04),
    "ctrl": (59, .maskControl, 0x01), "control": (59, .maskControl, 0x01),
    "opt": (58, .maskAlternate, 0x20), "alt": (58, .maskAlternate, 0x20), "option": (58, .maskAlternate, 0x20),
    "ropt": (61, .maskAlternate, 0x40), "ralt": (61, .maskAlternate, 0x40),
    "fn": (63, .maskSecondaryFn, 0),
]

struct ParsedKeys {
    var mods: [(CGKeyCode, CGEventFlags, UInt64)]
    var code: CGKeyCode
    var flags: CGEventFlags
}

func parseKeys(_ spec: String) -> ParsedKeys? {
    var parts = spec.lowercased().split(separator: "+").map(String.init)
    guard let keyName = parts.popLast(), let code = keyCodes[keyName] else {
        log("未知按键写法: \(spec)")
        return nil
    }
    var mods: [(CGKeyCode, CGEventFlags, UInt64)] = []
    var flags: CGEventFlags = []
    var deviceBits: UInt64 = 0
    for m in parts {
        guard let (kc, f, dev) = modKeyCodes[m] else {
            log("未知修饰键: \(m)")
            continue
        }
        mods.append((kc, f, dev))
        flags.insert(f)
        deviceBits |= dev
    }
    // 把左右键信息写进 flags 的低位
    flags = CGEventFlags(rawValue: flags.rawValue | CGEventFlags.RawValue(deviceBits))
    return ParsedKeys(mods: mods, code: code, flags: flags)
}

func pressKeys(_ spec: String) {
    guard let p = parseKeys(spec) else { return }
    guard let src = CGEventSource(stateID: .hidSystemState) else { return }

    var current: CGEventFlags = []
    for (kc, f, dev) in p.mods {
        current.insert(f)
        current = CGEventFlags(rawValue: current.rawValue | CGEventFlags.RawValue(dev))
        let e = CGEvent(source: src)
        e?.type = .flagsChanged
        e?.setIntegerValueField(.keyboardEventKeycode, value: Int64(kc))
        e?.flags = current
        e?.post(tap: .cghidEventTap)
        usleep(8_000)
    }
    let down = CGEvent(keyboardEventSource: src, virtualKey: p.code, keyDown: true)
    down?.flags = p.flags
    down?.post(tap: .cghidEventTap)
}

func releaseKeys(_ spec: String) {
    guard let p = parseKeys(spec) else { return }
    guard let src = CGEventSource(stateID: .hidSystemState) else { return }

    let up = CGEvent(keyboardEventSource: src, virtualKey: p.code, keyDown: false)
    up?.flags = p.flags
    up?.post(tap: .cghidEventTap)
    usleep(10_000)

    var current = p.flags
    for (kc, f, dev) in p.mods.reversed() {
        current = CGEventFlags(rawValue: current.rawValue & ~CGEventFlags.RawValue(dev))
        current.remove(f)
        let e = CGEvent(source: src)
        e?.type = .flagsChanged
        e?.setIntegerValueField(.keyboardEventKeycode, value: Int64(kc))
        e?.flags = current
        e?.post(tap: .cghidEventTap)
        usleep(8_000)
    }
}

func sendKeys(_ spec: String) {
    pressKeys(spec)
    usleep(35_000)
    releaseKeys(spec)
    log("已发送按键: \(spec)")
}


// MARK: - 媒体键（播放/暂停、上一首、下一首…）

let mediaKeyTypes: [String: Int] = [
    "playpause": 16, "next": 17, "prev": 18,
    "fastforward": 19, "rewind": 20,
    "mute": 7, "volumeup": 0, "volumedown": 1,
]

func postMediaKey(_ name: String) {
    guard let key = mediaKeyTypes[name] else {
        log("未知媒体键: \(name)")
        return
    }
    for down in [true, false] {
        let flagBits = down ? 0x0A : 0x0B
        let data1 = (key << 16) | (flagBits << 8)
        guard let ev = NSEvent.otherEvent(with: .systemDefined,
                                          location: .zero,
                                          modifierFlags: [],
                                          timestamp: 0,
                                          windowNumber: 0,
                                          context: nil,
                                          subtype: 8,
                                          data1: data1,
                                          data2: -1) else { continue }
        ev.cgEvent?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    log("已发送媒体键: \(name)")
}

func perform(_ def: ActionDef) {
    if let m = def.media {
        postMediaKey(m)
    } else if let hk = def.holdKeys {
        sendKeys(hk)
    } else if let keys = def.keys {
        sendKeys(keys)
    } else if let cmd = def.exec {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", cmd]
        try? p.run()
        log("已执行: \(cmd)")
    }
}

// MARK: - 手势识别

final class Runner {
    static let shared = Runner()
    var config = Config(longPressMs: 300, gapMs: 250, patterns: [:])
    var seize = true

    private var clickCount = 0
    private var pressStart: Date?
    private var holdFired = false
    private var gapTimer: DispatchWorkItem?
    private var holdTimer: DispatchWorkItem?
    private var holdingSpec: String?

    func handle(usage: Int, pressed: Bool, device: String) {
        guard usage == 0xCD else { return }

        if pressed {
            guard pressStart == nil else { return }
            pressStart = Date()
            holdFired = false
            gapTimer?.cancel()
            gapTimer = nil
            scheduleHold()
        } else {
            holdTimer?.cancel()
            holdTimer = nil
            defer { pressStart = nil }
            if let spec = holdingSpec {
                releaseKeys(spec)
                holdingSpec = nil
                log("松开: \(spec)")
                return
            }
            if holdFired {
                holdFired = false
                return
            }
            clickCount += 1
            let n = clickCount

            // 双击没有配置动作时，不必等待消歧，松手即触发，单击零延迟
            if config.patterns[".."] == nil {
                clickCount = 0
                fire(".")
                return
            }

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.clickCount = 0
                self.fire(String(repeating: ".", count: n))
            }
            gapTimer?.cancel()
            gapTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(config.gapMs ?? 250), execute: work)
        }
    }

    private func scheduleHold() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pressStart != nil else { return }
            self.holdFired = true
            self.clickCount = 0
            if let def = self.config.patterns["-"], let hk = def.holdKeys {
                self.holdingSpec = hk
                pressKeys(hk)
                log("手势 - → 按住 \(hk)")
            } else {
                self.fire("-")
            }
        }
        holdTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(config.longPressMs ?? 500), execute: work)
    }

    private func fire(_ pattern: String) {
        guard let def = config.patterns[pattern] else { return }
        log("手势 \(pattern) → 触发")
        perform(def)
    }
}

// MARK: - HID：窄匹配 + 打开时直接独占（照 pressy 的做法）

let deviceCtx = UnsafeMutableRawPointer(Unmanaged.passUnretained(Runner.shared).toOpaque())
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
let kIOReturnExclusiveAccess = IOReturn(bitPattern: 0xE000_02C5)

func enumerateDevices() {
    guard let matching = IOServiceMatching("IOHIDDevice") else { return }
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iter) }
    while case let service = IOIteratorNext(iter), service != 0 {
        defer { IOObjectRelease(service) }
        guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else { continue }
        let info = inspect(device)
        guard info.hasConsumer else { continue }
        let usages = info.usages.sorted().map { usageNames[$0] ?? String(format: "0x%02X", $0) }.joined(separator: ",")
        print("device: name=\"\(info.name)\" transport=\"\(info.transport)\" keyboard=\(info.hasKeyboard) mouse=\(info.hasMouse) usages=[\(usages)]")
    }
}

func startHeadset() {
    // 只匹配内置插孔的解码器，别的一概不碰
    IOHIDManagerSetDeviceMatching(manager, [
        kIOHIDTransportKey: "Audio",
        kIOHIDProductKey: "Headset",
    ] as CFDictionary)

    IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
        log("HID 接入: \(devString(device, kIOHIDProductKey))")
    }, nil)

    IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
        log("HID 移除: \(devString(device, kIOHIDProductKey))")
    }, nil)

    IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
        guard let context else { return }
        let runner = Unmanaged<Runner>.fromOpaque(context).takeUnretainedValue()
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == 0x0C else { return }
        let usage = Int(IOHIDElementGetUsage(element))
        let pressed = IOHIDValueGetIntegerValue(value) != 0
        if mode == "watch" {
            print("event: usage=\(usageNames[usage] ?? String(format: "0x%02X", usage)) pressed=\(pressed)")
            fflush(stdout)
        } else {
            runner.handle(usage: usage, pressed: pressed, device: "Headset")
        }
    }, deviceCtx)

    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

    let options = Runner.shared.seize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone
    let result = IOHIDManagerOpen(manager, IOOptionBits(options))

    if result == kIOReturnExclusiveAccess {
        log("独占失败：设备已被其他进程占用（是不是还有旧的 HeadsetKey 在跑？pkill HeadsetKey 再试）")
        exit(1)
    }
    if result != kIOReturnSuccess {
        log("HID 打开失败: 0x\(String(result, radix: 16))")
        exit(1)
    }
    let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
    if devices.isEmpty {
        log("没找到内置插孔的 Headset 设备（耳机没插？或这台机器的插孔不解码线控）")
    } else {
        log("已独占 Headset 设备（\(devices.count) 个）")
    }
}

// MARK: - main

let args = Array(CommandLine.arguments.dropFirst())
if let first = args.first, ["devices", "watch", "run"].contains(first) {
    mode = first
}
if args.contains("--no-seize") {
    Runner.shared.seize = false
}

// 没有参数 = 用户从访达双击启动。只打开设置窗口，不动图标偏好。
// 开机自启带 run 参数，两种情况都尊重你保存的图标设置。
let manualLaunch = args.isEmpty

// 命令行控制：headset-key toggle / pause / resume
if let cmd = args.first, ["toggle", "pause", "resume", "settings"].contains(cmd) {
    let bundleID = "com.songzz.headsetkey"
    let alive = daemonRunning()
    log("CLI \(cmd)：守护进程在运行=\(alive)")

    if alive {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(bundleID).\(cmd)"), object: nil, userInfo: nil, deliverImmediately: true)
        usleep(300_000)   // 通知是异步的，等它投递完再退出
    } else if cmd == "toggle" || cmd == "settings" {
        // 没有守护进程：拉起来。settings 不带参数 → 启动后直接开设置窗口
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = (cmd == "settings")
        cfg.arguments = (cmd == "settings") ? [] : ["run"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in }
        usleep(300_000)
    }
    exit(0)
}

if mode == "devices" {
    enumerateDevices()
    exit(0)
}

Runner.shared.config = loadConfig()
log("已启动 (seize=\(Runner.shared.seize))")
var canPost = CGPreflightPostEventAccess()
if !canPost {
    CGRequestPostEventAccess()
    canPost = CGPreflightPostEventAccess()
}
log("按键注入权限: \(canPost ? "已授权" : "未授权 —— 已弹窗请求，请勾选 HeadsetKey 后重启") （AXIsProcessTrusted=\(AXIsProcessTrusted())）")
log("配置: \(configURL().path)")

startHeadset()
if mode == "run" {
    writePIDFile()
    atexit(removePIDFile)
}
if mode == "run" {
    writePIDFile()
    atexit(removePIDFile)
}

signal(SIGINT) { _ in exit(0) }
signal(SIGTERM) { _ in exit(0) }


// MARK: - 诊断：发送一次系统音量键，验证事件注入是否真的生效

func postVolumeUp() {
    for down in [true, false] {
        let flagBits = down ? 0x0A : 0x0B
        let data1 = (0 << 16) | (flagBits << 8)
        guard let ev = NSEvent.otherEvent(with: .systemDefined,
                                          location: .zero,
                                          modifierFlags: [],
                                          timestamp: 0,
                                          windowNumber: 0,
                                          context: nil,
                                          subtype: 8,
                                          data1: data1,
                                          data2: -1) else { continue }
        ev.cgEvent?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    log("诊断: 已发送音量+1（若音量真的变大，说明按键注入正常）")
}



// MARK: - 开机自启（LaunchAgent 开关）

let launchAgentLabel = "com.songzz.headsetkey"

func launchAgentPlistURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
}

func launchAgentInstalled() -> Bool {
    FileManager.default.fileExists(atPath: launchAgentPlistURL().path)
}

// true = 已禁用开机启动
func launchAgentDisabled() -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["print-disabled", "gui/\(getuid())"]
    let pipe = Pipe()
    p.standardOutput = pipe
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let out = String(data: data, encoding: .utf8) else { return false }
    for line in out.split(separator: "\n") where line.contains(launchAgentLabel) {
        return line.contains("true")
    }
    return false
}

func setLaunchAgentDisabled(_ disabled: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = [disabled ? "disable" : "enable", "gui/\(getuid())/\(launchAgentLabel)"]
    try? p.run()
    p.waitUntilExit()
}

// MARK: - 守护进程存活判断（PID 文件）

func pidFileURL() -> URL {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/HeadsetKey")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("pid")
}

func writePIDFile() {
    try? "\(getpid())".write(to: pidFileURL(), atomically: true, encoding: .utf8)
}

func removePIDFile() {
    try? FileManager.default.removeItem(at: pidFileURL())
}

func daemonRunning() -> Bool {
    guard let text = try? String(contentsOf: pidFileURL(), encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
    return kill(pid, 0) == 0
}

// MARK: - 暂停 / 恢复（把设备还给系统）

var hidPaused = false

func pauseHID() {
    guard !hidPaused else { return }
    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    hidPaused = true
    statusItem.button?.appearsDisabled = true
    log("已暂停：设备已归还系统，耳机键恢复原生行为")
}

func resumeHID() {
    guard hidPaused else { return }
    let options = Runner.shared.seize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone
    let r = IOHIDManagerOpen(manager, IOOptionBits(options))
    if r == kIOReturnSuccess {
        hidPaused = false
        statusItem.button?.appearsDisabled = false
        log("已恢复：重新接管耳机键")
    } else {
        log("恢复失败 0x\(String(r, radix: 16))")
    }
}

func toggleHID() {
    if hidPaused { resumeHID() } else { pauseHID() }
}

// MARK: - 菜单栏图标显示开关

let showIconKey = "ShowMenuBarIcon"

func menuBarIconEnabled() -> Bool {
    UserDefaults.standard.object(forKey: showIconKey) as? Bool ?? true
}

func setMenuBarIcon(_ on: Bool) {
    UserDefaults.standard.set(on, forKey: showIconKey)
    statusItem.isVisible = on
}

// MARK: - 设置界面

final class SettingsController: NSObject {
    static let shared = SettingsController()

    private var window: NSWindow?
    private var rows: [(key: String, kind: NSPopUpButton, value: NSTextField, record: NSButton, hold: NSButton)] = []
    private var monitor: Any?
    private var recordingRow: Int?
    private var hintLabel: NSTextField?
    private var loginCheck: NSButton?
    private var iconCheck: NSButton?
    private var gapSlider: NSSlider?
    private var gapField: NSTextField?

    // 0 不动作 1 播放暂停 2 上一曲 3 下一曲 4 映射键盘 5 运行命令
    private let kindTitles = ["不动作", "播放 / 暂停", "上一曲", "下一曲", "映射键盘", "运行命令"]
    private let kindHelp = [
        "不动作：这个手势什么也不做。",
        "播放 / 暂停：发送系统媒体键，控制当前在放的音乐。",
        "上一曲：发送系统媒体键，切到上一首。",
        "下一曲：发送系统媒体键，切到下一首。",
        "映射键盘：发送一个键盘组合键；勾上「按住」，则在按住耳机键期间一直按住该键。",
        "运行命令：调用 shell 执行任意命令。",
    ]
    private let gestures: [(key: String, title: String)] = [
        (".", "单击"), ("..", "双击"), ("-", "长按"),
    ]

    // 列宽（固定，保证各行对齐）
    private let wGesture: CGFloat = 92
    private let wKind: CGFloat = 130
    private let wValue: CGFloat = 172
    private let wRecord: CGFloat = 62
    private let wHold: CGFloat = 62
    private let gap: CGFloat = 12

    private var rowWidth: CGFloat {
        wGesture + wKind + wValue + wRecord + wHold + gap * 4
    }

    func show() {
        log("打开设置窗口")
        if window == nil { build() }
        reload()
        refreshLoginState()
        refreshIconState()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    private func text(_ s: String, bold: Bool = false, dim: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? NSFont.systemFont(ofSize: 13, weight: .semibold)
                      : NSFont.systemFont(ofSize: 13)
        if dim { l.textColor = .secondaryLabelColor }
        return l
    }

    /// 固定宽度的容器：内部控件隐藏时容器仍占位，列宽不会跳动
    private func holder(_ width: CGFloat, _ inner: NSView) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: width).isActive = true
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            inner.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func hstack(_ views: [NSView], width: CGFloat? = nil) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = gap
        s.translatesAutoresizingMaskIntoConstraints = false
        if let w = width { s.widthAnchor.constraint(equalToConstant: w).isActive = true }
        return s
    }

    private func build() {
        // 表头
        let h1 = text("耳机按键手势", bold: true, dim: true)
        h1.widthAnchor.constraint(equalToConstant: wGesture).isActive = true
        let h2 = text("功能", bold: true, dim: true)
        h2.widthAnchor.constraint(equalToConstant: wKind).isActive = true
        let h3 = text("按键", bold: true, dim: true)
        h3.widthAnchor.constraint(equalToConstant: wValue).isActive = true
        let header = hstack([h1, h2, h3, NSView(), NSView()], width: rowWidth)

        var items: [NSView] = [header]

        for g in gestures {
            let name = text(g.title, bold: true)
            name.widthAnchor.constraint(equalToConstant: wGesture).isActive = true

            let kind = NSPopUpButton(frame: .zero, pullsDown: false)
            kind.addItems(withTitles: kindTitles)
            kind.translatesAutoresizingMaskIntoConstraints = false
            kind.widthAnchor.constraint(equalToConstant: wKind).isActive = true
            kind.target = self
            kind.action = #selector(kindChanged(_:))

            let value = NSTextField(string: "")
            value.placeholderString = "如 rcmd+o"

            let record = NSButton(title: "录制", target: self, action: #selector(recordTapped(_:)))
            record.bezelStyle = .rounded

            let hold = NSButton(checkboxWithTitle: "按住", target: self, action: #selector(holdToggled))

            let row = hstack([
                name, kind,
                holder(wValue, value),
                holder(wRecord, record),
                holder(wHold, hold),
            ], width: rowWidth)

            items.append(row)
            rows.append((g.key, kind, value, record, hold))
        }

        // 单击/双击判定间隔
        let gapLabel = text("双击判定间隔", dim: true)
        gapLabel.widthAnchor.constraint(equalToConstant: wGesture).isActive = true

        let slider = NSSlider(value: 250, minValue: 100, maxValue: 500, target: self, action: #selector(gapSliderChanged(_:)))
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        gapSlider = slider

        let field = NSTextField(string: "250")
        field.alignment = .right
        field.target = self
        field.action = #selector(gapFieldChanged(_:))
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 56).isActive = true
        gapField = field

        let unit = text("毫秒", dim: true)
        let gapRow = hstack([gapLabel, slider, field, unit, NSView()], width: rowWidth)

        let gapNote = text("数值越小单击越快，但双击要在间隔内完成；未配置双击动作时此值不生效。", dim: true)
        gapNote.font = NSFont.systemFont(ofSize: 11)
        gapNote.lineBreakMode = .byWordWrapping
        gapNote.translatesAutoresizingMaskIntoConstraints = false
        gapNote.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true

        // 分隔线
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true

        // 底部：开机自启 + 保存（保存贴右）
        let login = NSButton(checkboxWithTitle: "开机自动启动", target: self, action: #selector(loginToggled(_:)))
        loginCheck = login
        let icon = NSButton(checkboxWithTitle: "显示菜单栏图标", target: self, action: #selector(iconToggled(_:)))
        iconCheck = icon
        let save = NSButton(title: "保存", target: self, action: #selector(saveTapped))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let bottom = hstack([login, icon, spacer, save], width: rowWidth)

        let hint = text("", dim: true)
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.lineBreakMode = .byWordWrapping
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        hintLabel = hint

        items.append(gapRow)
        items.append(gapNote)
        items.append(sep)
        items.append(bottom)
        items.append(hint)

        let stack = NSStackView(views: items)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        stack.setCustomSpacing(16, after: items[items.count - 4])   // 表格与分隔线之间留宽一点
        stack.setCustomSpacing(14, after: sep)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "HeadsetKey"
        w.isReleasedWhenClosed = false
        w.contentView = container
        w.setContentSize(container.fittingSize)
        w.center()
        window = w
    }

    private func reload() {
        let gap = Runner.shared.config.gapMs ?? 250
        gapSlider?.doubleValue = Double(gap)
        gapField?.stringValue = "\(gap)"

        for (i, row) in rows.enumerated() {
            row.hold.state = .off
            guard let def = Runner.shared.config.patterns[row.key] else {
                row.kind.selectItem(at: 0)
                row.value.stringValue = ""
                update(i)
                continue
            }
            if let v = def.media {
                let idx: Int
                switch v {
                case "prev": idx = 2
                case "next": idx = 3
                default: idx = 1
                }
                row.kind.selectItem(at: idx)
                row.value.stringValue = ""
            } else if let v = def.holdKeys {
                row.kind.selectItem(at: 4)
                row.value.stringValue = v
                row.hold.state = (row.key == "-") ? .on : .off
            } else if let v = def.keys {
                row.kind.selectItem(at: 4)
                row.value.stringValue = v
            } else if let v = def.exec {
                row.kind.selectItem(at: 5)
                row.value.stringValue = v
            } else {
                row.kind.selectItem(at: 0)
                row.value.stringValue = ""
            }
            update(i)
        }
    }

    private func update(_ i: Int) {
        let idx = rows[i].kind.indexOfSelectedItem
        let gesture = gestures.first { $0.key == rows[i].key }?.title ?? ""
        hintLabel?.stringValue = "\(gesture) → " + kindHelp[idx]

        rows[i].value.isHidden = !(idx == 4 || idx == 5)
        rows[i].record.isHidden = (idx != 4)
        rows[i].hold.isHidden = !(idx == 4 && rows[i].key == "-")
        rows[i].value.placeholderString = (idx == 5) ? "shell 命令" : "如 rcmd+o"
    }

    @objc private func kindChanged(_ sender: NSPopUpButton) {
        guard let i = rows.firstIndex(where: { $0.kind === sender }) else { return }
        update(i)
    }

    @objc private func holdToggled() {}

    @objc private func gapSliderChanged(_ sender: NSSlider) {
        let v = Int(sender.doubleValue.rounded())
        gapField?.stringValue = "\(v)"
        Runner.shared.config.gapMs = v
    }

    @objc private func gapFieldChanged(_ sender: NSTextField) {
        let v = max(100, min(500, Int(sender.stringValue) ?? 250))
        sender.stringValue = "\(v)"
        gapSlider?.doubleValue = Double(v)
        Runner.shared.config.gapMs = v
    }

    private func refreshLoginState() {
        guard let login = loginCheck else { return }
        if !launchAgentInstalled() {
            login.state = .off
            login.isEnabled = false
            login.title = "开机自动启动（需先运行 install.sh）"
        } else {
            login.isEnabled = true
            login.title = "开机自动启动"
            login.state = launchAgentDisabled() ? .off : .on
        }
    }

    private func refreshIconState() {
        iconCheck?.state = menuBarIconEnabled() ? .on : .off
    }

    @objc private func iconToggled(_ sender: NSButton) {
        setMenuBarIcon(sender.state == .on)
        log("菜单栏图标: \(sender.state == .on ? "显示" : "隐藏")")
    }

    @objc private func loginToggled(_ sender: NSButton) {
        let wantOff = (sender.state == .off)
        setLaunchAgentDisabled(wantOff)
        log("开机自启: \(wantOff ? "已关闭" : "已开启")")
        refreshLoginState()
    }

    @objc private func recordTapped(_ sender: NSButton) {
        guard let idx = rows.firstIndex(where: { $0.record === sender }) else { return }
        stopRecording()
        recordingRow = idx
        sender.title = "按键…"

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let i = self.recordingRow else { return event }
            if event.keyCode == 53 {
                self.stopRecording()
                return nil
            }
            let spec = Self.spec(from: event)
            if !spec.isEmpty { self.rows[i].value.stringValue = spec }
            self.stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if let i = recordingRow { rows[i].record.title = "录制" }
        recordingRow = nil
    }

    private static func spec(from event: NSEvent) -> String {
        var parts: [String] = []
        let flags = event.modifierFlags
        let deviceBits = UInt64(flags.rawValue & 0xFFFF)

        if flags.contains(.function) { parts.append("fn") }
        if flags.contains(.control) { parts.append(deviceBits & 0x2000 != 0 ? "rctrl" : "ctrl") }
        if flags.contains(.option) { parts.append(deviceBits & 0x40 != 0 ? "ropt" : "opt") }
        if flags.contains(.shift) { parts.append(deviceBits & 0x04 != 0 ? "rshift" : "shift") }
        if flags.contains(.command) { parts.append(deviceBits & 0x08 != 0 ? "lcmd" : "rcmd") }
        guard let name = keyCodes.first(where: { $0.value == event.keyCode })?.key else { return "" }
        parts.append(name)
        return parts.joined(separator: "+")
    }

    @objc private func saveTapped() {
        var patterns: [String: [String: String]] = [:]
        for row in rows {
            let value = row.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch row.kind.indexOfSelectedItem {
            case 1: patterns[row.key] = ["media": "playpause"]
            case 2: patterns[row.key] = ["media": "prev"]
            case 3: patterns[row.key] = ["media": "next"]
            case 4:
                if !value.isEmpty {
                    let canHold = (row.key == "-")
                    patterns[row.key] = (canHold && row.hold.state == .on)
                        ? ["holdKeys": value] : ["keys": value]
                }
            case 5: if !value.isEmpty { patterns[row.key] = ["exec": value] }
            default: break
            }
        }
        let gap = max(100, min(500, Int(gapField?.stringValue ?? "250") ?? 250))
        let payload: [String: Any] = ["longPressMs": 300, "gapMs": gap, "patterns": patterns]
        if let data = try? JSONSerialization.data(withJSONObject: payload,
                                                 options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: configURL())
        }
        Runner.shared.config = loadConfig()
        log("设置已保存并生效")
        window?.close()
    }
}

// MARK: - 菜单栏

final class MenuController: NSObject {
    @objc func togglePause(_ sender: NSMenuItem) {
        toggleHID()
        sender.title = hidPaused ? "恢复（接管耳机键）" : "暂停（归还耳机键）"
    }
    @objc func reload() {
        Runner.shared.config = loadConfig()
        log("配置已重新载入")
    }
    @objc func openSettings() {
        SettingsController.shared.show()
    }
    @objc func openConfig() {
        NSWorkspace.shared.open(configURL())
    }
    @objc func checkPermission() {
        let ok = AXIsProcessTrusted()
        log("权限复查: 辅助功能 \(ok ? "已授权" : "仍未授权")")
        if !ok {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
    }
    @objc func testKeys() {
        log("权限(测试前): \(AXIsProcessTrusted() ? "已授权" : "未授权")")
        postVolumeUp()
    }
    @objc func quit() {
        NSApp.terminate(nil)
    }
}

let menuController = MenuController()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
if let button = statusItem.button {
    if let img = NSImage(systemSymbolName: "headphones", accessibilityDescription: "HeadsetKey") {
        button.image = img
    } else {
        button.title = "HK"
    }
}

let menu = NSMenu()
let statusLine = NSMenuItem(title: "耳机键已接管", action: nil, keyEquivalent: "")
statusLine.isEnabled = false
menu.addItem(statusLine)
menu.addItem(.separator())

let pauseItem = NSMenuItem(title: "暂停（归还耳机键）", action: #selector(MenuController.togglePause), keyEquivalent: "p")
pauseItem.target = menuController
menu.addItem(pauseItem)

let reloadItem = NSMenuItem(title: "重新载入配置", action: #selector(MenuController.reload), keyEquivalent: "r")
reloadItem.target = menuController
menu.addItem(reloadItem)

let settingsItem = NSMenuItem(title: "设置…", action: #selector(MenuController.openSettings), keyEquivalent: ",")
settingsItem.target = menuController
menu.addItem(settingsItem)

let configItem = NSMenuItem(title: "打开配置文件…", action: #selector(MenuController.openConfig), keyEquivalent: "")
configItem.target = menuController
menu.addItem(configItem)

menu.addItem(.separator())
let permItem = NSMenuItem(title: "检查辅助功能权限", action: #selector(MenuController.checkPermission), keyEquivalent: "")
permItem.target = menuController
menu.addItem(permItem)

let testItem = NSMenuItem(title: "诊断：发一次音量+1", action: #selector(MenuController.testKeys), keyEquivalent: "")
testItem.target = menuController
menu.addItem(testItem)

menu.addItem(.separator())
let quitItem = NSMenuItem(title: "退出", action: #selector(MenuController.quit), keyEquivalent: "q")
quitItem.target = menuController
menu.addItem(quitItem)

statusItem.menu = menu
statusItem.isVisible = menuBarIconEnabled()

final class AppDelegate: NSObject, NSApplicationDelegate {
    // 图标被隐藏后，双击 App 或从访达打开，都会走这里
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsController.shared.show()
        return true
    }
}

// 供命令行 / 快捷指令调用
let dnc = DistributedNotificationCenter.default()
dnc.addObserver(forName: Notification.Name("com.songzz.headsetkey.toggle"), object: nil, queue: .main) { _ in toggleHID() }
dnc.addObserver(forName: Notification.Name("com.songzz.headsetkey.pause"), object: nil, queue: .main) { _ in pauseHID() }
dnc.addObserver(forName: Notification.Name("com.songzz.headsetkey.resume"), object: nil, queue: .main) { _ in resumeHID() }
dnc.addObserver(forName: Notification.Name("com.songzz.headsetkey.settings"), object: nil, queue: .main) { _ in
    SettingsController.shared.show()
}

// 图标被隐藏后，用 `HeadsetKey settings` 可以把图标找回来并打开设置
if manualLaunch || CommandLine.arguments.contains("settings") {
    SettingsController.shared.show()
}

let appDelegate = AppDelegate()
app.delegate = appDelegate

app.run()
