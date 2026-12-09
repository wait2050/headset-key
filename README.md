# HeadsetKey

把 3.5mm 有线耳机的线控按键变成任意快捷键。macOS 菜单栏小工具，纯 Swift，无第三方依赖。

## 为什么需要它

Mac 上长按耳机键会唤起 Siri，这个绑定改不掉，也没法让它去干别的事。

HeadsetKey 的做法是从根上绕开：直接**独占**插孔上的 HID 设备（`kIOHIDOptionsTypeSeizeDevice`），系统再也收不到这个按键，Siri 不会抢，音乐也不会被误暂停。然后按键事件由自己解析，单击、双击、长按分别映射成你要的动作。

## 要求

- macOS 14 或更新（在 macOS 27.2 / Mac mini M4 上实测）
- 3.5mm 四极插头、带麦克风的**有线**耳机（蓝牙耳机不适用，见文末）
- Xcode Command Line Tools（`xcode-select --install`）

## 安装

```bash
git clone https://github.com/wait2050/headset-key.git
cd headset-key

./make-cert.sh   # 一次性：创建固定签名身份
./install.sh     # 编译、打包到 ~/Applications、注册开机自启
```

`make-cert.sh` 会在登录钥匙串里建一个自签名代码签名证书。这一步是必需的：ad-hoc 签名每次编译都会变指纹，系统里授过的权限会立刻失效，改了代码就得重新授权一遍。有了固定身份，授权一次就长期有效。

安装后到 **系统设置 → 隐私与安全性** 里给 `HeadsetKey` 打开：

- **输入监控**：读取耳机按键，必需
- **辅助功能**：模拟按键，必需

## 使用

菜单栏出现耳机图标，点 **设置…**（或 `⌘,`）：

左边是固定的三种手势，右边选功能：

| 手势 | 可选功能 |
| --- | --- |
| 单击 | 不动作 / 播放 / 暂停 / 上一曲 / 下一曲 / 映射键盘（可勾「按住」）/ 运行命令 |
| 双击 | 同上 |
| 长按 | 同上 |

- **播放暂停、上一曲、下一曲**：直接发媒体键，不用填参数
- **映射键盘**：发一个键盘组合键，如 `rcmd+o`。右侧「按住」勾上后，按住耳机键期间会一直按住这个键（适合「按住说话」的语音输入）；不勾则按下松开一次
- **运行命令**：调用 shell 执行任意命令

界面上每个选项下方会实时显示该动作的含义。

点「录制」后直接按键盘，会自动填入组合键，包括左右修饰键。

也可以直接改 `~/.config/headset-key/config.json`：

```json
{
  "longPressMs": 300,
  "gapMs": 400,
  "patterns": {
    ".":  { "media": "playpause" },
    "..": { "media": "next" },
    "-":  { "holdKeys": "rcmd+o" }
  }
}
```

修饰键写法：`cmd` / `lcmd` / `rcmd`、`shift` / `rshift`、`opt` / `ropt`、`ctrl` / `fn`。改完在菜单里点「重新载入配置」即可生效。

日志在 `~/Library/Logs/HeadsetKey.log`。

## 实现要点

1. **独占**：`IOHIDManagerSetDeviceMatching` 只匹配 `Transport=Audio` + `Product=Headset`，然后在 `IOHIDManagerOpen` 时直接传 `kIOHIDOptionsTypeSeizeDevice`。不能先共享打开再逐设备抢，那样只是引用计数 +1，独占不生效，Siri 照抢。
2. **手势**：用 `IOHIDValueGetTimeStamp` 的按下/松开时间差区分单击与长按，`gapMs` 内没有后续按键即判定为一次单击。
3. **按键注入**：`CGEvent` + `cghidEventTap`。要区分左右修饰键的话，光设 `CGEventFlags.command` 不够，还得在 flags 低位或上设备位（`0x08` 左 Command、`0x10` 右 Command），否则微信输入法这类按物理键记录快捷键的 App 会认不出来。
4. **权限**：发布按键事件要用 `CGPreflightPostEventAccess()` / `CGRequestPostEventAccess()`，不能用 `AXIsProcessTrusted()`，两者在 TCC 里不是同一回事。

## 已知问题

- **微信输入法「按住说话」录不到声音**：快捷键能正常唤起语音输入面板，但录到的是静音。怀疑微信在按住期间检查内核硬件键状态，而 `CGEvent` 注入改不了这个状态。键盘手动按住则正常。免提模式（`fn+space`）是一条可能的绕行路径，尚未验证。
- 只支持内置 3.5mm 插孔。蓝牙耳机的长按是耳机固件通过 HFP 直接通知系统的，第三方程序拿不到，也没法改。
- 未在 Intel Mac 上测试。

## 许可

MIT
