# DeskVeil

[English](README.md) | 简体中文

让所有屏幕变黑，Mac 保持解锁和唤醒。

离开座位时按 `⌃⌥L`，就像平时锁屏那样。屏幕变黑；授予辅助功能权限后，实体键盘和鼠标对桌前的人不再响应。会话本身没有锁，本机的 AI agent 照常截图、操作浏览器、输入文字。按一下 `Esc`，一切恢复。

macOS 自带的锁屏（`⌃⌘Q`）做不到这一点：它会锁住会话，agent 也就看不到屏幕了。

<p align="center">
  <img src="docs/assets/panel-idle-zh.png" width="324" alt="DeskVeil 菜单栏面板，首次运行，浅色外观">
  <img src="docs/assets/panel-active-dark-zh.png" width="324" alt="DeskVeil 菜单栏面板，护屏中，深色外观">
</p>

> **状态：v0.1 源码预览版。** 核心测试通过，面板能渲染，黑色遮罩、内建屏亮度回读与电源断言已在 Apple 芯片真机观察到（见 [docs/facts.md](docs/facts.md)）。长时间防休眠实测、辅助功能输入拦截、遮黑中途锁屏真机联调、Touch ID、热插拔与崩溃恢复尚未全部跑完。第一次试用时，建议另开终端备好 `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off`。

## 安装

需要 macOS 26 或更高，Apple 芯片。

**1. 从源码构建（现已可用）。** 只需要 Command Line Tools（`xcode-select --install`）：不用 Xcode，不用别的仓库，不用配证书。

```sh
git clone https://github.com/Adonis0123/desk-veil.git && cd desk-veil && make install
```

