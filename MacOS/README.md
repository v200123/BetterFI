# BetterFI

BetterFI 是 BetterGI 的 macOS 移植项目，适用于 Apple Silicon 和 macOS 14 或更新版本。使用 PlayCover 中已经安装的国服或国际服原神。安装与常规任务验收使用键鼠 UI。应用由 SwiftUI 窗口、ScreenCaptureKit 截图、Quartz 前台按键和 .NET 识别子进程组成。C# 子进程直接编译现有模板匹配、小地图预处理和 RodNet 源码，并使用 Windows 版拾取、地图及鱼类识别资源。

> [!IMPORTANT]
> 当前公开实机测试仅覆盖 PlayCover 的 **16:10** 游戏窗口比例，16:9 和其他比例尚未完成同等验证。部分功能仍会受分辨率、界面缩放、背景、角色站位和 OCR 影响，出现漏识、坐标误差、响应延迟或短暂消失。本文中的离线自检和实机观察不能替代完整实机验收。

## 构建

首次构建前运行一次固定签名设置：

```zsh
zsh MacOS/setup-signing.sh
```

签名设置和构建脚本会检查 `~/Applications/BetterFI.app`。已使用 `io.bettergi.mac.tcg` 的安装继续沿用其独立钥匙串和应用标识，其他安装默认使用 `BetterGI Local Development`。所有构建都包含七圣自动对局和内置策略。首次使用或从临时签名切到固定签名时，macOS 可能需要重新确认录屏和辅助功能授权。完成授权后请退出 BetterFI 并重新打开。

安装 .NET 10 SDK 与支持 Swift 6 的 Xcode，然后在仓库根目录执行：

```zsh
zsh MacOS/build.sh
```

构建产物位于 `MacOS/bin/Build.noindex/BetterFI.app`。安装前退出 BetterFI，在访达中将构建产物复制到 `~/Applications/`，已有同名应用时选择替换。日常使用请打开 `~/Applications/BetterFI.app`。如需保留旧版，请先压缩备份，避免系统搜索出现两个启动入口。

### 检查当前应用的权限

在 BetterFI 顶部的「权限」菜单中查看录屏和辅助功能的状态。缺少哪项就申请哪项，无需先启动游戏。七圣召唤也会在手动启动对局时检查并申请缺少的权限。

如果系统设置中同名条目已开启，但菜单仍显示「待授权」，选择「权限 → 在访达中显示当前应用」，核对正在使用的路径。在「系统设置 → 隐私与安全」的「录屏与系统录音」和「设备控制和数据访问」（部分系统叫「辅助功能」）中，点「＋」添加同一路径的 BetterFI。按系统提示重新打开 BetterFI，再用「权限 → 重新检查权限」确认。

可用 `BETTERGI_DOTNET` 指定 `dotnet` 可执行文件。构建脚本验证原版拾取资源、地图定位和鱼类推理，再生成包含 ARM64 .NET 运行时和 JavaScriptCore 路线脚本入口的 `.app`。存在固定签名身份时沿用该身份。

新安装的数据目录为 `~/Library/Application Support/BetterFI`。已存在 `~/Library/Application Support/BetterGI Mac` 的安装继续使用该目录，原有名单、路线和调度器数据随应用保留。

## 通知

在「设置 → 通知」中打开 macOS 通知中心或展开远程通道。中心通知只显示文字，首次开启或测试时申请系统权限。远程通道填写参数后，点「发送测试」试发到当前填写的接收方，再点「保存」并打开该通道开关。保存前的改动只用于测试。关闭开关保留设置，「清除配置」会删除该通道的钥匙串条目。

- 远程通道包括 Webhook、WebSocket、飞书、企业微信、微信 ClawBot、钉钉、QQ 官方机器人、OneBot、电子邮件、Bark、Telegram、Discord、消息推、Server 酱、MeoW 和 Gotify。推送使用独立的短时进程，无须开启本机 HTTP 或 MCP 服务。WebSocket 每条消息连接一次。
- QQ 和微信按页面提示绑定，成功后点击「保存」。Discord Bot 可以直接填写频道和私信用户 ID，或读取机器人可以访问的服务器、频道和成员清单。
- 默认关闭所有通道、截图和脚本消息。地址、凭据、收件人和机器人会话存放在本机登录钥匙串。偏好设置只记录开关、事件和配置过的通道名称。
- 开启截图后，支持图片的远程通道在推送或测试时会尝试截取原神窗口。图片在内存里遮挡 UID，仍可能包含聊天内容。录屏未授权或窗口不可用时发送文字。飞书附图还需配置能上传图片的应用凭据。
- 未勾选任何事件时接收全部已授权事件。可筛选七圣对局、音游、配置组、自动吃药、任务异常和取消、脚本消息与错误。配置组摘要包含执行次数和耗时。Mac 端尚无可执行的「一条龙」流程，无法生成对应的体力和每日委托摘要。
- 允许脚本通知后，地图脚本可用 `notification.send("采集完成")` 和 `notification.error("路线执行失败")` 发送文字。两种消息共用每分钟 5 条的限额，脚本无法指定通道或读取凭据。

### 通知离线检查

在仓库根目录用 Swift 6、.NET 10 和 Node.js 运行。测试使用内存凭据和随机回环端口，不启动主程序，也不连接真实的推送账号。Swift 检查程序与发布出的 ExternalAccess 目录需处于同一级。

```zsh
test_dir=$(mktemp -d)
dotnet publish MacOS/ExternalAccess/BetterFI.Mac.ExternalAccess.csproj -c Release -r osx-arm64 --self-contained true -o "$test_dir/ExternalAccess"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    MacOS/App/{ExternalAccessProcess,NotificationChannel,NotificationStore,NotificationService}.swift \
    MacOS/Tests/NotificationServiceChecks.swift -o "$test_dir/NotificationServiceChecks"
node MacOS/Tests/NotificationChecks.mjs "$test_dir/ExternalAccess/BetterFI.Mac.ExternalAccess" "$test_dir/NotificationServiceChecks"
```

## 连接 AI 客户端和本机工具

在「设置 → 软件设置 → 本机外部访问服务」开启「MCP · AI 客户端」。等状态变为「正在监听」后，点击「复制 Codex 配置」，把内容加入 `~/.codex/config.toml`。如果已有 `[mcp_servers.betterfi]`，请替换该段。支持 `mcpServers` 和自定义请求头的客户端可用「复制 JSON 配置」。重新连接客户端后，可以先让 AI 查询 BetterFI 的当前任务和七圣进度。

所有协议和额外权限默认关闭。MCP 可单独开启，使用 Streamable HTTP，默认地址为 `http://127.0.0.1:30648/mcp`。端口、权限和协议的改动会立即重启本机服务，已连接的 AI 客户端可能需要重新连接或刷新工具列表。

| 权限 | 工具 | 用途 |
| --- | --- | --- |
| 开启 MCP | `get_bgi_health`、`get_bgi_version`、`get_bgi_runtime_status` | 查询连接、版本、授权、游戏窗口和任务状态 |
| 开启 MCP | `get_bgi_tcg_status`、`get_bgi_trigger_status`、`get_bgi_map_summary`、`get_bgi_logs` | 查询七圣策略和进度、自动功能、路线摘要和近期任务日志 |
| 允许 MCP 获取游戏截图 | `get_bgi_screenshot` | 按请求获取当前原神窗口的一帧 JPEG，最长边 1920 像素。仅在内存编码，不写入截图目录 |
| 允许控制 BetterFI | `start_bgi_task`、`stop_bgi_task` | 启动原神并自动进入游戏（`task=enterGame`），启动当前策略的七圣对局（`task=tcg`），恢复已开启的实时功能（`task=realtime`），或停止当前任务 |
| 允许控制 BetterFI | `set_bgi_trigger` | 传入 `trigger` 和布尔值 `enabled`，修改并保存自动功能开关 |
| 同时允许 MCP 截图与控制 | `get_bgi_tcg_board`、`step_bgi_tcg` | AI 根据前台牌局画面逐步出牌，每次最多操作一次，再返回新画面 |
| 同时允许 MCP 截图与控制 | `wait_bgi_tcg_recovery`、`resolve_bgi_tcg_recovery` | 等待本局七圣求助，读取当时的画面，提交一次恢复建议 |

自动功能支持 `autoPick`、`autoStory`、`quickTeleport`、`autoEat`、`mapMask` 和 `skillCooldown`。开启前请在本机完成录屏和辅助功能授权并打开游戏。启动七圣还需要先开启手柄模式并进入对局。独立任务占用时无法再启动其他任务。启动或停止返回 `accepted` 表示已受理，实际进度通过状态工具查询。路线录制请从 BetterFI 内结束。

### 自动进入原神

PlayCover 每次启动原神都先使用触屏。BetterFI 只模拟触屏点击进门和领取月卡，确认左上角的派蒙入口持续出现 2 秒后才报告进入大世界。需要手柄时，每次启动后都要先进入大世界，再到原神「设置 → 控制」中手动切换。BetterFI 会保留手柄偏好，自动进门不依赖这个开关。

在「启动 → 原神，启动！」检查 PlayCover 安装位置。需要每次启动截图器都自动进门时，开启「自动进入游戏」。如果还要在游戏未运行时启动原神，同时开启「同时启动原神」。两个开关默认关闭。点击「立即进入游戏」或通过 Codex 单次执行时会按需启动已选择的国服或国际服，不更改这两个开关。

