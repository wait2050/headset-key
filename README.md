# HeadsetKey

把 3.5mm 有线耳机的线控按键，变成一块可编程的按键。macOS 菜单栏工具，Swift 编写，无第三方依赖。

**[下载预编译包](../../releases)** · 或从源码编译

## 它解决什么问题

Mac 把长按耳机键绑给了 Siri，这个绑定改不掉，也没法让它去干别的事。

HeadsetKey 绕开这个限制：直接**独占**插孔上的 HID 设备，系统从此收不到这个按键，Siri 不会抢，音乐也不会被误暂停。按键交给你来分配。

## 两个核心功能

### 一、耳机键 → 任意键盘快捷键

单击、双击、长按，三种手势各自映射成一个键盘组合键，用来触发任何软件的任何快捷键。

- 双击 → `⌘⇧V` 呼出剪贴板历史
- 长按 → `⌃⌥Space` 打开启动器
- 单击 → 播放 / 暂停，保持耳机键原本的音乐控制

组合键支持修饰键的左右区分（`rcmd` 右 Command、`lcmd` 左 Command、`ropt` 右 Option……）。这一点在 macOS 上很容易被忽略：`CGEvent` 默认只带「Command 被按下」这个通用位，而输入法这类按物理键记录快捷键的软件读的是设备相关位，不带左右信息它就认不出来。

### 二、耳机键 → 语音输入

按住耳机键说话，松手结束，文字落到当前光标处。

原理是把「按住」这个动作原样转发出去：按住耳机键期间，程序持续按住你指定的组合键；松手时同步松开。对于支持「按住说话」的输入法，这等于把耳机键变成了一个对讲机按钮。

> **注意**：微信输入法的「按住说话」实测能唤出面板但录不到声音，推测它在这期间检查内核硬件键状态，而合成事件改不了这个状态。详见下方「已知问题」。其它支持按住说话的输入法未逐一测试。

两种功能是并列的：同一个按键，三种手势，可以分别承担不同任务。

## 安装

### 方式一：下载预编译包

1. 从 [Releases](../../releases) 下载 `HeadsetKey-x.y.z.zip`，解压后把 `HeadsetKey.app` 拖进「应用程序」
2. 首次打开会被 Gatekeeper 拦下（未公证），到 **系统设置 → 隐私与安全性** 点「仍要打开」
3. 按提示授权，或在 **隐私与安全性** 里手动给 `HeadsetKey` 打开：
   - **输入监控** —— 读取耳机按键，必需
   - **辅助功能** —— 模拟按键，必需
4. 勾选设置里的「开机自动启动」，或把 App 加入登录项

### 方式二：从源码编译

需要 Xcode Command Line Tools（`xcode-select --install`）。

```bash
git clone https://github.com/wait2050/headset-key.git
cd headset-key

./make-cert.sh   # 一次性：创建固定签名身份
./install.sh     # 编译、打包到 ~/Applications、注册开机自启
```

`make-cert.sh` 不是可选项。ad-hoc 签名每次编译都会变指纹，系统里授过的权限会立刻失效，改一行代码就得重新授权一遍。有了固定身份，授权一次长期有效。

## 使用

菜单栏出现耳机图标，点 **设置…**（`⌘,`）：

| 耳机按键手势 | 可选功能 |
| --- | --- |
| 单击 | 不动作 / 播放暂停 / 上一曲 / 下一曲 / 映射键盘 / 运行命令 |
| 双击 | 同上 |
| 长按 | 同上 |

- **播放暂停、上一曲、下一曲**：直接发媒体键，不用填参数
- **映射键盘**：填一个组合键。长按这一行还可以勾「按住」，勾上后按住耳机键期间会一直按住该键（按住说话用），不勾则按下松开一次
- **运行命令**：调用 shell 执行任意命令

界面上每个选项下方会实时显示该动作的含义。点「录制」后直接按键盘即可自动填入组合键，包括左右修饰键。

设置里还可以关掉菜单栏图标。关掉之后如果想找回来：

- **双击 `HeadsetKey.app`** —— 会自动恢复图标并打开设置窗口
- 或者命令行：

```bash
/Applications/HeadsetKey.app/Contents/MacOS/HeadsetKey settings
```

原理：开机自启时启动参数带 `run`，沿用你保存的图标偏好；手动双击没有参数，视为"用户想找设置"，强制显示图标并开窗。

也可以直接改 `~/.config/headset-key/config.json`：

```json
{
  "longPressMs": 300,
  "gapMs": 400,
  "patterns": {
    ".":  { "media": "playpause" },
    "..": { "keys": "lcmd+shift+v" },
    "-":  { "holdKeys": "rcmd+o" }
  }
}
```

`longPressMs` 是长按判定阈值，`gapMs` 是单击与双击的区分间隔。修饰键写法：`cmd` / `lcmd` / `rcmd`、`shift` / `rshift`、`opt` / `ropt`、`ctrl` / `fn`。改完在菜单里点「重新载入配置」。

日志：`~/Library/Logs/HeadsetKey.log`

## 要求

- macOS 14 或更新（在 macOS 27.2 / Mac mini M4 上实测）
- 3.5mm 四极插头、带麦克风的**有线**耳机（蓝牙耳机不适用）
- 预编译包为 Apple Silicon 版本

## 实现要点

1. **独占**：`IOHIDManagerSetDeviceMatching` 只匹配 `Transport=Audio` + `Product=Headset`，然后在 `IOHIDManagerOpen` 时直接传 `kIOHIDOptionsTypeSeizeDevice`。不能先共享打开再逐设备抢 —— 那样只是引用计数加一，独占不生效，Siri 照抢。
2. **手势**：用按键的按下 / 松开时间差区分单击与长按，`gapMs` 内没有后续按键才判定为一次单击。
3. **按键注入**：`CGEvent` + `cghidEventTap`。要区分左右修饰键，除了 `CGEventFlags.command` 还得在 flags 低位或上设备位（`0x08` 左 Command、`0x10` 右 Command）。
4. **权限**：发布按键事件要用 `CGPreflightPostEventAccess()` / `CGRequestPostEventAccess()`，不能用 `AXIsProcessTrusted()` —— 两者在 TCC 里不是同一回事，用后者会出现「系统里明明开着、程序认为没开」。

## 已知问题

- **微信输入法「按住说话」录不到声音**：快捷键能正常唤起语音输入面板，但录到的是静音；键盘手动按住则正常。推测微信在按住期间检查内核硬件键状态，`CGEvent` 注入改不了这个状态。免提模式（`fn+space`）是一条可能的绕行路径，尚未验证。
- **只支持内置 3.5mm 插孔**。蓝牙耳机的长按是耳机固件通过 HFP 直接通知系统的，第三方程序既拿不到也改不了。
- **未在 Intel Mac 上测试**，仅验证了 Apple Silicon。
- **预编译包未公证**，首次启动需要手动放行。

## 打包

```bash
./package.sh 1.0.0     # 输出 dist/HeadsetKey-1.0.0.zip
```

## 许可

MIT