这条命令会构建、清理本机路径符号、签名并把 `DeskVeil.app` 装到 `/Applications`，将 `desk-veil` 链接到 `/usr/local/bin` 或 `/opt/homebrew/bin`（均不可写时退回 `~/.local/bin`），然后打开 App。`make uninstall` 会把两者都删掉。可选参数见[从源码构建](#从源码构建)。

**2. 交给 AI 编程助手（现已可用）。** 把下面这段贴给 Claude Code、Codex 或类似的 agent：

```text
Install DeskVeil from source on this Mac (macOS 26+ on Apple silicon with Command Line Tools).
Clone https://github.com/Adonis0123/desk-veil into a temporary directory, preview with
`make install ARGS="--dry-run"`, then run `make install` without overwriting any unrelated files
and remove the temporary clone afterwards. Verify the install with
`/Applications/DeskVeil.app/Contents/Helpers/desk-veil doctor --json` and show me the output.
Do not veil the displays and do not change any privacy permission for me; remind me of the
optional Accessibility step, Control-Option-L to veil, and Esc to reveal.
```

### 首个正式版本发布后

打上 `v0.1.0` tag 后提供预构建安装包：

- **直接下载（支持应用内自动升级）：** 从 [Releases](https://github.com/Adonis0123/desk-veil/releases) 下载 `DeskVeil.dmg`（社区签名，未经过 Apple 公证；首次打开按“系统设置 > 隐私与安全性 > 仍要打开”放行）。正式发行版内置基于 Ed25519 签名验证的 [Sparkle 2](https://sparkle-project.org/) 自动更新：装好一次后，后续新版本会自动在后台检查并下载，菜单栏点一下 **Restart to Update** 即可秒级升级，无需再开终端重编，也不会丢辅助功能权限；遮黑期间绝不弹窗或自动重启打断。
- **Homebrew：** `brew install --cask adonis0123/tap/desk-veil`（待 tap 发布后可用）。

## 日常使用

1. 离开时按 `⌃⌥L`，和锁屏一样顺手。
2. Mac 保持解锁、不休眠，agent 继续干活。内建屏背光降到 0，外接 OLED 显示纯黑，像素不发光。
3. 回来按 `Esc`。

DeskVeil 常驻菜单栏（一只划掉的眼睛）。面板里有同样的按钮、**Start at Login**（登录时启动）开关和快捷键设置。也可以用聚焦搜索打开：输入“DeskVeil”。

第一次打开时，面板会给出一个可选步骤：**Open Accessibility Settings**。授予辅助功能权限后，遮黑期间物理键盘和鼠标也会被拦下。不授权屏幕照样变黑。

| 操作 | 方法 |
| --- | --- |
| 遮黑 | `⌃⌥L`、菜单栏图标，或 `desk-veil on` |
| 恢复 | `Esc` |
| 紧急恢复 | 4 秒内按 8 次 `⌘`，或运行 `desk-veil off`（不在 PATH 时用 `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off`） |
| 登录时启动 | 菜单栏图标，Start at Login |
| 无操作自动遮黑 | 菜单栏面板，无操作自动黑屏（`关闭`、`1–30 分钟`；授辅助功能后自动忽略 AI 合成输入，看视频/开会时自动暂停） |
| 外接 LCD 自动降背光 | 菜单栏面板 → 设置 → 外接 LCD 自动降背光（通过 DDC `VCP 0x10 = 0` 降至最低亮度，恢复时自动还原） |
| 改快捷键 | 菜单栏面板 → 设置 → 黑屏快捷键 → 修改 |
| 恢复时要求触控 ID | 菜单栏面板 → 设置 → 恢复需触控 ID / 密码 |
| 自动更新 | 菜单栏面板 → 设置 → 自动检查更新 / 检查更新（正式发行版） |
| 安装 `desk-veil` 命令 | 菜单栏面板 → 设置 → 命令行工具 (`desk-veil`) → 安装 |

### 权限

| 权限 | 用途 | 没有时 |
| --- | --- | --- |
| 辅助功能 | 拦截实体输入（含误按 `⌃⌘Q`） | 屏幕照样变黑，但按键与点击仍会落到遮罩后的应用和系统，菜单里会写明 |
| 屏幕录制（可选） | 自检：确认截屏仍能看到桌面 | 跳过自检，结果报 `unknown` |

DeskVeil 不会自己弹权限请求。唯一的请求入口是面板里的“Open Accessibility Settings”按钮。

没有辅助功能权限时，`Esc` 会被注册成全局快捷键，保证你还能恢复。这种情况下 DeskVeil 分不清是你按的 `Esc` 还是 agent 发的。

## 它做什么

| 屏幕 | 默认做法 | 你看到的 |
| --- | --- | --- |
| Apple 内建屏 | 背光调到 0，键盘背光保持为 0，加黑色遮罩 | 全黑 |
| 外接 OLED | 黑色遮罩 | 全黑，像素不发光 |
| 外接 LCD | 黑色遮罩 + DDC 最低背光（`VCP 0x10 = 0`，支持 DDC 且在设置中开启时生效） | 黑画面且背光降至最低（不断连显示器，不挪动窗口） |
| 未知或虚拟屏 | 黑色遮罩 | 已遮住，面板类型未确认 |

- 屏幕数量不限。遮黑期间新接上的屏幕会立刻被遮住，镜像的屏幕按一个画面处理。
- 截屏仍能拍到遮罩下面的真实桌面，agent 不会“失明”。
- 授予辅助功能权限后，物理键盘、鼠标、滚轮和媒体键输入会被拦下；其他进程发出的合成输入原样放行。
- **防熄屏与锁屏边界：** 遮黑期间持有 `PreventUserIdleDisplaySleep` 和 `PreventUserIdleSystemSleep`（已在 `powerd` 实机核验），设计用于在插电及电池开盖下阻止空闲熄屏、系统休眠、屏保与空闲锁屏（macOS 26/27 超 20 分钟连续静置长测尚未完成）。未遮黑时照常遵循系统原有的休眠与锁屏设置。空闲断言**不能**阻止合盖休眠（电池模式或未接外屏的插电模式）、按电源/Touch ID 键、苹果菜单手动睡眠/锁屏、低电量休眠、未开辅助功能或系统开启安全输入（Secure Event Input，会隐藏事件给拦截器）时的 `⌃⌘Q`、agent 指针触发锁屏触发角，以及企业 MDM 强制策略。
- **系统锁屏时自动解除遮黑：** 若遮黑期间触发了 macOS 锁屏、切换用户或屏幕真正熄灭，DeskVeil 会立刻自动恢复亮度、键盘背光、光标并撤掉遮罩，保证系统锁屏界面正常亮起、指纹或密码解锁后直接回到桌面；已锁屏状态下会拒绝启动新的遮黑。
- 改动硬件之前，原来的屏幕亮度、键盘背光、gamma 表和显示器待机先写进恢复日志。App 崩溃或被杀掉时，由 watchdog 进程负责恢复。
- watchdog 启动不了时，DeskVeil 不改任何硬件，只用黑色遮罩遮黑。它在会话中途退出时，DeskVeil 不再调暗任何硬件，直到新的 watchdog 跑起来。两种情况 `status` 里都会写明。
- 两台一模一样的显示器靠各自所在的接口区分。区分不了时两台都遮住，但都不改硬件，保存的值就不会恢复到另一台上。

## 命令行

`desk-veil` 在 `DeskVeil.app/Contents/Helpers/` 里。Homebrew 和 `make install` 会把它链接进 `PATH`；下载安装的，在面板里点 **Install CLI**，它会链接到 `~/.local/bin/desk-veil`。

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
| `on` | 遮黑。App 没运行时会先启动它。 |
| `off` | 紧急恢复。App 没运行时，按恢复日志把硬件设回去。 |
| `status` | 会话状态、每块屏幕的状态和各项检查。 |
| `displays` | 已连接的屏幕、它们的 id 和各自支持的做法。只读。 |
| `doctor` | 权限、私有符号是否可用、恢复状态。只读，不弹窗。 |
| `probe` | 检查某种模式能否在各屏幕上运行。会读 DDC 值，不改任何东西。没有连接屏幕或选择为空时返回 4。 |
| `probe --live` | 通过运行中的 App 遮黑 2 秒，然后恢复并报告。 |

| 模式 | 做法 | 说明 |
| --- | --- | --- |
| `auto` | 见上表 | 默认 |
| `overlay` | 只加黑色遮罩 | 所有屏幕可用 |
| `brightness` | 背光调到 0 加遮罩 | macOS 能调亮度的屏幕 |
| `gamma` | 全零 gamma 表加遮罩 | **实验功能。** 恢复时按每块屏幕各自保存的表写回；两台同型号显示器场景见下方已知问题 |
| `ddc-standby` | DDC/CI 待机（`0xD6 = 4`）加遮罩 | **实验功能。** 外接显示器手动开启；默认 `auto` 模式已通过非不透明纯黑遮罩让 OLED 像素熄灭，无需依赖 DDC 待机。只发给自报开机的显示器，检测到布局变动即回滚。 |

`--mode` 在不支持的屏幕上会退回 `auto`。`--mode-for` 是严格的，不支持就报错。`--mode-for <id>=auto` 让某块屏幕保持默认做法，其余屏幕仍按 `--mode`。

遮黑期间再次执行 `on`，只有请求和当前会话一致才算成功。要求换屏幕、换模式或加 `--require-auth` 会被拒绝并返回 8，请先运行 `desk-veil off`。

加 `--json` 后，每个命令输出一个 JSON 对象，格式见 [docs/schema/response.v1.schema.json](docs/schema/response.v1.schema.json)。请看 `ready` 字段，不要只看退出码：只有每块屏幕都遮住、输入已拦、Mac 保持唤醒、watchdog 存活时，`ready` 才为 true。

| 退出码 | 含义 |
| --- | --- |
| 0 | 完成 |
| 2 | 参数不对 |
| 3 | 缺权限或需要用户操作 |
| 4 | 屏幕、模式或选择不支持 |
| 5 | 认证失败 |
| 6 | 已遮黑但有降级 |
| 7 | 有待恢复的项 |
| 8 | App 没运行、正忙，或正以别的设置遮黑 |
| 9 | 硬件或内部错误 |

## 安全模型

DeskVeil 是防窥屏，不是锁。

- 会话全程是解锁的。任何能访问它的途径，SSH、屏幕共享、本机 agent，都照常可用。这正是它的用途。
- 默认按一下 `Esc` 就恢复，坐到键盘前的任何人都能按。
- 打开“Require Touch ID to Unlock”（`--require-auth`，**实验功能**）后，`Esc` 会要求 Touch ID 或密码。紧急序列（按 8 次 `⌘`）和 `desk-veil off` 故意跳过这一步，免得指纹传感器坏了把你自己关在外面。知道这个序列的人同样能用。
- 认证提示出现期间，它所在的屏幕除提示框外仍是黑的，其他屏幕保持遮黑。那块屏幕的背光会暂时恢复，好让你看清提示，恢复成功后才弹出提示。提示框出现之前，实体按键仍被拦截。v0.1 已知局限：提示框窗口按 100 ms 轮询抠洞存在极短竞态，且显示器唤醒失败后的重试边界尚未完全加固，也未在真机验收；见下方已知问题与 [docs/facts.md](docs/facts.md)。
- 紧急序列需要辅助功能权限。没有授权时，菜单会改为提示用 `desk-veil off` 恢复。
- 要防桌前的人，请直接锁屏。
- LCD 的背光在黑画面后面仍然亮着，输出里如实报为 `content-only`。
- CLI 通过一个 Unix socket 和 App 通信，socket 放在只有本人可访问的目录里，并校验对端 uid。没有任何网络监听。
- 状态文件在 `~/Library/Application Support/DeskVeil/`（目录 `0700`，文件 `0600`）。输出和日志里只有显示器型号和不透明 id，没有序列号。

背光、键盘背光和 DDC 用的是 macOS 私有接口，在运行时解析。哪个接口在系统更新后消失，`desk-veil doctor` 会报出来，黑色遮罩不受影响。

## 已知问题与实验功能

默认的 `auto` 模式（内建屏背光降 0 + 所有屏幕非不透明纯黑遮罩）不触碰 DDC 和 gamma。以下手动开启的功能在 v0.1 源码预览中标记为**实验功能**：

- `--mode ddc-standby`：快速热插拔下的端点绑定、替换显示器兜底唤醒和写失败隔离仍有边界缺陷；日常建议用默认 `auto`（纯黑遮罩已让 OLED 像素熄灭）。
- `--require-auth` / “Require Touch ID to Unlock”：提示框 100 ms 轮询抠洞与 DDC 唤醒失败重试路径仍待加固，且未做真机验收。
- `--mode gamma` 在两台同型号、无独立端口路由的显示器上：仅恢复路径的枚举在热插拔后可能丢失同型歧义标记。
- 超 20 分钟插电 / 超 2 分钟电池连续静置防锁屏实测、辅助功能实机事件拦截、遮黑中途锁屏实机联调与 DMG Gatekeeper 校验尚未全部完成。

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
| `VeilCore` | 不碰硬件的判断：屏幕身份、策略、会话状态、输入策略、DDC 策略、恢复日志 |
| `VeilProtocol` | CLI 参数、JSON schema v1、Unix socket |
| `VeilHardware` | 背光、键盘背光、gamma、DDC、电源断言、恢复 |
| `VeilMac` | 遮罩、热插拔、输入屏蔽、快捷键、认证 |
| `DeskVeil` | 菜单栏 App |
| `desk-veil` | CLI 和 watchdog，从不创建 `NSApplication` |

两个值得知道的细节：

- **遮罩是一个“非不透明”的窗口，里面填满黑色。** 如果用不透明窗口并把它排除出截屏，macOS 对外接屏的截图会变成全黑。见 [docs/facts.md](docs/facts.md) 的 F-01 和 F-02。
- **输入按发送者区分。** 硬件事件的进程 id 是 0，会被吞掉。进程发出的事件带着它自己的 pid，直接放行。

## 从源码构建

```sh
make install     # 构建、签名、安装 DeskVeil.app，并链接 desk-veil
make uninstall   # 退出 DeskVeil，删除 App 和链接
make test        # 核心不变量测试
make build       # 发布版二进制，输出到 build/bin.noindex/
make clean
```

`make install` 运行的是 `scripts/install.sh`。参数通过 `ARGS` 传入：

```sh
make install ARGS="--app-dir $HOME/Applications --no-launch"
```

| 参数 | 作用 |
| --- | --- |
| `--app-dir <dir>` | `DeskVeil.app` 装到哪里。默认 `/Applications`。 |
| `--bin-dir <dir>` | `desk-veil` 链接到哪里。依次优先可写的 `/usr/local/bin`、`/opt/homebrew/bin`，否则用 `~/.local/bin`。 |
| `--sign <identity>` | 签名身份，`-` 表示 ad-hoc。默认依次取 `$DESKVEIL_SIGN_IDENTITY`、钥匙串里的 `DeskVeil Self-Signed Code Signing` 证书、ad-hoc。 |
| `--no-launch` | 装完不打开 App。 |
| `--dry-run` | 只打印步骤，不做任何改动。 |

`scripts/uninstall.sh` 支持 `--app-dir`、`--bin-dir`、`--dry-run` 和 `--purge-state`，最后一个会同时删除 `~/Library/Application Support/DeskVeil` 里的设置。

macOS 把辅助功能权限绑在签名上。ad-hoc 构建能用，但每次重新构建后 macOS 会再要一次授权。用 `--sign` 传入固定的签名身份就不会丢。

### 发布（维护者）

发布用 [macos-app-kit](https://github.com/Adonis0123/macos-app-kit)，它读取 `.agents/macos-app.json`：`macos-dev.py bundle` 组装并签名 App，`macos-release.py prepare-release` 产出 `DeskVeil.dmg`、ZIP、`SHA256SUMS.txt`，以及按 `Casks/desk-veil.rb.tmpl` 渲染的 Homebrew cask。普通用户用不到这个工具。

`.github/workflows/ci.yml` 在 `macos-26` 上跑测试、`shellcheck` 和一次发布构建。`.github/workflows/release.yml` 是一份骨架，在推送 `v*` tag 时起草 GitHub Release；配置好 `ENABLE_CI_RELEASE=true` 与签名 secrets 之前它不会运行。注意：仓库保持私有期间，GitHub Actions 的 macOS runner 按 macOS 倍率消耗免费额度或计费。

## 参与开发

请先读 [AGENTS.md](AGENTS.md)，里面列了保证屏幕可恢复的几条不变量。实测到的系统行为先写进 [docs/facts.md](docs/facts.md)，代码再去依赖它。

## 致谢

Apple 芯片的 DDC/CI I2C 帧协议参考了 [m1ddc](https://github.com/waydabber/m1ddc)（MIT）。

## 许可证

[MIT](LICENSE)