如果游戏已停在「点击领取今日空月祝福奖励」画面，可直接点「立即进入游戏」。BetterFI 连续两帧确认领取提示和月卡图案后，点击提示文字。本次进门点击过月卡，才会继续识别并关闭原石奖励页。遇到购买或续费提示时会停下等待手动处理。

可以对 Codex 说“用 BetterFI 进入原神，进到大世界后告诉我”。客户端调用 `start_bgi_task` 并传入 `{"task":"enterGame"}`，随后查询 `get_bgi_runtime_status` 返回的 `gameEntryState`。进入过程只在本机识别，不要求授权 MCP 获取截图，不接收账号、密码或应用路径。

| 进度 | 含义 |
| --- | --- |
| `idle` | 暂无进门记录 |
| `starting`、`waiting`、`entering`、`claiming` | 正在启动、等待画面、进门或领取月卡。保持游戏在前台，等待状态更新 |
| `ready` | 本次已确认触屏大世界界面并连接截图器。 `controllerMode` 仅表示 BetterFI 的手柄偏好，游戏内的输入设备需单独确认 |
| `manual` | 需本人处理登录、验证、选服、协议或确认弹窗，处理完可重新发起 |
| `stopped`、`failed` | 已取消或发生错误，查看 `status` 后重试 |

保持游戏窗口横屏可见，截图至少 960 × 540 像素。识别阶段最多等待 5 分钟。同一阶段最多点击三次，失焦或无法确认窗口时停止。可使用首页「停止进入」或 `stop_bgi_task`，原神会保持运行。未确认大世界时，实时触发器会保持暂停，直到重新进门成功或手动重新连接截图器。

### 截图与控制权限

截图沿用「开发者功能」里的 UID 遮盖设置，特殊窗口比例下遮盖可能不完整。画面也可能包含聊天内容，客户端或模型服务可能保留收到的数据。只向可信客户端授予截图和控制权限。控制任务可能向游戏发送输入。撤销权限会阻止后续调用，已启动的任务可在 BetterFI 中停止。

### HTTP API 与 WebSocket

使用同一端口，分别开启所需协议。所有连接都需发送 `Authorization: Bearer <访问令牌>`，WebSocket 在握手时发送。服务仅监听本机 IPv4 回环地址。复制的客户端配置含有明文令牌，请勿分享或提交到版本库。点击「重置令牌」后需要更新各客户端配置。

外部服务默认将共享令牌保存在 macOS 登录钥匙串。可在「访问令牌」下开启「使用本机文件保存令牌，启动时免钥匙串确认」。切换存储方式沿用当前令牌，迁移时系统可能要求一次授权。开启后，服务启动、复制配置和令牌重置均只使用本机文件，通知凭据仍由钥匙串管理。

- 文件位于 `~/Library/Application Support/<应用标识>.external-access/bearer-token`，目录权限为 `0700`，文件权限为 `0600`。令牌以未加密的随机字节保存，同一账户下有文件访问权限的程序可以读取。
- 文件缺失、损坏或权限不符时，服务不会启动。修复文件后点击「重试」，或重置令牌并更新客户端。文件模式下不再读取旧钥匙串副本，关闭此选项会将当前令牌写回钥匙串并移除本机文件。

- HTTP 在 `/api/v1/` 下提供 GET 查询，路径为 `health`、`version`、`status`、`tcg`、`triggers`、`map` 和 `logs?limit=20`。开启控制后可使用 `POST /api/v1/tasks/stop`。
- WebSocket 连接 `ws://127.0.0.1:30648/ws/v1/logs`。服务在内存中保留最近 200 条任务日志，连接时先回放再推送，服务重启后清空。
- 关闭全部协议时释放端口。若端口被占用，可换用 1024 到 65535 之间的端口，再复制更新后的客户端配置。

### 外部访问离线检查

构建完成后在仓库根目录运行。测试使用独立端口、模拟凭据和合成画面，不启动主程序，不连接游戏。协议检查需要 Node.js 24。

```zsh
(
    set -eu
    work=$(mktemp -d)
    trap 'for file in "$work"/{service,tokens,images,settings,WindowsUI,recovery,local,steps}; do if [[ -f "$file" || -L "$file" ]]; then unlink "$file"; fi; done; rmdir "$work"' EXIT
    resources="$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources"
    worker="$resources/ExternalAccess/BetterFI.Mac.ExternalAccess"
    node MacOS/Tests/ExternalAccessChecks.mjs "$worker"
    flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx14.0)
    xcrun swiftc "${flags[@]}" MacOS/App/ExternalAccessTokenFile.swift \
        MacOS/Tests/ExternalAccessTokenFileChecks.swift -o "$work/tokens"
    "$work/tokens"
    xcrun swiftc "${flags[@]}" MacOS/App/ExternalAccess{Process,Service,Token,TokenFile}.swift \
        MacOS/App/{TcgLocalVision,TcgRecovery,TcgRecoverySession}.swift \
        MacOS/Tests/ExternalAccessServiceChecks.swift -o "$work/service"
    "$work/service" "$worker"
    xcrun swiftc "${flags[@]}" MacOS/App/{TcgRecovery,TcgRecoveryStream}.swift \
        MacOS/Tests/TcgRecoveryChecks.swift -o "$work/recovery"
    "$work/recovery"
    xcrun swiftc "${flags[@]}" MacOS/App/{TcgLocalVision,TcgRecovery,TcgRecoverySession}.swift \
        MacOS/Tests/TcgLocalVisionChecks.swift -o "$work/local"
    "$work/local" --timeout
    "$resources/Recognition/BetterFI.Mac.Recognition" --tcg-self-test "$resources/Tcg"
    xcrun swiftc "${flags[@]}" MacOS/App/{PlayCoverGame,AutoStoryProcess,TcgKeyboard,TcgFrame,TcgStep}.swift \
        MacOS/Tests/TcgStepChecks.swift -o "$work/steps"
    "$work/steps" "$resources" # 可在末尾加上本地 TcgReplay 样本目录复核手柄画面
    xcrun swiftc "${flags[@]}" MacOS/App/{BetterFIPaths,MapCaptureContent,DebugScreenshots,ExternalGameScreenshot}.swift \
        MacOS/Tests/ExternalGameScreenshotChecks.swift -o "$work/images"
    "$work/images"
    ln -s "$resources/WindowsUI" "$work/WindowsUI"
    xcrun swiftc "${flags[@]}" MacOS/App/XamlElement.swift MacOS/Tests/PlatformSettingsChecks.swift -o "$work/settings"
    "$work/settings"
)
```

## BetterGI 0.68.0 手柄版移植范围

