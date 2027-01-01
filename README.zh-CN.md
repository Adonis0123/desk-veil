<p align="center">
  <img src="docs/icon.svg" width="64" height="64" alt="DeskVeil 应用图标">
</p>

<h1 align="center">DeskVeil</h1>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="#安装">安装</a> ·
  <a href="#日常使用">日常使用</a> ·
  <a href="#它做什么">工作原理与护屏</a> ·
  <a href="#命令行">命令行</a> ·
  <a href="#安全模型">安全模型</a>
</p>

<p align="center">
  <strong>让所有屏幕变黑护屏，Mac 保持解锁与唤醒，本机 AI 照常干活。</strong><br>
  离开座位按 <kbd>⌃⌥L</kbd>，像平时锁屏一样顺手。内建屏关闭背光、OLED 显示纯黑、外接 LCD 降至最低背光，同时 AI agent 照常截屏、操作浏览器与输入文字。回来按一下 <kbd>Esc</kbd> 秒恢复。
</p>

<p align="center">
  <a href="#安装"><img alt="macOS 26+ Apple 芯片" src="https://img.shields.io/badge/macOS-26%2B%20Apple%20silicon-202b43?style=flat&amp;logo=apple&amp;logoColor=white"></a>
  <a href="https://github.com/Adonis0123/desk-veil/actions/workflows/ci.yml"><img alt="macOS 构建与测试" src="https://github.com/Adonis0123/desk-veil/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Adonis0123/desk-veil/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/Adonis0123/desk-veil?style=flat&amp;color=007aff"></a>
  <a href="LICENSE"><img alt="MIT 许可证" src="https://img.shields.io/badge/License-MIT-24736a?style=flat"></a>
</p>

<p align="center">
  <strong><a href="https://github.com/Adonis0123/desk-veil/releases/latest/download/DeskVeil.dmg">↓ macOS 安装包 (.dmg)</a></strong> · macOS 26+ · Apple 芯片 · <a href="https://github.com/Adonis0123/desk-veil/releases/latest">版本说明</a> · <a href="#安装">安装说明</a>
</p>

<p align="center">
  <img src="docs/assets/panel-idle-zh.png" width="324" alt="DeskVeil 菜单栏面板，浅色外观">
  <img src="docs/assets/panel-active-dark-zh.png" width="324" alt="DeskVeil 菜单栏面板，护屏中，深色外观">
</p>

macOS 自带锁屏（<kbd>⌃⌘Q</kbd>）会锁住会话并让本机 AI 失去画面。DeskVeil 在不锁屏的前提下黑屏护屏——关闭 Apple 内建屏 Mini-LED 背光、让外接 OLED 显示纯黑，并通过 DDC/CI 自动将外接 LCD 背光降到最低。

## 安装

需要 **macOS 26 或更高版本**，**Apple 芯片**。