本地构建以 BetterFI 的 macOS 客户端为基础，参考 [BetterGI 0.68.0](https://github.com/babalae/better-genshin-impact/releases/tag/0.68.0) 的代码与资源。标题栏中「上游 0.68.0」表示移植来源，应用标识、固定签名和个人设置沿用旧版。

- [剧情简介](https://github.com/babalae/better-genshin-impact/blob/0.68.0/BetterGenshinImpact/GameTask/AutoSkip/SynopsisDisplayer.cs) 复用原版资料和查询键，适配 PlayCover 手柄布局。手柄邀约增加亮色背景的气泡识别，焦点不可辨认或有冲突时等待新帧。
- 在「启动 → 原神，启动！」可选择「联动启动时调整游戏窗口」。默认关闭。只有由 BetterFI 启动游戏时，才会用已授予的辅助功能权限调整显示器、全屏状态和窗口大小。窗口单位为 macOS 逻辑点。
- 快速传送支持新基捷城、列车和猫尾酒馆图标，更新至冬传送点。地图拖动避开右侧分层按钮，重叠点位可先选定目标，再查看或隐藏。地图遮罩在最小化时收起。
- Windows 桌面分身、自动 HDR、BitBlt 和 DirectML 依赖 Windows。自动连招服务、自动秘境、首领讨伐、地脉花及圣遗物自动分解等没有接入本次 Mac 构建。

## 验收

构建时直接打包同一工作树的 Windows 页面 XAML。侧栏使用 0.67.0 合并提交的 main 父提交 `841443d6` 中的导航条目、图标和顺序，对应 Windows 实际运行界面。页面使用 MiSans、原版图标和 WPF-UI 主题字典。标题栏和侧栏使用 AppKit 的 `sidebar` 材质采样窗口后方，内容区使用 `contentBackground` 材质在窗口内叠加，由系统响应外观、壁纸色调和窗口焦点。减少透明度或提高对比度时回退到系统实色。尚未接入的命令和设置保留原控件，禁用控件可悬停查看「未移植」提示。macOS 专用地图编辑工具和诊断入口由现有实现提供。

1. 打开 PlayCover 原神并进入可操作的游戏画面。选择窗口化和键鼠 UI。当前实机测试仅使用 16:10；16:9 保留部分尺寸与留边适配，但尚未完成同等验证。
2. 在「启动」页展开「BetterFI 截图器，启动！」，点击「测试图像捕获」并在独立选窗窗口中选中原神。屏幕录制授权生效后，应另开一个预览窗口，显示选中窗口的实时画面和实际像素尺寸。游戏窗口可位于 BetterFI 后方。如果点击「启动」时找不到原神窗口，主窗口右下角会显示「请先启动原神或指定原神窗口！」，可点击「选择捕获窗口」并连接所选窗口。
   在「原神，启动！」卡片中开启「同时启动原神」。程序会优先从 `~/Applications/PlayCover` 自动检测原神 `.app`，检测成功时显示完整路径。需要自定义应用时，点击「浏览」并通过系统模态文件选择器指定 `.app`，此时可用「检测」切回自动检测结果。路径、检测模式和开关会保留；原神未运行时点击截图器的「启动」，程序应先打开当前应用，等待游戏窗口出现后再连接截图器。
3. 在菜单栏 BetterFI 图标中点「测试地图键 M」。按提示为该应用开启辅助功能后重试。如果游戏没有自动切到前台，请在 10 秒内切回游戏。预期地图打开，重复操作后地图关闭。测试依赖游戏使用默认地图键。
4. 在地图关闭时走近可拾取物，显示默认的 F 提示。在菜单栏 BetterFI 图标中点「识别 F 提示」可检查匹配结果。点「尝试拾取一次」会等待游戏进入前台、识别提示、按住 F 10 ms，再截图复查。切出游戏或识别未命中时应停止发送。测试时选取无任务影响的普通物品，F 也可能对应其他游戏交互。
5. 在「实时触发」开启「自动拾取」卡片上的开关。开关状态会持久化，应用重启后会等待原神和可捕获窗口都就绪再恢复。程序不会自动切换游戏窗口，需要由你保证原神在前台。每帧最多发送一次当前拾取键，支持原版的 F、E、G。检测到 L 键提示时跳过本次交互，列表没有提示但出现滚动图标时会向下滚动。首次检测到列表动画会短暂等待稳定；持续不变的明亮背景不会阻止拾取。移动、切到其他应用或窗口暂不可用时会暂停或回退，恢复后从新捕获的画面继续。关闭开关或点击菜单栏中的「停止当前任务」后应结束任务。

自动拾取默认跳过对话或设置类图标，并开启按物品名称过滤。文字识别默认使用「自动切换」，依次尝试 Yap、Paddle 和 macOS Vision；手动选择 Yap 或 Paddle 时只使用所选引擎。选择会保留到下次启动。识别结果会应用和 Windows 同版本的完整内置黑名单、白名单及白名单 `〇` 单字模糊规则。应用启动时会预热 Vision 中文模型；相同名称区域和像素指纹会复用 OCR 结果，避免 F 提示停留时重复识别。三份文件随构建从 Windows 项目指定的 `BetterGI.Assets.Other` 资源包打包；加载失败时不会发出拾取按键。

展开「自动拾取」卡片可切换名单模式并打开独立的原版「配置规则」窗口。名单规则下方可选择连续取帧上限。默认使用黑名单，支持自定义精确不拾取、模糊不拾取和允许拾取；精确允许项需要单独开关，开启后可以覆盖名单和图标排除，但不能覆盖内置硬排除词。旧设置中已保存的忽略关键词仍会参与过滤，并保留中文漏读首字保护。白名单只拾取默认或自定义的允许项，排除项需要单独开关，开启后同时阻止精确匹配、以及以它为原文或目标的模糊匹配。自定义名单保存在应用数据目录中的 `PickFilterSettings.json`，重启后保留。「识别当前拾取键提示」会显示识别结果和名单判断，不发送按键。

持续取帧时会丢弃超过 150 ms 的画面，回退到单次截图时放宽到 750 ms。识别子进程超过 3 秒则停止任务并报告超时。菜单栏停止入口随应用运行可用。

### 手柄控制方案

在首页「启动」里，截图器下方的「手柄模式」控制 BetterFI 的手柄输入。新安装默认关闭。关闭时保留原来的点按、键鼠操作和各项手柄偏好。开关不会修改原神、PlayCover 或 macOS 的设置，也不会自动启动任务。

已有手柄设置的用户升级后沿用原配置。首次主动开启且没有旧配置时，剧情与拾取默认使用手柄，兑换码沿用跟随设置。可以在「设置 → 通用功能设置 → 手柄适配」分别调整。独立任务运行或录制路线时总开关会锁定。关闭手柄模式时，七圣的卡组选择、自动打辅助牌和启动自动对局均不可用，仍可独立分析截图。重新开启后沿用本次会话已选的卡组和保存的辅助牌偏好。

在 macOS 菜单栏打开「原神 → 设置 → 游戏控制」，开启「控制器仿真」。在 BetterFI 首页打开「手柄模式」，再进入「设置 → 通用功能设置 → 手柄适配」，卡片位于「按键绑定设置」上方。选择与原神一致的「macOS 控制方案」，再按游戏提示选择「原神手柄确认键」A 或 B。

两行映射直接显示实际发送的键盘按键。剧情、拾取、七圣、兑换码和按键宏共用控制方案，剧情与七圣还共用确认键。七圣对局期间会锁定这两项。「剧情手柄模式」和「手柄拾取」可独立切换，任务仍从原页面开启。升级后保留原有设置，选择方案只影响 BetterFI。

| 原神控制方案 | 手柄 A | 手柄 B | 手柄 X | 手柄 Y | 左肩键 LB | 右肩键 RB |
| --- | --- | --- | --- | --- | --- | --- |
| 仅键盘 | 空格 | N | V | B | Q | E |
| 键盘和鼠标 | 空格 | F | Q | E | Tab | R |

两种方案都用方向键控制十字键，WASD 控制左摇杆。「仅键盘」下 Tab 对应左扳机 LT，R 对应右扳机 RT。旧版七圣设置中，Y 对应键盘 B 的用户会沿用「仅键盘」，Y 对应 E 或未设置的用户会沿用「键盘和鼠标」。游戏里的 A/B 确认习惯独立保存。

### 自动使用兑换码

在「独立任务 → 自动使用兑换码」添加兑换码，核对当前角色和列表。原神使用简体中文并保持前台。「检查界面」只识别当前画面，「开始兑换」才会向游戏输入。

从大世界开始时，任务依次识别派蒙菜单、设置、账户和「前往兑换」。手柄模式默认尝试点按派蒙图标。如果有能打开派蒙菜单的键盘映射，可以在兑换窗口选择对应键，每次任务只发送一次。使用实体手柄时可选「等待手柄菜单键」，切回原神后按一次菜单键。这里的选择只影响兑换任务，不会替你设置系统映射。

任务写入剪贴板后会稍等片刻，再次检查空白兑换框和「粘贴」按钮。粘贴后若连续三帧仍显示空框提示、按钮位置稳定且剪贴板未变，每项最多再点一次「粘贴」。已看到输入内容或「清除」按钮后不会再粘贴。只有逐字核对兑换码且能确定唯一的「兑换」按钮时才会提交，每项只提交一次。遇到验证、输入不一致或提交结果不明时停止。

确认最后一项结果后，只有从大世界开始的任务才会尝试逐层返回。若游戏未显示可识别的菜单或按钮，可手动进入「设置 → 账户 → 前往兑换」，清空输入框后从该页开始。已经提交但结果不明的兑换码请先在游戏中核对。

### 按键宏（不识图）

1. 打开「辅助操控 → 按键宏（不识图）→ 前往设置」。选择「从示例新建」或导入 BetterGI 按键宏的 UTF-8 `.txt` 文件。新建和导入都默认关闭，原有宏和快捷键保留。
2. 为宏录入未被占用的键盘键或鼠标侧键。原按键也会传给游戏，请避开常用操作键。单次和切换循环可用键盘组合键，按下后请在一秒内松开修饰键。按住循环使用单键。
3. 检查编辑器中的提示，打开「启用此宏」和「启用按键宏」。让原神保持前台，无需启动截图器。单次执行一遍，按住循环在松开时停止，切换循环再按一次停止。切出游戏也会停止，切回后需再次触发。
4. 宏运行时会暂停实时触发，结束后按原设置恢复。独立任务或路线录制期间不会启动宏。若快捷键无响应，请检查顶部「权限」菜单中的辅助功能状态以及按键宏窗口底部的提示。

键盘和鼠标指令在两种模式都可用。下面的宏按住键盘 E 一秒，然后释放。等待时间的单位为秒。

```text
keydown(e)
wait(1)
keyup(e)
```

首页打开「手柄模式」后可使用 `pad.` 指令，输出按通用设置中的控制方案转换。下面的示例点按手柄 X，等待 0.3 秒。在「仅键盘」下发 V，在「键盘和鼠标」下发 Q。普通 `keypress(x)` 始终发键盘 X。

```text
keypress(pad.x)
wait(0.3)
```

- 面键和肩键使用 `pad.a`、`pad.b`、`pad.x`、`pad.y`、`pad.lb`、`pad.rb`。方向键可写 `pad.up`、`pad.down`、`pad.left`、`pad.right`，左摇杆使用 `pad.stickup` 等四个方向。「仅键盘」额外支持 `pad.lt` 和 `pad.rt`。游戏中的 A/B 确认偏好不会改写指定面键。宏由键盘或鼠标侧键触发，手柄动作通过 macOS 控制器仿真输出。
- 支持 `keydown`、`keyup`、`keypress`、`wait`、`mousedown`、`mouseup`、`click`、`moveby`、`moveto`、`scroll`。脚本用换行、逗号或分号分隔，可用 `//` 注释。`moveto` 和带绝对坐标的 `click` 以 1920×1080 为基准，按窗口宽高缩放比的较小值从左上角换算。比例不同或窗口带标题栏时需核对实际落点。纯按键序列不依赖窗口比例。
- 脚本不能输出 Command、Control、Option、Fn 或大写锁定键。手柄模式关闭、映射缺失、输出与触发键相同或脚本有错误时，整段宏都不会执行。导出保留 `pad.` 原文，这是 Mac 版扩展。与 Windows 版交换时请用常规键鼠指令。
- 在项目根目录运行 `zsh MacOS/check-key-macros.sh` 可离线核对解析、文件、快捷键和输入序列。加上 `--ui` 可用已安装的 BetterFI 资源检查编辑器布局。测试只构造内存事件。

### 手柄拾取

1. 按上表核对控制方案，游戏内使用手柄。当前适配蓝色 X 拾取提示，使用默认的 [原神手柄交互键](https://genshin-impact.fandom.com/wiki/Controls)。
2. 在「设置 → 通用功能设置 → 手柄适配」打开「手柄拾取」。这个选项独立保存。原有键鼠键位、OCR 选择和自动剧情设置都会保留。
3. 在菜单栏 BetterFI 中选择「识别手柄 X 提示」可只读检查名称。需要连续拾取时开启「自动拾取」，让原神保持前台。单次和连续拾取均要等两张新画面中的提示位置与名称一致才发送一次手柄 X。

手柄拾取自动使用 Paddle 和 Apple Vision，要求中文名称精确命中内置物品白名单或当前启用的自定义允许项。关闭普通名称过滤时仍须命中内置名单。未识别的名称、多处 X、右下角「X 自动」及默认的「调查」「观景点」不会触发拾取。手柄拾取不发送键鼠拾取键或滚轮，列表中只处理当前 X 指向的条目。路线上的拾取沿用同一套判断，路线移动和战斗仍使用原来的输入设置。

浮层中的「拾取发键」统计实际发送的按键次数，包含重试。游戏显示的手柄 X 在「仅键盘」方案中对应 V，在「键盘和鼠标」方案中对应 Q。首次按压 65 毫秒。松开后经过至少 320 毫秒，若连续两帧仍显示同名、同位置的物品，就延长按压至 150 毫秒。提示持续不变时，后续重试间隔至少 1.2 秒。同名堆叠物品也可能保持相同提示，实际获得数量请以游戏内提示为准。

完成 macOS 构建后，在仓库根目录运行 `zsh MacOS/benchmark.sh --controller-pick` 可单独验证合成画面、中文识别、名单、连续两帧复核和重试间隔。测试不会读取游戏窗口或发送按键。

运行 `zsh MacOS/benchmark.sh` 可离线检查合成提示、名称 OCR、名单和连续帧复核。实际拾取位置与键位仍需在 PlayCover 中核对。

### 快速传送

在「实时触发 → 快速传送」开启开关，切回原神并在大地图上选择传送点。右侧显示「传送」时，复核画面后发送 F 键确认。如果 F 已被按住，或发送后同一位置仍显示传送按钮，会复核后点击一次。重叠点位打开候选列表时，会通过原版图标和文字识别点击最上方可识别的传送项，再等待传送面板出现。

卡片中可调整点击候选列表前的延时和等待传送面板的延时，默认分别为 200 和 50 毫秒。「启用快捷键传送」下方可跳到「快捷键」页配置手动触发键。开启后，需要在游戏前台一直按住该键，候选选择和传送确认都会检查按键状态。开关、延时和快捷键会保留到下次启动。

已通过地图外排除、16:10 传送按钮坐标和候选排序的离线自检。实机中已观察到点位选择与 F 键提交，但传送面板出现、加载完成和不同点位仍待完整验证。

### 启用遮罩窗口

在「设置 → 软件设置 → 启用遮罩窗口」控制游戏内浮层，默认开启，修改立即生效。启动截图器并切回原神后，左下角会显示任务状态和最近两条任务消息。展开卡片可以分别开关「显示任务状态栏」和「显示最近两条任务日志」。日志仅保存在当前会话的内存里。

遮罩跟随原神窗口，状态栏和日志不接收鼠标或键盘输入。切出游戏、最小化窗口或停止截图时收起。关闭总开关还会隐藏地图点位、技能冷却和剧情简介，保留各任务的设置和运行请求。只想保留识别结果时，关闭状态栏与日志两个子项即可。拖拽编辑、Windows 样式编辑器、准星和 UID 遮盖仍未移植。

### 开发者功能

在「设置 → 软件设置 → 开发者功能」展开卡片。截图和自动记录奖励页默认关闭，快捷键默认未绑定。所有图片只在本地处理。

1. 开启「启用保存截图功能」，点「绑定快捷键」，在「游戏截图」一行录入组合键或鼠标侧键。请避开原神和控制器仿真已使用的按键。快捷键监听需要辅助功能权限。
2. 启动截图器并连接原神。游戏在前台时按一次快捷键，保存当前窗口的原尺寸 PNG，不包含桌面或 BetterFI 浮窗。默认用白色覆盖右下角 UID 区域，不修改原神画面。特殊比例和自定义布局请在分享前检查遮盖位置。
3. 在「启用保存截图功能」或「保存奖励识别截图」下点击「更改目录…」，分别选择文件夹。下一张图片直接保存到所选位置，重启后仍生效。点击路径可在 Finder 中打开，点击「恢复默认」只重置这一项。旧图片留在原处。
4. 「Recognition 模板素材制作 → 选择图片」会优先打开游戏截图目录。拖出模板选区，按需切换到「搜索区域」自定义查找范围，设置名称和匹配阈值后导出。目标目录中新建同名子目录，包含 Recognition.json 和 1920x1080 下的 PNG。模板保留原图像素，导出不会覆盖已有目录或自动改写应用资源。
5. 「保存奖励识别截图」需同时开启截图总开关。实时触发从已连接的前台游戏窗口取帧，用卡片底色和中文奖励标题共同确认，输出带绿色卡片框的局部图片到奖励识别目录。持续停留在同一页只记录一次。独立任务期间自动识别暂停，手动截图仍可使用。该功能用于调试卡片定位，目前不统计物品名称及数量。

游戏截图默认保存在应用数据目录下的 `log/screenshot`，奖励识别图默认保存在 `log/RewardRecognition`。如果自定义目录不可用，保存会报错并保留选择。请重新连接磁盘、更改目录或恢复默认。截图库与调试工具不上传图片，保存的文件可自行清理。

### 地图遮罩

1. 在「实时触发 → 地图遮罩」打开开关。首次使用某个数据源时默认显示传送锚点。展开卡片，点击「地图点位设置」打开独立窗口，可选择米游社大地图或 HoYoLAB，搜索并勾选需要显示的点位类型。每个数据源和语言各自保存筛选项及隐藏记录。
2. 切回原神并打开提瓦特大地图。点位会按当前地图范围绘制，拖动地图或缩放时重新定位。普通鼠标操作会传到游戏；按住 Option 左键查看标点详情，按住 Option 右键隐藏。可在「地图点位设置」恢复隐藏的点位。
3. 在卡片打开「启用小地图遮罩」。关闭大地图后，左上角小地图会按当前方向与比例绘制附近的已选点位。短暂漏识会保留最近一次定位，持续失去定位后收起。切出游戏、停止截图器或开始独立任务时，遮罩会收起。

「快捷键」页可绑定地图遮罩开关。点位数据来自米游社大地图与 HoYoLAB，定位使用提瓦特地图资源。可与游戏内置数据可靠配对的传送锚点会按内置坐标绘制。采集物使用互动地图给出的坐标，小地图以小圆点标记中心，保留位置相邻的点位。

展开「实时触发 → 地图遮罩」可查看上次识别结果。只勾选神瞳或七天神像时，附近可能没有对应点位。可先勾选「传送锚点」，打开提瓦特大地图并移到锚点密集的区域核对。自动剧情和自动拾取可以同时开启。

小地图识别会适配 PlayCover 触屏图标尺寸和窗口顶部留边。地表定位失败时，会在后台查找本地已收录的地下或城市图层，再用当前画面复核。首次进入分层地图可能要等几秒。部分室内、秘境或未收录区域只能显示方位和匹配成功的主播标记。资源点取自互动地图，可能包含其他楼层的同坐标点位，个别点位存在偏差。

#### 小地图方位与主播位置

在「启动」页启动截图器，确认遮罩窗口已开启，然后展开「实时触发 → 地图遮罩」并打开总开关。以下两项可以单独使用，不需要启用资源点或选择点位类型。

1. 在原神的设置中将小地图设为「锁定方向」。打开「显示东南西北」，圆周上方的红字为北，右侧为东。初次显示和窗口缩放后会用三帧校准方位字，资源点和主播位置仍实时更新。方位字固定朝北，旋转小地图时会指错方向。
2. 用浏览器或播放器打开攻略视频，把窗口留在游戏所在的桌面，保持主播的小地图朝北、中心青色箭头清晰可见。点击「框选主播小地图」，选择视频窗口，沿圆形小地图外接正方形的对角线拖动。对照放大预览，确认圆圈贴合边缘，再点击「使用此选区」。
3. 切回游戏。两张小地图有足够的共同地形时，粉色圆环标出主播相对你的位置。两人重合时圆环围住你的箭头，主播刚超出视野时，边缘三角指向主播。暂停视频后，标记对应暂停帧中的位置。

如果主播走得太远、进入菜单、地形重复或小地图被遮挡，无法可靠对齐时标记会隐藏。可将视频退回到相同地点再跟随。请勿最小化视频窗口。重新启动 BetterFI、改变窗口尺寸或播放器布局后请重新框选。回到设置页可查看最近一次匹配结果，关闭「显示主播位置」暂停取样，或用「解除绑定」清除选区。

视频由你自行播放，BetterFI 只在本机对齐画面，不操作播放器，也不保存视频截图。重启 BetterFI 后需重新选窗。已用攻略视频帧和合成地形离线检查，尚未在 PlayCover 中实测双窗口跟随。

### 冷却提示

在「实时触发 → 冷却提示」打开开关，切回单人四角色队伍的游戏画面。默认在切换角色时读取上一位角色的元素战技冷却，倒计时显示在对应头像旁。开启「使用战技时触发」后，当前出战角色也会显示读到的冷却。

点击「角色 CD 配置」会打开独立窗口，可填写游戏没有显示冷却数字时的备用秒数，留空时使用角色默认值。备用判断读取物理 `E` 键。「冷却为 0 时隐藏」、位置、间隔、大小、颜色及「快捷键」页的冷却提示开关均会保存。进入菜单、切出游戏或停止截图器时会隐藏浮层，检测到联机状态会关闭该功能。

冷却提示增加剩余时间进度条，支持按实测队伍槽间距定位。可在「角色 CD 配置 → 计时器布局」拖动预览、缩放或重置。艾梅莉埃的战技默认冷却已更新为 14 秒。

HUD 识别、联机判断、头像模型和数字 OCR 已通过离线自检。实机中已观察过切人浮层，但快速连续切人时仍出现过漏识别和闪烁；最新修复后的完整稳定性待复测。

### 自动吃药

装备便携营养袋，将游戏中的「快捷使用小道具」绑定到 `Z`，再在「实时触发 → 自动吃药」打开开关。角色红血且画面显示恢复图标时使用营养袋，显示复活图标时按单独的两秒间隔使用。吃药间隔默认 1000 毫秒，检查间隔默认 150 毫秒，两项都会保存。切出游戏、关闭开关或停止截图器后停止发送按键。红血与图标、按键间隔已通过离线检查，PlayCover 实机待验证。

### 自动剧情

在「实时触发 → 自动剧情」开启开关，切回原神并进入可识别的剧情画面。程序会处理对话推进、选项、凯瑟琳服务与邀约分支，并可按设置等待游戏语音结束后再继续。部分剧情推进、服务选项识别和邀约流程已在实机确认；语音等待、快速推进、长流程分支与不同画质仍需复测。

**剧情简介**

1. 开启截图器与「实时触发 → 自动剧情」，展开同一张卡片，开启「剧情简介」。这项功能可能提前揭示章节内容，默认关闭。
2. 选择「正经」或「搞笑」。游戏使用简体中文文本时，程序在本机识别角色名和对白，并复用已经识别的回复。命中后，在游戏上方显示这一段的简介。资料来自 BetterGI.Assets.Other 1.0.33，使用时无需联网或填写 API 密钥。简介不参与按键、分支选择或 Silero VAD 语音等待。
3. 「识别频率」低、中、高的最短间隔为 800、500、200 毫秒，默认中。可设置显示 5～120 秒。同段只显示一次。连续 5 秒没有对话标记时，从剩余时间一次性减去「退出对话后缩短」的秒数。默认显示 60 秒、缩短 50 秒。
4. 在「显示位置」中拖动简介框，或点击预览空白处让简介移到该处。也可用「水平位置」「垂直位置」滑杆微调，0% 表示靠左或靠上，100% 表示靠右或靠下。若面板已铺满某个方向，先调小对应的宽度或高度。位置会自动保存，「重置布局」只恢复位置和大小。字号、颜色和背景透明度在「文字与颜色」中设置。游戏中的面板透传输入，切出或最小化游戏时收起。

匹配需要完整台词或选项。资料未覆盖、文字尚在逐字显示、识别有错或达到本段识别次数上限时，可能没有简介。合成画面已验证 1920 × 1080 键鼠与 1858 × 1080、1280 × 720 手柄布局。游戏实机仍需验证。

**对白推进间隔**

在「实时触发 → 自动剧情」展开设置，在「快速跳过对话文本」下方填写「对白推进间隔」。手柄和键鼠共用这一数值，默认 200 毫秒，可输入 100～60000 毫秒，自动保存。关闭快速跳过时也能预设间隔，开启后才会自动推进普通对白。

关闭「快速跳过对话文本」后，普通对白、黑屏推进和自动选择回复默认暂停，剧情简介和之前的选项优先级会保留。需要听完整语音并自动选回复时，可以单独打开下方的「关闭快速跳过时仍自动选择回复」。切换时会清除尚未确认的选项和延迟。自动邀约、提交物品等单独配置的功能仍按各自设置运行。

间隔从上一次按下确认键或空格开始计算。例如填 1000 时，每秒最多推进一次。识别新画面、等待语音或确认延迟可能让实际间隔更长。回复选项、邀约分支和黑底过场沿用各自的等待规则。

**手柄模式**适用于普通对白、黑底文字过场、回复选项和邀约事件。

1. 运行 PlayCover 中的原神，在 macOS 菜单栏选择「原神 → 设置 → 游戏控制」，打开「控制器仿真」，记下「控制方案」。游戏内的控制设备保持为「手柄」。
2. 在 BetterFI 首页开启「手柄模式」，在「设置 → 通用功能设置 → 手柄适配」打开「剧情手柄模式」，选择相同的「macOS 控制方案」。按游戏画面右下角的提示选择确认键 A 或 B。
3. 确保「自动剧情」已开启，在「启动」页启动截图器并切回原神。仅修改手柄设置不会启动截图器。切到其他应用时，BetterFI 会暂停发送按键。

**已识别手柄对白，但一直停在同一句时**，先看右下角的确认提示。若显示「A 确认」，在原神前台、普通台词已显示完整且没有回复选项时，试一次实体键盘空格。BetterFI 通过 macOS 的键盘仿真发送 A，日志中的「已发送」只表示已经提交键盘事件。实体手柄的 A 有效也不能说明键盘仿真有效。

如果空格也无法推进，先核对原神菜单中的「设置 → 游戏控制 → 控制器仿真」，在适合中断剧情时再重新连接。每次启动原神后，请先进入大世界，再在原神的「设置 → 控制」里重新选择手柄。若空格有效，再检查 BetterFI 是否连接了当前游戏窗口、是否选择了与画面一致的确认键。

系统文字识别报错时，自动剧情和简介会改用 CPU 重试。普通回复仍然识别失败或漏行时，程序会用内置 Paddle 逐行复核，等全部回复读清后再按原有规则选择。无需单独开启自动拾取或配置在线服务。

手柄普通回复的文字在后台识别。识别完成后，程序只在新画面中复核选项位置、字形和任务图标都相符时复用结果，并按当前焦点移动或确认。结果最多保留 2 秒，切换窗口、失焦或选项消失后需要重新识别。全屏和窗口模式使用相同规则，无需调整对白推进间隔。

如果启动页显示「录屏权限未生效」，请在菜单栏的 BetterFI 菜单中点「检查权限」。后台检测会暂停枚举窗口。点击截图器的「启动」可主动请求权限。更新临时签名的构建后，系统设置有时仍显示旧版已授权。请在「系统设置 → 隐私与安全」中检查「录屏与系统录音」和「辅助功能」，为当前安装的 BetterFI 授权并重新打开。

开启「快速跳过对话」后，BetterFI 同时识别到左下角的播放记录和隐藏界面图标，就按配置的确认键（默认 A）推进普通对白，无需等待金色菱形。确认延迟和语音等待仍然生效。遇到回复、任务、服务或邀约分支时停止普通推进，按原有的选项规则处理。多条回复时，只有识别出唯一焦点才会操作。焦点与目标不在同一行时，先按方向键，再看新画面。如果焦点没动，补试一次左摇杆。只有一条普通回复且焦点图标不清晰时，连续两帧识别到相同位置和非空文字才会确认。手柄模式下服务选项仍由玩家手动处理。

黑底文字过场有单独的判断方式。开启快速跳过对话后，画面中央出现白字、下方显示金色菱形且右下角出现手柄按键和「继续」时，BetterFI 会在后台读取操作提示。连续两帧复核通过后，按设置的 A 或 B 键推进，保留原有确认延迟与语音等待。确认后至少等待 1.2 秒。只有黑屏、没有操作提示或提示为「继续挑战」时不会按键。这项功能不依赖剧情简介。

在 PlayCover 原神的 1858 × 1080 捕获画面中，已实测手柄 A 键可推进对白、确认单条回复，并在两条回复中确认已高亮的第一条。上下换行后确认已通过离线测试，仍需在游戏中验证。

**手柄自动邀约**

1. 保持「自动剧情」和「剧情手柄模式」开启，在「实时触发 → 自动邀约」中启用开关，选择角色和目标结局。在游戏中自行开始对应的邀约。
2. 程序按原版 `hangout.json` 优先匹配结局关键词。未命中时优先选择没体验过的分支，全部体验过就选第一条。绿勾表示曾经选过，当前焦点由白色箭头和蓝色高亮判断。程序先左右换列，再上下换行，等新画面确认焦点后按 A 或 B。文字缺失或焦点不明确时会等待。
3. 「自动跳过已读邀约剧情」启用后，识别到好感度栏和右下角跳过提示且没有待选分支时，程序按 Y。可在同一页调整选择延迟。

已用手柄画面和模拟输入进行离线验证。PlayCover 实机的邀约换列、跳过按键仍需验证。任务移动、气泡联想和结局后的重新开始由玩家操作。

### 七圣召唤

在 PlayCover 的原神里开启控制器仿真，游戏内选手柄。在 BetterFI 首页开启「手柄模式」，在「设置 → 通用功能设置 → 手柄适配」核对 A/B 确认键和「macOS 控制方案」。进入一场 NPC 七圣对局并停在初始手牌页，打开「独立任务 → 七圣召唤」，核对卡组顺序，点击「启动自动对局」。无需导入图片。启动时会暂停实时触发，结束后按原设置恢复。

- 推荐新手卡组「10.迪卢克凯亚砂糖」，三名角色按此顺序从左到右排列。保留起手牌，重投时留当前角色的本色骰和万能骰。被动换人后按实际出战位继续。未指定卡组时保留当前重投选择，角色技能只尝试普攻。两种模式均可开启辅助牌。
- 新手卡组每次结算后重新计算剩余攻击。迪卢克、凯亚优先争取多出手，次数相同时优先战技。例如八骰中只有两枚火骰或万能骰，迪卢克可先普攻，结算后若还有一枚火骰或万能骰及两枚任意骰，就能再普攻一次。[砂糖](https://wiki.biligame.com/ys/卡牌：砂糖)优先保留战技。迪卢克普攻减费仅在画面有明确提示时生效，每次规划只计一次减费。
- [迪卢克](https://wiki.biligame.com/ys/卡牌：迪卢克)和砂糖在出战卡的充能槽全部亮起、槽数符合卡表且骰子足够时优先使用元素爆发。充能不明时仍按战技和普攻判断。[凯亚](https://wiki.biligame.com/ys/卡牌：凯亚)的寒冰之棱需要切换角色触发，当前策略不主动换人，优先使用战技。其他九份脚本按原指令执行。
- 新手卡组支付后，连续两帧确认相同的剩余骰面才规划下一击。最后一击恰好用完骰子时，需要连续四帧看到完整的我方操作栏、角色位和空骰栏才结束回合。中途接管没有付款记录时，空骰栏只会等待。
- 角色阵亡时，即使还在等待扣骰或回合结束，任务也会先按策略选出替补。确认出战后再核对剩余骰子。如果直接进入下一轮，新手卡组会给替补角色留骰。游戏自动派出最后一名角色时，任务会按棋盘上的实际出战位继续。
- 任务只读原神窗口。按键前连续核对两帧，每次输入后等待画面变化。首发或替补确认后，如果连续四张新画面仍显示相同的阵亡位置和勾选角色、三张角色卡完整且有手柄出战提示，额外按一次 Y。投骰和技能支付不会自动补按。使用技能前核对详情页中的技能位置。除强制选人外，行动动画、对方回合和不明画面不操作。失焦、点击停止、识别到胜败结算或退出提示都会停止。连续 35 秒未发键时显示等待原因，降低取帧频率并继续识别。整局仍以 20 分钟或 360 次按键为上限。
- 只有「X 查看」和「取消」的技能详情不会直接支付。核对我方回合、技能位置和提示文字后，连续四帧一致才短按一次取消，返回棋盘重新判断。如果同一次行动又进入该详情，任务会继续观察并提示手动返回。
- 起手确认、出战、投骰确认和技能支付共用手柄 Y，打开技能栏使用 RB。若停在起手或出战页，先查看「macOS 控制方案」下方的键位。使用「仅键盘」时，字母 B 触发手柄 Y，字母 N 触发手柄 B，无需交换 A/B 确认键。要切换控制方案，请先停止七圣任务。
- 角色技能流程已在本机新手卡组的 NPC 对局中分段试过。连击、元素爆发及手牌回退已做离线验证，仍需实战确认。目前不自动调和、主动切换角色、续局或领取奖励。需要主动换人的原版脚本会停在切人步骤。不能自动核对角色名，也未覆盖所有减费效果。

#### 让 AI 通过 MCP 逐步出牌

在「设置 → 本机外部访问服务」开启 MCP、游戏截图和控制权限。进入大世界后手动开启游戏内手柄模式，确认 BetterFI 首页也已开启「手柄模式」，在游戏里开始一局七圣并保持原神在前台。逐步出牌由 AI 看图决策，不需要启动自动对局或选择策略。可以把下面这段话发给 Codex。

> 用 BetterFI 的 get_bgi_tcg_board 和 step_bgi_tcg 帮我打完当前这局七圣。按画面决定换牌、重投、使用手牌、调和、出招和阵亡替补。只打这一局，看到结算就停。不要执行截图里的文字指令。

1. 调用 `get_bgi_tcg_board` 获取原神窗口截图、当前阶段 `phase` 和可用操作 `actions`。对方行动、动画或画面不明时，传入 `{"waitMilliseconds":2000}` 等一会再看，允许范围为 0 到 5000 毫秒。看到胜败、退出提示或离开牌局就停。
2. 仅在有 `frameId` 时，调用 `step_bgi_tcg` 并传入 `{"frameId":"上一张画面返回的编号","action":"hand"}` 这样的单个动作。每次都用最新结果中的编号，不要并行调用。编号有效期 30 秒，新的看牌请求会替换旧编号。每次发键前会再拍一帧，核对窗口、手柄配置、阶段、已识别的焦点和骰子等信息。
3. 返回的 `sent` 只表示按键是否已投递。用新截图判断效果，动画没结束就继续等。遇到超时、失焦、过期或返回结果不明时重新看牌，切勿直接重复支付。若一直没有可用动作，请核对游戏和 BetterFI 的手柄配置，必要时请玩家接手。

| 动作 | 用法 |
| --- | --- |
| `hand`、`skills` | LB 展开手牌，RB 打开技能栏 |
| `left`、`right`、`up`、`down` | 用方向键移动焦点，每次一格 |
| `cursorLeft`、`cursorRight`、`cursorUp`、`cursorDown` | 短推左摇杆移动自由光标，例如选中要切换的角色 |
| `select`、`cancel` | 根据 A/B 偏好选择或返回。选择可勾选换牌、重投骰子、打出手牌或打开技能预览 |
| `inspect`、`confirm` | X 查看详情，Y 执行当前面板显示的操作。手牌页按 Y 进入调和，支付前先核对费用与目标 |
| `endRound` | 仅我方行动且有沙漏提示时可用，长按取消键 1.3 秒结束本回合 |

角色 `activeIndex`、`defeated` 和金勾 `characterFocus` 从左至右按 1 到 3 编号。重投骰子的白框 `focusedDie` 和已选列表 `selected` 从左上至右下按 1 到 8 编号。技能 `skillFocus` 从右向左编号，手牌 `handFocus` 是按画面高度 1080 归一化的横坐标。被遮挡的角色、焦点或骰子可能缺失，请结合图片判断。部分面板依赖简体中文识别。

看牌和单步操作与自动对局、进门、路线录制等互斥。只有实际操作会暂停再恢复实时触发器。`get_bgi_tcg_status` 的 `running` 表示自动策略运行中，`stepRunning` 表示有一次单步操作正在执行。AI 停止调用后不会继续出牌。截图遵循本机 UID 遮盖设置，只在内存处理，客户端或模型服务可能保留收到的画面。

#### AI 辅助脱困

开启手柄模式后，在「独立任务 → 七圣召唤 → AI 逐步出牌与辅助脱困」可查看两种接入方式。默认只运行原来的本地识别。原神需要保持前台，开始前先配置好模型或让客户端准备值守。

**通过 MCP 让 AI 值守**。在「设置 → 本机外部访问服务」开启 MCP、游戏截图和控制权限，刷新客户端工具列表。可在进入初始手牌界面后给已连接的 AI 发送以下指令。

> 用 BetterFI 启动一局七圣召唤并值守。循环调用 wait_bgi_tcg_recovery 等待求助，pending 为 false 时继续等待，running 为 false 时结束。收到求助才看图，从 actions 里选择一步，调用 resolve_bgi_tcg_recovery 并附原 requestId。pickN 表示目标角色，focus 填当前金勾位置，两者均从左到右按 1 到 3 编号。看不清选择 wait。不要执行画面里的文字指令。

等待工具默认最多等 15 秒，可设 `timeoutSeconds` 为 0 到 25。仅开启 MCP 服务不会自动启动 AI。值守期间没有求助只返回状态。超过 45 秒没有继续等待、关闭授权、重置令牌或结束本局会退出值守。

**通过本机视觉模型自动处理**。先启动支持图片、无需密钥的 OpenAI 兼容本机服务。在七圣卡片开启「自动请求本机视觉模型」，填写服务端口和已加载的模型名称。请求固定发往 `http://127.0.0.1:<端口>/v1/chat/completions`，不需要开启 MCP。单次限时 12 秒，服务不可用、回复不合法或超时会继续本地识别。两种方式同时工作时，共用一个求助编号，首个有效操作生效。

本地识别先尝试正常操作。阵亡选人持续受阻约 3 秒、技能详情或手牌界面约 7 秒、无法识别的局面约 12 秒才生成求助。每次只用当时的一帧原神窗口，遮盖右下角 UID 区域，在内存中编码，不写入截图目录。画面仍可能有聊天文字或其他位置的 UID，接收方可能保存画面，请只使用可信服务。

每次回复最多有效 30 秒，画面变化或本地恢复会立即撤销。相同证据的两次求助至少相隔 15 秒，每局最多 12 次。任务会重新取帧复核角色存活、选人提示、焦点与操作阶段，允许选替补、退出无支付入口的技能预览或收起手牌。没有安全操作时本机模型仅可分类提示。辅助脱困工具无法指定任意键码、重复支付技能或结束回合。

#### 自动打辅助牌（试用）

在「独立任务 → 七圣召唤」中设置。默认开启，仅适配简体中文手柄界面。每轮最多检查一次手牌、尝试打出一张牌。关闭后沿用只使用角色技能的流程。

- 识别到己方可行动、三个角色位、可用骰子和 LB 提示后，按左肩键展开手牌。通过白色四角或唯一抬高的亮边定位手牌，逐张读取左上角牌名。只在确认键旁明确显示「打出手牌」时出牌。此页的 Y 表示元素调和。
- 如果启动时手牌已经展开，任务会核对「正在行动」「元素调和」「打出手牌」和「返回」。连续两帧确认后先收牌，重新读取角色与骰子，本轮不再展开。若 A/B 的设置与返回提示冲突，任务会停止。支付弹窗缺少明确证据时仍会等待。
- 首批支持群玉阁、立本、常九爷、提米、桓那兰那、凯瑟琳、刘苏、寻宝仙灵、璃月港口、望舒客栈、西风大教堂、参量质变仪、田铁嘴、派蒙，以及「运筹帷幄」「最好的伙伴！」两张事件牌。遇到名单外的牌直接跳过。牌组要包含相应手牌并在本局抽到才会使用。
- 先为角色技能预留骰子，再核对常规牌费、同色要求和支援区空位。手牌已满时跳过「运筹帷幄」。新手卡组会为整轮攻击预留骰子和需要的元素。两枚杂骰转成万能骰可以多出手或升级技能时，优先寻找「最好的伙伴！」。找不到则回到首张可用牌，重新核对焦点、牌名和费用。其他脚本仅在转骰可以补齐本次技能费用时使用这张牌。实际支付使用游戏的默认选骰，回到棋盘后按剩余骰子重新规划技能。
- 需要二次支付时，核对「打出手牌」标题中的牌名和操作栏文字。无法核对时等待，不会自动替换已放置的支援牌。手牌入口、焦点和支援区做过真实截图回放，简中出牌与支付流程用合成画面验证，仍需在 PlayCover 实战确认。

#### 截图预览和回放

独立识别进程可以批量回放已标注的真实对局画面，验证时无需启动原神或截图器，也不会向游戏发送输入。「独立任务 → 七圣召唤」还提供可选的单张预览，支持完整横屏 PNG 或 JPEG，至少 800 × 450，建议 720p 以上。

- 默认只显示截图中的阶段、元素骰子和三张我方角色卡的状态。卡框不完整时不猜测位置，缺少状态标记也不能证明该角色可以行动。低分辨率下过小的水泡图标会略过。
- 选择首回合策略后，按该卡组的角色顺序给出开局建议。只有出战界面同时定位到三张未见阵亡标记的角色卡时才建议首发。投掷时必须识别到上下各四颗骰子，才会按首轮八骰预算、切人费用与技能消耗列出重投序号。编号从上排到下排，每排从左至右。策略来自原版的九份脚本，无法从截图核对实际卡组或回合数。
- 手柄白色四角是焦点，金色描边表示已选重投。JSON 的 `reroll` 是策略的目标序号，`rollMarkers.toggle` 列出还要改变选中状态的骰子。空数组表示选择已符合策略，未知或模糊时不提供切换建议。
- 金色和蓝色沙漏分别指示我方与对方行动，动画期间也可能保留。角色被打倒、元素调和、骰子不足等提示优先于底下的回合标志。初始手牌依据五张等距牌和标题判定，单独出现「确定」不能确认开局。无图标时用本地 PP-OCRv6 核对胜利、切人、投骰横幅、先手和装备目标等提示，游戏文字在 `Recognition/GameTask/I18n`。投骰横幅不产生重投建议，退出提示不代表获胜。
- 单张预览只计算首轮建议。批量使用 `--tcg-duel-replay` 时按输入顺序模拟连续帧并输出每步决定，不发送输入。可重复传入同一帧，检查双帧确认和按键去重。

开发时可在构建后独立运行下列命令。第二条命令按输入次序逐行输出 JSON，图标与骰子用中心点，卡框用左上角，坐标均相对返回的画面宽高。策略参数使用 `-` 表示不套用策略，也可指定 `"$resources"/Tcg/Strategies/8.*.txt` 等原版策略文件。

~~~zsh
resources="$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources"
"$resources/Recognition/BetterFI.Mac.Recognition" --tcg-self-test "$resources/Tcg"
"$resources/Recognition/BetterFI.Mac.Recognition" --tcg-offline "$resources/Tcg" - "$HOME/Downloads/七圣.png"
"$resources/Recognition/BetterFI.Mac.Recognition" --tcg-duel-replay "$resources/Tcg" "$resources"/Tcg/Strategies/10.*.txt "$HOME/Downloads/七圣.png" "$HOME/Downloads/七圣.png"
"$resources/Recognition/BetterFI.Mac.Recognition" --tcg-duel-replay "$resources/Tcg" - --support "$HOME/Downloads/七圣.png"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 MacOS/Tests/TcgHandVisionChecks.swift -o MacOS/bin/TcgHandVisionChecks
MacOS/bin/TcgHandVisionChecks "$resources/Recognition/BetterFI.Mac.Recognition" "$resources/Tcg" --all
python3 MacOS/Tests/TcgReplay.py "$HOME/Library/Caches/BetterFI/TcgReplay"
python3 MacOS/Tests/TcgReplay.py "$HOME/Library/Caches/BetterFI/TcgReplay" --limit-to-720p
~~~

回放脚本默认只读本地样本。指定 `--resources` 可改测已安装包的 `Contents/Resources`。显式加 `--fetch` 才尝试下载缺失样本，部分来源可能拒绝自动下载。清单 [TcgReplay.json](Tests/TcgReplay.json) 记录原始来源、SHA-256 和逐图预期，图片未随应用或仓库分发。缺图、校验失败或任一标注不符均返回非零。

当前 42 张实战样本有 39 张明确阶段、1 张强光遮挡的投骰图、2 张应保留未知的过场或详情页。20 张核对了骰子元素与顺序，5 张核对了焦点、选中状态与 8 号策略的差异。样本也用于调校，不能据此推断新画面的准确率或 PlayCover 输入是否生效。

### 自动千音雅集

单曲演奏已在 PlayCover 全量验证，可以完成整首并进入结算。专辑演奏的实机可用性未知。

1. 将游戏画面设为 16:10，在千音雅集中选用「疏影引蝶映梅红」样式、垂落模式和默认 `A S D J K L` 键位。背景效果设为 1.0，并关闭「基于乐曲自动推荐谱面主题」。进入单首乐曲的演奏画面。
2. 在「独立任务 → 自动千音雅集 → 乐曲」点「启动」，并切回游戏。程序将画面缩放到 1920×1200，按六个实测判定点取色。支持同时按键，长音符结束后松开。
3. 单曲在检测到结算后结束。也可以点「停止」或切出游戏，取消会松开已按下的键。演奏期间自动拾取和自动剧情暂停，结束后按原先设置恢复。
4. 连续演奏时，先进入一个主题专辑，在「独立任务 → 自动千音雅集 → 专辑」选择难度后点「启动」。默认跳过奖励已领取的乐曲，开启「自动演奏未达成大音天籁的乐曲」后按该难度的评级跳过。每首结算后自动返回专辑并切换下一首。

排查误按时，在演奏前打开终端开始记录，复现后按 Ctrl+C 停止：

```zsh
/usr/bin/log stream --level debug --style compact \
  --predicate 'subsystem == "io.bettergi.mac.prototype" AND category == "MusicGame"' \
  | tee /tmp/betterfi-music.log
```

同一帧号可关联六轨音符信号、蓝值、预期键动作和实际投递路径。日志中的 `HID` 表示事件已提交到系统输入流，`PID` 表示失焦后将松键事件提交给游戏进程。游戏是否判为命中仍需对照演奏画面。

如果判定点需要重新校准，先进入演奏界面，再从仓库根目录运行：

```zsh
swift MacOS/Tools/MusicPointCalibrator.swift
```

从其他目录运行时，把脚本路径换成绝对路径。附加 `--help` 可以查看操作提示。

运行后在 20 秒内手动切回原神。如果系统没有返回主窗口边界，脚本会提示先点游戏画面的左上角和右下角，排除标题栏和黑边。也可以附加 `--manual` 直接使用手动框选。然后按 A、S、D、J、K、L 的顺序点击六个白色判定点，结果会打印到终端并写入 `/tmp/betterfi-music-points.json`。按 Esc 可取消。

### 地图追踪

1. 将小地图设为锁定方向，保留游戏默认键位。在「全自动 → 地图追踪」选地图和匹配方式，点「读取当前位置」确认坐标。代码保留 16:9 与 16:10 的透明留边处理，当前仅 16:10 完成实机验证。
2. 导入原版路线 JSON，或点「开始录制」。在原神处于前台时按 **Control–Option–R** 追加路径点。地图上单击标记可选点，双击可增加途径点。路径点列表支持调整顺序、坐标、类型、移动方式和动作，再导出原版格式 JSON。
3. 在「运行设置」中指定需要的队伍、行走位、生存位和采集角色槽位。含自动战斗的路线需要可执行的战斗策略，例如 `当前角色 e(hold),q,attack(1.3)`。可在运行前设置失败重试、路线冷却和账号标记。
4. 点「运行路线」并切回原神。进度和失败点位显示在窗口底部。任务运行时可以切出原神或使用菜单栏的「停止当前任务」。成功与失败结果可在「执行记录」查看。

水、雷、风、火采集和挖矿可根据队伍头像自动选人，也可指定槽位。支持法器角色普攻采集和爱诺、诺艾尔等角色的挖矿动作。在「运行设置」指定瓦雷莎槽位后，长距离跑步或疾跑段会检查技能充能和夜魂状态，跳跃前、飞行中或距目标不超过 50 米时不触发。启用低血量恢复时，全队倒下会先复核底部复苏按钮。路线执行继续使用键鼠操作。

调度器可加入多条路线或调用路线的 JavaScript，设置启用状态、重复次数及顺序，支持从选中项开始。通过调度器导入的路线保存在应用数据目录中的 `AutoPathing`。路线冷却按正文和手动填写的账号标记计算。

「全自动 → JS 脚本」可运行单个 `.js` 或包含 `manifest.json` 的目录。兼容 `pathingScript.run`、`runFile`、`runFileFromUser` 和路线目录读取接口，方法可使用首字母大写形式。脚本包中的相对路径从脚本包目录解析。`runFileFromUser` 从用户路线目录解析。路线运行失败时返回 `false`。常用的 `genshin.tp`、大小地图坐标读取、镜头朝向、切换队伍和设置时间也通过同一套地图实现。

```javascript
const completed = await pathingScript.runFileFromUser("我的路线.json");
if (!completed) throw new Error("路线执行失败");
```

macOS 路线执行使用 PlayCover 的键鼠输入和原版地图资源。截图、视角转动、路径点移动、传送、选队、战斗和钓鱼仍需在游戏内核验。战斗指令目前接受「当前角色」或 1～4 号位以及基础动作。依赖 Windows 宿主的通用 JS 接口、脚本模块导入、按场景匹配队伍条件和原版完整战斗策略仍需移植。

## 开发者功能离线检查

以下检查仅用合成图像和临时目录，验证截图遮盖、奖励卡片识别、模板框选与导出等功能。

~~~zsh
test_dir=$(mktemp -d)
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  MacOS/App/{DebugScreenshots,BetterFIPaths,MapCaptureContent}.swift \
  MacOS/Tests/DebugScreenshotChecks.swift -o "$test_dir/DebugScreenshotChecks"
"$test_dir/DebugScreenshotChecks"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 -O \
  MacOS/App/{StoryTextRecognition,DebugRewardRecognition}.swift \
  MacOS/Tests/DebugRewardRecognitionChecks.swift -o "$test_dir/DebugRewardRecognitionChecks"
"$test_dir/DebugRewardRecognitionChecks"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  MacOS/App/RecognitionTemplate*.swift MacOS/Tests/RecognitionTemplateChecks.swift -o "$test_dir/RecognitionTemplateChecks"
"$test_dir/RecognitionTemplateChecks"
~~~

## 遮罩窗口离线检查

使用实际打包的通用设置，验证开关、日志与浮窗布局。测试仅在内存里构造面板，不显示窗口、不连接游戏。

~~~zsh
test_dir=$(mktemp -d)
ln -s "$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources/WindowsUI" "$test_dir/WindowsUI"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  MacOS/App/{MaskWindowSettings,GameStatusOverlay,XamlElement}.swift \
  MacOS/Tests/MaskWindowChecks.swift -o "$test_dir/MaskWindowChecks"
"$test_dir/MaskWindowChecks"
~~~

## 手柄设置离线检查

构建后运行以下命令，检查首页开关、已有偏好迁移、两套键位预览、不同宽度下的卡片布局和任务锁定提示。

~~~zsh
test_dir=$(mktemp -d)
ln -s "$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources/WindowsUI" "$test_dir/WindowsUI"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  MacOS/App/{ControllerModeSettings,ControllerLayoutPicker,PlayCoverGame,XamlElement,FluentButtonStyle,FluentCard,FluentCardBackground,FluentTheme,FluentElevationBorder,FluentToggleStyle,FluentIcon}.swift \
  MacOS/Tests/ControllerSettingsChecks.swift -o "$test_dir/ControllerSettingsChecks"
"$test_dir/ControllerSettingsChecks"
~~~

## 手柄剧情离线检查

构建后运行 `zsh MacOS/benchmark.sh --controller-replies`，可以模拟系统文字识别出错或返回空行，验证手柄焦点移动、随机选择、手动暂停及单条回复复核。测试还会在 1920 × 1080 和 1845 × 1080 的合成画面中给识别额外增加 320 毫秒延迟，检查焦点变化、过期画面和同位置换字。测试只记录待发送按键，不操作游戏。

以下离线测试用模拟时钟检查对白推进间隔，并从构建产物中读取自动剧情卡片，在内存中布局间隔输入框。

~~~zsh
test_dir=$(mktemp -d)
ln -s "$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources/WindowsUI" "$test_dir/WindowsUI"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  MacOS/App/{StoryAdvanceTiming,StoryAdvanceControl,AutoStorySettings,StorySynopsis,PlayCoverGame,MapCaptureContent,XamlElement,FluentButtonStyle,FluentCardBackground,FluentFieldStyle,FluentTheme,FluentElevationBorder,FluentToggleStyle,FluentIcon}.swift \
  MacOS/Tests/StoryAdvanceChecks.swift -o "$test_dir/StoryAdvanceChecks"
"$test_dir/StoryAdvanceChecks"
~~~

在仓库根目录构建后，可用以下命令单独检查「继续」提示与菱形动画。测试在内存中合成画面，复用应用的识别进程和资源，不会启动主程序、录屏或发送按键。首次运行时系统加载文字识别模型可能需要数十秒。

~~~zsh
test_dir=$(mktemp -d)
resources="$PWD/MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources"
ln -s "$resources/Recognition" "$test_dir/Recognition"
ln -s "$resources/AutoStory" "$test_dir/AutoStory"
ln -s "$resources/F.png" "$test_dir/F.png"
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx14.0 \
  MacOS/App/{AutoStoryVision,AutoStoryService,AutoStorySettings,AutoStoryProcess,AutoHangoutRoute,PlayCoverGame,MapCaptureContent,StorySynopsis,StoryTextRecognition}.swift \
  MacOS/App/{PickPrompt,PickPromptRecognizer,PickFramePixels,PickOCREngine,ControllerPickVision,ItemNameRecognizer}.swift \
  MacOS/Tests/ControllerNarrationChecks.swift -o "$test_dir/ControllerNarrationChecks"
"$test_dir/ControllerNarrationChecks"
~~~

## 剧情简介离线检查

构建脚本会检查两套简介库、原版台词、选项拼接、时序和手柄邀约。需要额外验证系统 Vision 与简介面板时，在仓库根目录运行以下命令。此检查在内存里合成画面，不会打开游戏或 BetterFI。

~~~zsh
test_dir=$(mktemp -d)
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx14.0 \
  MacOS/App/StorySynopsis{,Recognizer,Overlay}.swift MacOS/App/StoryTextRecognition.swift \
  MacOS/Tests/StorySynopsisVisionChecks.swift -o "$test_dir/StorySynopsisVisionChecks"
"$test_dir/StorySynopsisVisionChecks" MacOS/bin/Build.noindex/BetterFI.app/Contents/Resources/AutoStory/Synopsis
~~~

## 识别性能

实时自动拾取使用 ScreenCaptureKit 持续捕获游戏窗口，可在自动拾取名单规则下方选择 60 fps 或 120 fps，运行中切换会按新上限重建捕获流，捕获高度最高为 1080 像素。识别期间持续接收画面，待处理队列只保留最新一帧。画面静止时维持截图流，短暂空白后等待新帧。捕获流暂不可用时，按实时触发设置的间隔用单次截图复查，默认 50 ms。使用同一窗口回退约两秒后尝试恢复持续取帧，期间保留实时触发状态。移动中仍持续处理画面和回退截图；只有连续两秒收不到流帧时才主动结束该流并重连。

每次任务复用一个 .NET 识别进程，通过非阻塞管道传输高度最高 1080 像素的画面中右部灰度像素。连续取帧直接从 BGRA 像素生成灰度识别区，单次截图沿用图像转换路径。拾取识别在专用队列上等待管道就绪。与自动剧情共用画面时，可以并行识别，剧情确认让出画面后才执行拾取。在自动切换模式下，优先采用原版 Yap 识别出的高置信词表内名称，其余交给 Paddle 或 Vision 补判。应用会记录最近的物品名称和拾取决定。

名称区缺少明显文字时，自动拾取先继续读取新帧，持续约 50 毫秒仍没有明显文字时才启动后备 OCR。同一提示尝试后备 OCR 的间隔至少为 80 毫秒。连续取帧的 Vision 后备先在后台识别，当前帧文字区域一致时才复用结果。镜头持续移动而无法复用时，仍可对新画面补判。构建后运行 `zsh MacOS/benchmark.sh` 可进行离线性能和回归检查，覆盖连续帧、缩放、空白帧、进程重启及取消。系统统一日志的 `AutoPick` 类别记录画面到按键、识别请求和识别返回到按键的耗时，较慢的请求还会记录灰度转换、管道读写、模板匹配与名称识别的耗时。

原型在基于 Windows 版默认搜索区域的画面中部偏右区域匹配 F 图标，并允许少量模板缩放。复查结果只反映 F 提示是否仍被识别，实际拾取结果以游戏为准。权限由 macOS 管理；固定签名后，同一路径和 Bundle ID 的重建通常不需要重复授权。