当前社区版由开发者自行签名，未经 Apple 公证。请用 **Safari 或 Chrome** 直接**[下载 DeskVeil.dmg](https://github.com/Adonis0123/desk-veil/releases/latest/download/DeskVeil.dmg)**（`DeskVeil-<版本号>.zip` 仅供应用内自动更新使用）。不要在 Mac App Store 版飞书、微信等沙盒聊天应用内保存安装包——沙盒可能给文件加 `0x0004` 隔离标记，导致点「仍要打开」后仍报 `-10810` 或 `Operation not permitted`；遇到这种情况，请用浏览器重新下载。

**在 macOS 15 及以上版本，首次启动 DeskVeil 时需要手动放行一次**（社区版安装包本身不签名，但视系统版本而定，安装包也可能被拦截）。弹窗提示「未打开“DeskVeil”」（英文为 “DeskVeil” Not Opened）且 Apple 无法验证其是否包含恶意软件。意思是 Apple 没有检查过此文件，并没有说查出了恶意软件。

1. 打开前，在终端运行 `shasum -a 256 "$HOME/Downloads/DeskVeil.dmg"`，和[对应版本的发布页](https://github.com/Adonis0123/desk-veil/releases)里 `SHA256SUMS.txt` 的 **DeskVeil.dmg** 那一行逐字比对（也可打开镜像后双击里面的 `Help 安装帮助.html` 在浏览器离线核对）。不一致就删掉文件。
2. 打开 **DeskVeil.dmg**，把 **DeskVeil.app** 拖进「应用程序」，再推出磁盘映像。
3. 从「应用程序」启动 **DeskVeil.app**。系统提示无法验证时，先点**「完成」（Done）**；蓝色的**「移到废纸篓」（Move to Trash）**会删掉应用。
4. 校验值一致且你信任本项目时，打开**系统设置 → 隐私与安全性**，向下滚动到「安全性」，点 **DeskVeil** 旁的**「仍要打开」（Open Anyway）**并确认，然后在屏幕顶部菜单栏找到“划掉的眼睛”图标。若系统连 `DeskVeil.dmg` 也拦截，用同样的方法放行。详见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

**如果提示文件已损坏、包含恶意软件或会损坏电脑，请立即停下来。** 不要打开这份文件。

**应用内自动升级：** 正式发行版内置基于 Ed25519 签名校验的 [Sparkle 2](https://sparkle-project.org/) 自动更新。通过 `DeskVeil.dmg` 装好一次后，新版本会自动在后台检查并下载，在面板点一下**「立即重启」**即可原地升级，不用再开终端重编，也不会丢辅助功能权限；黑屏护屏期间绝不弹窗打断。

<a id="ai-install"></a>
### 让 AI 带我在 Mac 上安装

复制下面这段话，粘贴给 Claude Code、Codex 或其他常用 AI。已经卡住时，只需附上弹窗里的文件名和提示原文（隐去个人信息）。

```text
带我在 Mac 上装好 DeskVeil，并完成一次 ⌃⌥L 黑屏与 Esc 恢复测试。
从我当前画面开始。每次只用中文给一个动作和预期结果，等我回复再继续。
只在不清楚进度时问我看到了什么。跳过已完成的步骤。
安装指南 https://raw.githubusercontent.com/Adonis0123/desk-veil/main/install.md
只用 https://github.com/Adonis0123/desk-veil/releases 的 DeskVeil.dmg。
「Apple 无法验证」既不能证明安全，也不等于检出恶意软件。
若正被这个弹窗挡住，先只提示点「完成」保留文件，等我回复。
核对同版 SHA256SUMS.txt 的 SHA-256。不能读取文件就教我核对，不要猜。
核对来源时只问公开发布页或版本号，不要索要临时下载链接、完整截图或文件。
来源不明、校验不符、文件损坏或明确有害时停止。不要绕过防护或建议 xattr。
改动电脑前先问我，不要索要密码或代我确认系统与辅助功能弹窗。
```

想自行从源码编译？见文末[从源码构建](#从源码构建)。

## 日常使用

1. 离开时按 <kbd>⌃⌥L</kbd>，或在主面板直接设好**无操作自动黑屏**（`1–30 分钟`），人走忘记按也会自动倒计时进黑屏。
2. Mac 保持解锁、不休眠，本机 AI 继续干活。内建屏背光归零，外接 OLED 显示纯黑，支持 DDC 的外接 LCD 自动降至最低背光。
3. 回来按一下 <kbd>Esc</kbd> 立刻恢复。

DeskVeil 常驻菜单栏（划掉的眼睛图标），界面自动跟随系统显示简体中文或英文，也可以在聚焦搜索输入“DeskVeil”打开面板。

主面板只留高频操作（**立即黑屏**、**无操作自动黑屏**、各屏幕实时护屏状态）；点右上角齿轮进入**设置**页。

| 操作 | 方法 |
| --- | --- |
| 立即黑屏 | <kbd>⌃⌥L</kbd>、菜单栏面板**「立即黑屏」**，或 `desk-veil on` |
| 恢复屏幕 | <kbd>Esc</kbd> |
| 紧急恢复 | 4 秒内连按 8 次 <kbd>⌘</kbd>，或运行 `desk-veil off`（不在 PATH 时用 `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off`） |
| 无操作自动黑屏 | 主面板**「无操作自动黑屏」**（`关闭`、`1–30 分钟`；授辅助功能后自动忽略 AI 合成操作与 `cua-driver`，看视频/开会时自动暂停（默认最长 1 小时），并检测系统休眠时间冲突） |
| 外接 LCD 自动降背光 | **设置 → 外接 LCD 自动降背光**（默认开启；通过 DDC `VCP 0x10 = 0` 降至最低亮度，每分钟检查一次，恢复或崩溃时自动还原） |
| 外接屏延时待机 | **设置 → 外接屏延时待机**（**实验功能**，默认关闭；黑屏 5 分钟后用 DDC 待机，恢复时唤醒） |
| 纠正面板类型 | **设置 →** 对应显示器那一行 **→ OLED / LCD**，自动识别有误时使用 |
| 屏蔽物理键鼠 | 主面板顶部**「去授权」**横幅，或**设置 → 辅助功能权限 → 设置** |
| 修改快捷键 | **设置 → 黑屏快捷键 → 修改** |
| 恢复需触控 ID / 密码 | **设置 → 恢复需触控 ID / 密码** |
| 开机自启 | **设置 → 开机自启** |
| 自动更新 | **设置 → 自动检查更新 / 检查更新**（正式 DMG 发行版） |
| 安装 `desk-veil` 命令 | **设置 → 命令行工具 (desk-veil) → 安装** |

### 权限

| 权限 | 用途 | 未授权时 |
| --- | --- | --- |
| 辅助功能（可选） | 黑屏时拦截实体键鼠（含防误按 `⌃⌘Q`），并在自动黑屏计时时过滤 AI 合成输入 | 屏幕照样变黑、自动黑屏仍按系统 HID 空闲工作，但实体键鼠输入会落到遮罩后的应用 |
| 屏幕录制（可选） | 自检截屏是否仍能看到真实桌面 | 跳过自检，状态报 `unknown` |

DeskVeil 不会主动弹权限请求，只在你点击**「去授权」**或**设置 → 辅助功能权限 → 设置**时打开系统授权。未授权时 `Esc` 通过全局快捷键注册保证可恢复，但无法区分人工 `Esc` 与程序合成的 `Esc`。

## 它做什么

| 屏幕类型 | 默认护屏策略 | 实际光学效果 |
| --- | --- | --- |
| Apple 内建屏 | 背光归零 + 键盘背光归零 + 非不透明纯黑遮罩 | 背光级别为 0；未实测发光量 |
| 外接 OLED | 非不透明纯黑（`#000000`）遮罩 + 全零 gamma 表（接口可识别且守护进程运行时），鼠标和 macOS 隐私小圆点也一起变黑 | 像素为纯黑，OLED 不点亮黑色像素；未实测发光量 |
| 外接 LCD | 非不透明纯黑遮罩 + DDC 最低背光（`VCP 0x10 = 0`，支持 DDC 且在设置开启时生效） | 黑画面且背光降至最低（不断连显示器、不挪动窗口） |
| 未知或虚拟屏 | 非不透明纯黑遮罩 | 已遮黑，面板类型未确认 |

- 支持任意多屏；黑屏期间新接显示器立即覆盖，镜像屏幕按同一画面处理。
- 黑屏期间弹出的 macOS 权限弹窗和密码弹窗也会被遮罩盖住，恢复屏幕后再处理即可。有程序录屏或使用麦克风时，macOS 会在右上角显示隐私小圆点；背光已归零的内建屏和写入全零 gamma 表的外接 OLED 上看不到它，请在恢复屏幕后查看。其他屏幕上仍会可见；守护进程不可用或接口无法识别时，OLED 只有黑罩，也仍会可见，此时面板显示**纯黑遮罩**而不是**纯黑关像素**。
- 截屏（`ScreenCaptureKit` / `CGWindowListCreateImage`）仍可拍到遮罩下方真实桌面，AI 不会“失明”。
- 授予辅助功能权限后拦截物理键鼠滚轮与媒体键（`PID == 0`），原样放行其他进程发出的合成输入（`PID > 0`）。
- **防熄屏与锁屏边界：** 黑屏期间持有 `PreventUserIdleDisplaySleep` 和 `PreventUserIdleSystemSleep`（维护者在插电双屏环境观察到连续 1 小时 20 分钟零熄屏、零锁屏，期间 `cua-driver` 与浏览器截屏正常运行）。未黑屏时照常遵循系统原有休眠与锁屏设置。空闲断言**不会**阻止合盖休眠（电池或无外屏）、按电源/触控 ID 键、苹果菜单手动睡眠/锁屏、低电量休眠、未开辅助功能或系统处于安全输入时的 `⌃⌘Q`、锁屏触发角或企业 MDM 策略。
- **系统锁屏自动恢复：** 若黑屏期间触发 macOS 锁屏、切换用户或屏幕真正熄灭，DeskVeil 会立刻自动还原屏幕亮度、键盘背光、DDC 亮度、光标并撤罩，保证锁屏界面正常亮起、解锁后直接回到桌面；已锁屏时拒绝新启动黑屏。
- **崩溃自愈：** 改动任何硬件前，原亮度、键盘背光、DDC 亮度、gamma 表与待机记录都先原子写入本人可读的恢复日志，由 watchdog 守护进程在异常退出后自动还原；守护进程不可用时只启用纯黑遮罩，不改动硬件。
- **面板保养：** 黑屏时 OLED 上没有会留下残影的静态图像，但显示器仍在通电。多家厂商的 OLED 像素维护只在待机或关机后进行，所以长时间黑屏后请让 OLED 真正待机或关机。**外接屏延时待机**会让显示器待机，但能否触发像素维护尚未验证。LCD 降到最低背光时可能仍然亮着，视显示器而定。
- **面板类型识别：** 先看你在设置里的选择，再排除名字标明的虚拟屏，然后看显示器在 EDID 里声明的类型，最后看名字。
- **同型号双屏防误写：** 两台同型号外接显示器通过接口路径区分；无法区分时只加黑罩、不改硬件，避免把 A 屏基准写回 B 屏。

## 命令行

`desk-veil` 位于 `DeskVeil.app/Contents/Helpers/`。可在面板里打开**设置 → 命令行工具 (desk-veil) → 安装**，它会自动优先链接到可写的 `/usr/local/bin`、`/opt/homebrew/bin` 或 `~/.local/bin`。

```text
desk-veil on [--displays all|external|builtin|<id>] [--mode <mode>]
             [--mode-for <id>=<mode>]... [--require-auth] [--json]
desk-veil off [--json]
desk-veil status [--json]
desk-veil displays [--json]
desk-veil doctor [--json]
desk-veil probe [--displays all|external|builtin|<id>] [--mode <mode>] [--live] [--json]
```

| 命令 | 作用 |
| --- | --- |
| `on` | 启动黑屏；App 未运行时后台拉起。 |
| `off` | 紧急恢复；App 未运行时按恢复日志还原硬件。 |
| `status` | 会话状态、每块屏幕状态与检查项。 |
| `displays` | 已连接显示器、不透明 ID 与支持后端（只读）。 |
| `doctor` | 权限、私有符号可用性与恢复日志状态（只读不弹窗）。 |
| `probe` | 检查各屏是否支持指定模式，不改状态；无匹配屏时返回 4。 |
| `probe --live` | 通过运行中的 App 实测黑屏 2 秒后自动恢复并输出实测结果。 |

| 模式 | 做法 | 说明 |
| --- | --- | --- |
| `auto` | 见上表 | 默认 |
| `overlay` | 仅黑色遮罩 | 全屏可用 |
| `brightness` | 背光归零 + 黑罩 | macOS 原生可调亮度的屏幕 |
| `gamma` | 全零 gamma 表 + 黑罩 | 接口可识别的外接 OLED 默认使用；其他屏幕上为**实验功能**。恢复时按每屏原表写回 |
| `ddc-standby` | DDC/CI 待机（`0xD6 = 4`）+ 黑罩 | **实验功能。** 外接屏手动开启，拓扑变动即回滚；严禁写 `0xD6 = 5` 硬关机 |

`--mode` 在不支持的屏幕上自动回退 `auto`；`--mode-for` 严格报错。`--mode-for <id>=auto` 可让单屏保持默认策略。

加 `--json` 后输出符合 [docs/schema/response.v1.schema.json](docs/schema/response.v1.schema.json) 的单个 JSON 对象。自动化脚本请检查 `ready` 字段：仅当全屏覆盖、输入已屏蔽、防休眠生效且守护进程存活时才为 `true`。

| 退出码 | 含义 |
| --- | --- |
| 0 | 成功 |
| 2 | 参数错误 |
| 3 | 缺少权限或需用户操作 |
| 4 | 不支持的显示器、模式或选择 |
| 5 | 认证失败 |
| 6 | 已黑屏但有降级（如未授辅助功能） |
| 7 | 有待恢复项 |
| 8 | App 未运行、正忙或已有不同参数的黑屏会话 |
| 9 | 硬件或内部错误 |

## 安全模型

DeskVeil 是护屏与防窥工具，不是系统锁。

- 会话全程保持解锁，本机 AI、SSH 与屏幕共享均照常可用。
- 默认按一下 `Esc` 即恢复，桌前任何人都能按。
- 打开**设置 → 恢复需触控 ID / 密码**（`--require-auth`，**实验功能**）后，按 `Esc` 会弹出指纹或密码认证；紧急连按 8 次 `⌘` 与 `desk-veil off` 故意跳过认证，避免传感器故障把自己锁在外面。
- 若需要防范桌前人员操作电脑，请直接使用系统锁屏（`⌃⌘Q`）。
- CLI 与 App 通过本人专属目录（`0700`）内的 Unix Socket 通信并校验对端 `uid`，不监听任何网络端口。
- 状态存放在 `~/Library/Application Support/DeskVeil/`（目录 `0700`，文件 `0600`）；输出与日志仅含显示器型号与不透明哈希，不含序列号。

背光、键盘背光与 DDC 接口在运行时动态解析；若未来 macOS 升级移除某私有符号，`desk-veil doctor` 会明确报告，纯黑遮罩仍正常工作。

## 已知问题与实验功能

默认 `auto` 模式负责内建屏背光归零、全屏非不透明纯黑遮罩，以及外接 LCD 可选 DDC 最低背光（`VCP 0x10 = 0`，不断连显示器、不挪动窗口），除非你明确指定或打开**外接屏延时待机**，否则不会触发 DDC 待机（`0xD6 = 4`）。外接 OLED 还会写入全零 gamma 表，恢复时写回原表。以下手动选项仍标为**实验功能**：

- `--mode ddc-standby`：快速热插拔下的隔离与替换显示器唤醒边界仍在打磨；日常用默认 `auto` 即可让 OLED 显示纯黑并让外接 LCD 降到最低背光。
- **外接屏延时待机**：长时间待机和多屏唤醒尚未实测。显示器拒绝待机或布局发生变化时，本次黑屏不再让它待机。显示器所在接口必须能被 DeskVeil 识别。
- `--require-auth` / **恢复需触控 ID / 密码**：认证弹窗 100 ms 轮询抠洞与唤醒失败重试路径仍待加固，尚未真机验收。
- `--mode gamma` 在两台同型号且无独立端口路由的显示器上，仅恢复路径的枚举在热插拔后可能丢失同型歧义标记。`auto` 对这类显示器只加黑罩。
- 真机实测记录见 [docs/facts.md](docs/facts.md)：内建屏背光控制、截屏穿透黑罩和外接 LCD 短时降亮已在 macOS 27.2.1 实测。维护者另外观察到插电 1 小时 20 分钟带 AI 实操静置，但其中没有这一项的测量记录。实际发光量、电池模式长静置、长时间 DDC 待机与触控 ID 弹窗抠洞尚未实测。

## 工作原理

```mermaid
flowchart LR
    hotkey["快捷键、菜单、CLI socket"] --> engine["BlackoutEngine"]
    engine --> model["SessionModel（纯状态机）"]
    engine --> journal["恢复日志"]
    engine --> covers["非不透明的黑色遮罩"]
    engine --> hardware["亮度、键盘、gamma、DDC"]
    engine --> shield["输入屏蔽（event tap）"]
    watchdog["desk-veil --watchdog"] -. "App 已退出" .-> journal
    journal --> restorer["HardwareRestorer"]
```

| 模块 | 职责 |
| --- | --- |
| `VeilCore` | 纯逻辑层：显示器身份、策略、状态机、自动黑屏策略、输入过滤、DDC 策略与恢复日志 |
| `VeilProtocol` | CLI 解析、JSON schema v1、Unix Socket |
| `VeilHardware` | 背光、键盘背光、gamma、DDC、电源断言与恢复器 |
| `VeilMac` | 非不透明黑罩、热插拔监听、输入屏蔽、自动黑屏监控、快捷键与认证 |
| `DeskVeil` | 中英双语菜单栏 App 与 Sparkle 2 自动更新 |
| `desk-veil` | 无界面 CLI 与崩溃恢复 watchdog（从不创建 `NSApplication`） |

两个关键原理：

- **非不透明纯黑遮罩：** 不透明且排除截屏的窗口会让 macOS 对外接屏截出全黑；非不透明透明底再填 `#000000` 可做到肉眼纯黑且 AI 截屏穿透（见 [docs/facts.md](docs/facts.md) F-01 / F-02）。
- **按发送者 PID 分流输入：** 实体硬件事件 `PID == 0` 被拦截，AI 进程合成事件 `PID > 0` 原样放行。

## 从源码构建

需要 macOS 26+（Apple 芯片）和 Command Line Tools（`xcode-select --install`，无需 Xcode）；SwiftPM 会自动拉取 [Sparkle](https://github.com/sparkle-project/Sparkle)。

```sh
git clone https://github.com/Adonis0123/desk-veil.git
cd desk-veil
make install     # 构建、剥离本机路径、签名、安装 DeskVeil.app 并链接 desk-veil
make uninstall   # 退出 DeskVeil、卸载 App 并移除软链
make test        # 核心不变量单元测试
make build       # 构建发布二进制到 build/bin.noindex/
make clean
```

`make install` 调用 `scripts/install.sh`（可通过 `ARGS` 传参，如 `make install ARGS="--app-dir $HOME/Applications --no-launch"`）：

| 参数 | 作用 |
| --- | --- |
| `--app-dir <dir>` | `DeskVeil.app` 安装目录（默认 `/Applications`）。 |
| `--bin-dir <dir>` | `desk-veil` 软链目录（依次优先可写的 `/usr/local/bin`、`/opt/homebrew/bin`、否则 `~/.local/bin`）。 |
| `--sign <identity>` | 签名身份，`-` 为 ad-hoc（默认依次取 `$DESKVEIL_SIGN_IDENTITY`、本机 `DeskVeil Self-Signed Code Signing` 证书、否则 `-`）。 |
| `--no-launch` | 安装后不启动 App。 |
| `--dry-run` | 仅打印计划步骤，不做修改。 |

未配置维护者 Sparkle 公钥的源码构建会自动关闭应用内更新（设置页展示「发布页」按钮）。macOS 将辅助功能权限绑定在签名上，ad-hoc 重编后需重新授权；传入固定 `--sign` 证书则保留权限。

`scripts/uninstall.sh` 支持 `--app-dir`、`--bin-dir`、`--dry-run` 与 `--purge-state`（同时清理 `~/Library/Application Support/DeskVeil`）。

### 发布（维护者）

社区发行版在本地通过 [macos-app-kit](https://github.com/Adonis0123/macos-app-kit) 读取 `.agents/macos-app.json` 打包：`macos-dev.py bundle` 注入 `DESKVEIL_SPARKLE_PUBLIC_KEY` 并签名，`macos-release.py` 生成带拖拽背景图与离线 `Help 安装帮助.html` 的 `DeskVeil.dmg`、`DeskVeil-<版本号>.zip`、Ed25519 签名的 `appcast.xml`、`SHA256SUMS.txt` 及参考 `desk-veil.rb`。普通用户无需安装该工具。

## 参与开发

请先阅读 [AGENTS.md](AGENTS.md) 了解屏幕可恢复不变量；实测系统行为先记录到 [docs/facts.md](docs/facts.md) 再写入代码。

## 致谢

Apple 芯片 DDC/CI I2C 帧协议参考了 [m1ddc](https://github.com/waydabber/m1ddc)（MIT）。

## 许可证

[MIT](LICENSE)
