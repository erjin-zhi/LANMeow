# 懒喵 LANMeow 方案设计

> 状态：M1–M6 已完成（实现情况和待真机验证的点见第 15 节）；M7 节点转换也已完成（第 14 节）。标 ⚠️ 的地方要在真机上验证后才能定。

## 1. 一句话流程

在 Mac 上打开懒喵 LANMeow（原生 Mac App，常驻菜单栏）→ 自动找出本机对局域网开放的代理端口 → 在本机开一个小 HTTP 服务，App 窗口里显示二维码和两条命令：

- iPhone / 安卓扫二维码，打开对应设备的配置页
- Windows 在 PowerShell 里粘贴一条命令
- Mac 在终端里粘贴一条命令

每种设备都另配一条“取消代理”的操作。落地页上还有常见代理客户端的下载列表，由 Mac 经代理从官方地址拉取后转发给设备（第 6 节）。

## 2. 局域网代理示例

假设 Mac 的局域网地址是 `192.168.50.100`，代理工具向局域网开放 HTTP 端口 `6152` 和 SOCKS5 端口 `6153`。以下地址和端口仅供示例，实际以「概览」页为准。

增强模式可能把默认路由指向虚拟网卡。应优先选择物理网卡的局域网地址，避免把虚拟地址或只监听回环接口的端口提供给其他设备。

## 3. 总体架构

```
Mac（懒喵 LANMeow.app，SwiftUI，菜单栏 + 主窗口）
├─ 探测模块：lsof 列监听端口 → 协议探测 → 出口连通测试
└─ HTTP 服务：0.0.0.0:7788（固定端口，可改），各类链接分别校验 token
   ├─ /s/<token>       手机落地页（按 UA 分流 iPhone / 安卓 / 电脑）
   ├─ /pac/<PAC token>/proxy.pac        PAC（M2 已实现）
   ├─ /w/<token>、/w/<token>/off     PowerShell 设置 / 取消（M2 已实现）
   ├─ /m/<token>、/m/<token>/off     Shell 设置 / 取消（M2 已实现）
   ├─ /health                       健康检查，不需要 token
   ├─ /api/<token>/status            设备页配置版本，不重置闲置计时
   ├─ /i/<token>/LANMeow.mobileconfig  iPhone Wi-Fi 描述文件（M3）
   ├─ /c/<token>/LANMeow.yaml       安卓 Clash 配置（M4）
   ├─ /api/<token>/clients/<平台>   客户端列表 JSON（M6）
   ├─ /n/<节点 token>/<文件>          按需共享节点
   └─ /dl/<token>/<客户端>/<文件名>   客户端下载中转（经本机代理拉取 GitHub，并缓存）

iPhone / 安卓 ──扫码──▶ /s/<token>
Windows      ──irm | iex──▶ /w
其他 Mac     ──curl | sh──▶ /m
```

**一个二维码**：内容是 `http://192.168.50.100:<端口>/s/<token>`。手机相机扫码后在浏览器打开，页面按 UA 判断设备并显示对应的按钮。电脑一般不扫码，所以 App 窗口里直接给出命令文本，点击复制即可。

## 4. 代理方式：手动代理 vs PAC

| | 手动代理（直连 Surge 端口） | PAC（由懒喵 LANMeow 提供） |
| --- | --- | --- |
| 配好后是否依赖懒喵 LANMeow 继续运行 | 不依赖，只要 Surge 开着 | 依赖，PAC 文件要从它取 |
| 支持 SOCKS5 | iOS / 安卓 Wi-Fi 代理只认 HTTP | PAC 里可写 `SOCKS5 ip:port` |
| 局域网地址绕过 | 安卓、Windows、Mac 可设绕过列表；iOS 手动模式不能 | PAC 里写规则即可 |
| 以后换端口 | 要重新配置每台设备 | 改 PAC 即可 |

**建议**：默认用**手动代理 + HTTP 端口**，配完即可关掉懒喵 LANMeow；只有当本机只开放了 SOCKS5 时，才自动切到 PAC。主窗口提供开关，可以手动改用 PAC。

## 5. 各设备方案

### 5.1 iPhone：Wi-Fi 描述文件

iOS 不让网页直接改系统代理。能在**非监管设备**上用的办法是 `com.apple.wifi.managed` 描述文件，里面可以写 `ProxyType=Manual` + `ProxyServer` + `ProxyServerPort`，或者 `ProxyType=Auto` + `ProxyPACURL` + `ProxyPACFallbackAllowed`。全局 HTTP 代理（`com.apple.proxy.http.global`）需要监管设备，不考虑。

流程：

1. 在 Mac 上填写 Wi-Fi 名称和密码，免密网络手动勾选「开放网络」。更换网络名称会清空旧密码，退出应用后清除内存中的 Wi-Fi 信息。
2. iPhone 扫码 → Safari 打开落地页 → 点「安装代理配置」→ 下载 `.mobileconfig`。
3. 打开设置 →「已下载描述文件」→ 安装（要输锁屏密码，会显示“未签名”）。

实际操作大约 4 下，没法做到真正的“一键”，这是 iOS 本身的限制。

要注意：

- 描述文件里的 SSID 和密码必须跟手机当前连的 Wi-Fi 完全一致，否则连不上。
- SSID 怎么自动获取：新版 macOS 对 SSID 做了隐私限制，自动读取可能拿到的是 `<redacted>`，所以主窗口**以手动填写为准**，能读到就预先填上。Wi-Fi 密码可以用 `security find-generic-password -D "AirPort network password" -wa <SSID>` 从钥匙串读取，会弹出系统授权框，这一步可选。
- Mac 用有线网时，填的应该是手机所连的 Wi-Fi。
- **取消代理** = 删除这个描述文件。⚠️ 删除时这个 Wi-Fi 可能被一起移除，需要重新输密码，要实测。
- ⚠️ 手机里已经保存过同名 Wi-Fi 时，安装描述文件后是覆盖原来的还是另存一条，要实测。

可以以后再加的：手机装了 Shadowrocket / Surge iOS 时，另给一个导入链接（属于 VPN 方式，不需要 Wi-Fi 密码）。

### 5.2 安卓：两种方式都给

安卓网页没有任何接口能改 Wi-Fi 代理，Wi-Fi 二维码（`WIFI:` 格式）里也不带代理字段。落地页同时给出两种方式：

**A. 不装 App：照着填（推荐给大多数人）**

- 页面上用大字显示「主机名 `192.168.50.100`」「端口 `6152`」，每项带复制按钮。如果用 PAC，就只显示一个 PAC 网址。
- 配上通用步骤：设置 → WLAN → 当前网络详情 → 代理 → 手动。各品牌入口名称不同（小米/澎湃、OPPO/ColorOS、vivo、三星），列出常见几家的写法。
- 取消代理：把代理改回「无」。

**B. 已装 Clash 类 App：真正一键**

- 按钮链接是 `clash://install-config?url=<URL 编码后的 /c/token/LANMeow.yaml>`，FlClash、Clash Meta for Android 都认这个格式。
- `clash.yaml` 里只有一个节点，指向 Mac 的 HTTP 或 SOCKS5 端口，规则是 `MATCH`，局域网地址走直连。
- 走 VPN 模式，所有 App 都生效，SOCKS5 也能用；取消就是在 App 里关掉或删掉配置。

⚠️ 安卓 Wi-Fi 代理选 PAC 时，如果 PAC 取不到，各家系统的表现不一样，要实测。这也是安卓默认用手动代理的原因。

### 5.3 Windows：PowerShell 一条命令（M2 已实现）

```powershell
irm http://192.168.50.100:7788/w/<token> | iex
```

脚本模板：`Core/Sources/ProxyBeamCore/Resources/scripts/windows-on.ps1`、`windows-off.ps1`、`windows-common.ps1`。

- 不需要管理员权限，只改当前用户。
- 通过 `Add-Type` 编译一小段 C#，调用 WinINet 的 `InternetSetOption(INTERNET_OPTION_PER_CONNECTION_OPTION)` 写入代理，再发送 `SETTINGS_CHANGED` + `REFRESH`，已打开的浏览器立即生效。这和「设置 → 网络和 Internet → 代理」走的是同一套接口，比直接改注册表可靠。
- 手动代理：`ProxyServer=ip:port`，绕过列表为本机、`*.local`、`10.*`、`172.16–31.*`、`192.168.*`、`169.254.*` 和 `<local>`。PAC 模式：只设置 `AutoConfigURL`。
- 第一次运行时把原设置备份到 `%LOCALAPPDATA%\proxy-beam\backup.json`，再运行不会覆盖这份最初的备份。
- 写完后读回检查，结果用中文提示；最后打印当前窗口可用的 `$env:HTTP_PROXY` 等命令，不自动写入。
- 整个脚本包在 `& { }` 里，变量不会留在用户的 PowerShell 会话中。

取消：`irm .../w/<token>/off | iex`。有备份就恢复并删除备份；没有备份就关闭手动代理，自动代理只在指向懒喵 LANMeow（网址里含 `/pac/<PAC token>/`）时才清掉。

不改 WinHTTP（部分系统服务使用，需要管理员权限），脚本里会提示。

⚠️ 本机没有 PowerShell，M2 只用单元测试检查了脚本结构（没有残留占位符、here-string 成对、花括号平衡），**还没有在 Windows 上实际运行过**。要实测的点：Windows PowerShell 5.1 的 `irm` 是否按响应头的 `charset=utf-8` 解码中文；`Add-Type` 在启用了受限语言模式的公司电脑上会被禁止。

另外提供一份「离线版」：把完整脚本直接显示出来，复制即可执行，不依赖懒喵 LANMeow 是否在运行（还没做）。

### 5.4 Mac：Shell 一条命令（M2 已实现）

```bash
curl -fsSL http://192.168.50.100:7788/m/<token> | sh
```

脚本模板：`Core/Sources/ProxyBeamCore/Resources/scripts/mac-on.sh`、`mac-off.sh`，只用 POSIX sh。

- 对 `networksetup -listallnetworkservices` 里所有启用的服务：
  - 手动模式：`-setwebproxy`、`-setsecurewebproxy` 指向 HTTP 端口，有 SOCKS5 时再 `-setsocksfirewallproxy`，并写入绕过列表；关掉自动代理。
  - PAC 模式：关掉三种手动代理，`-setautoproxyurl` 指向懒喵 LANMeow 的 PAC。
- 第一次运行时，把每个服务原来的手动代理、绕过列表、自动代理写成一个可直接执行的恢复脚本 `~/.proxy-beam/restore.sh`；再运行不覆盖。用 `sudo` 运行时备份仍放在原用户的主目录。
- 每个服务设置后读回检查，打印 ✓ / ✗；一个都没成功时提示改用 `curl ... | sudo sh`。
- 最后打印终端用的 `export http_proxy=... https_proxy=... all_proxy=...`，不写入 shell 配置文件。
- 服务名里有空格、引号、`*` 都能正确处理（有测试）。

取消：`curl -fsSL .../m/<token>/off | sh`。有备份就执行恢复脚本并删掉；没有备份就关掉三种手动代理，自动代理只在指向懒喵 LANMeow 时才关。

测试方式：`MacScriptTests` 在临时目录里真的运行生成的脚本，`PATH` 里放一个假的 `networksetup`（`Tests/ProxyBeamCoreTests/Fixtures/networksetup`，输出格式照抄 macOS 27），检查设置和恢复结果。**不会碰本机真实的网络设置。**

⚠️ 还没在真实 Mac 上运行过：普通管理员账户执行 `networksetup -set...` 是否会弹授权或要求 sudo，要实测。

### 5.5 服务端（M2 已实现）

- Hummingbird 2.29，代码在 `Core/Sources/ProxyBeamCore/Server/ShareServer.swift`。
- 默认端口为 7788。换端口时先启动新监听，失败则保留原服务。停服时只更新设置。无上游代理时可继续通过当前服务获取撤销脚本。
- 普通配置链接的令牌为 12 位小写字母和数字，每次启动随机生成。App 在本机保存独立的 PAC 令牌，仅供 PAC 路由使用。无效令牌返回 404。
- 所有响应带 `Cache-Control: no-store`。
- `ShareContext` 保存当前要分享的代理，App 里切换代理、地址、方式时直接更新，不用重启服务。
- 若请求从本机另一地址进来，只保留该网卡可用的代理端口。忽略非本机地址的 `Host` 头。
- 只有 SOCKS5、没有 HTTP 代理时，自动改用 PAC（`ShareTarget.mode`）。
- 落地页 `/s/<token>`：见 11.5 和第 15 节。

## 6. 客户端下载中转

**要解决的问题**：新设备还没有代理，打不开 GitHub，也就下载不到代理客户端，先有鸡还是先有蛋。懒喵 LANMeow 提供一个客户端列表，设备点下载时，由 Mac 经本机代理去官方发布地址实时拉取，再在局域网里转发给设备。

### 6.1 入口

- 手机落地页和电脑访问的落地页（同一个 `/s/<token>`，按 UA 分流）都加一个「下载客户端」区块，默认只显示当前平台的客户端。
- 安卓的「B. Clash 类 App 一键导入」前面加一步：没装的话先在这里下载 FlClash，装好后再点导入。
- 电脑不扫码，所以主窗口上同时显示落地页网址，可以复制后在电脑浏览器里打开。

### 6.2 内置清单

| 客户端 | 仓库 | 安卓 | Windows | Mac |
| --- | --- | --- | --- | --- |
| FlClash | `concord-net/FlClash` | ✅ | ✅ | ✅ |
| Clash Meta for Android | `MetaCubeX/ClashMetaForAndroid` | ✅ | | |
| Clash Verge Rev | `clash-verge-rev/clash-verge-rev` | | ✅ | ✅ |
| Clash Party（原 Mihomo Party） | `mihomo-party-org/clash-party` | | ✅ | ✅ |
| ClashX Meta | `MetaCubeX/ClashX.Meta` | | | ✅ |
| v2rayNG | `2dust/v2rayNG` | ✅ | | |
| v2rayN | `2dust/v2rayN` | | ✅ | ✅ |
| Hiddify | `hiddify/hiddify-app` | ✅ | ✅ | ✅ |
| sing-box（SFA / SFW / SFM） | `SagerNet/sing-box` | ✅ | ✅ | ✅ |
| NekoBox | `MatsuriDayo/NekoBoxForAndroid` | ✅ | | |

Mac 另提供 [Surge Mac 官网下载](https://dl.nssurge.com/mac/v6/Surge-latest.zip)。该 ZIP 由浏览器从官网获取，不经过 GitHub 中转和本机缓存。

- 客户端清单位于 `Resources/catalog/catalog.json`。增删客户端时同步更新 `Resources/icons` 中对应的图标和[图标来源](docs/client-icons/README.md)。
- GitHub 客户端记录仓库和匹配规则，按正式版匹配文件。官网直连项目记录在 `directDownloads` 中，按平台显示，不依赖 GitHub 查询。

iPhone 页面提供 App Store 链接，不中转安装包。[Surge](https://apps.apple.com/us/app/surge-6/id1442620678) 直接打开美区商店，其他客户端使用通用链接。可用性和价格以账户所在地区的商店为准。

### 6.3 中转流程

```
设备点下载 → GET /dl/<token>/<客户端>/<文件名>
  → 文件已缓存且校验通过：直接从本机发送（支持断点续传）
  → 未缓存：Mac 经代理请求 GitHub → 跟随跳转到实际下载地址
            → 边收边转发给设备，同时写入缓存
            → 下载完成后与 GitHub 提供的 SHA-256 比对，一致才保留
```

- **版本信息**：经代理调用 GitHub API `releases/latest`，结果缓存 1 小时。点击「刷新版本」会跳过缓存并重新查询。不带 token 时 GitHub 每小时限 60 次，有缓存就够用；也可以设置环境变量 `GITHUB_TOKEN` 提高上限。
- **出站走代理**：请求显式走第 7 节探测到的 HTTP 代理端口。本机开着 Surge 增强模式时，不设代理其实也能出去，但显式指定更稳。
- **转发**：设置正确的 `Content-Type`（apk 用 `application/vnd.android.package-archive`，手机才会提示安装）、`Content-Length`、`Content-Disposition`（保留原文件名）。
- **断点续传**：未缓存时把 `Range` 请求头转给上游；已缓存时由本机处理 `Range`。
- **缓存**：放在 `~/Library/Caches/proxy-beam/downloads/<owner>_<repo>/<版本>/`，第二台设备再下就是局域网速度。总大小上限默认 2 GB，超出后删掉最久没用的文件，主窗口可以一键清空。这些安装包大多在 30–250 MB 之间。
- **预下载**：主窗口可以提前勾选几个客户端先拉到缓存，适合事先知道要给谁装的情况。
- 同一个文件同时被两台设备请求、缓存还没完成时，第二个请求也直接从上游转发，不做共享等待，先保证实现简单。

### 6.4 选哪个安装包

| 平台 | 默认 | 说明 |
| --- | --- | --- |
| 安卓 | `arm64-v8a` | 浏览器 UA 不带 CPU 架构，绝大多数手机是 arm64；`universal` 和其他架构放在「其他版本」里 |
| Windows | x64 安装版（`setup.exe`） | ARM 设备的 UA 也常显示 x64，所以 arm64 版和便携版放在「其他版本」里 |
| Mac | Apple Silicon（arm64） | UA 区分不出芯片，Intel 版放在「其他版本」里 |

GitHub 默认安装包显示版本号、大小和文件名。上游提供 SHA-256 时，页面显示摘要，缓存时核对完整值。

### 6.5 安装提示（显示在下载按钮下方）

- 安卓：浏览器下载完会提示「允许安装未知应用」，按提示允许一次即可。
- Windows 默认推荐 x64 安装包，可展开其他版本。
- Mac 优先推荐 Apple 芯片版本，Intel 用户可以查找 Intel、x64 或通用版。

### 6.6 边界

- **只转发清单里的文件**：下载接口只接受「客户端 + 文件名」，并且必须在最新 release 的文件列表里，不接受任意网址，避免懒喵 LANMeow 变成局域网里的开放代理。
- 原样转发官方文件，不修改、不重新打包，页面上注明来源。
- 第 9 节的闲置自动停止会把正在进行的下载算作活动，下载中途不会停服。

## 7. 代理探测（M1 已实现，见 `Core/Sources/ProxyBeamCore/Detect/`）

1. **列监听端口**：以 `lsof +c 0 -nP -iTCP -sTCP:LISTEN -F pctn` 为主，能拿到完整进程名，但只看得到当前用户的进程。
   - `netstat -anv -p tcp` 能看到所有用户的进程，但实测从自己编译的程序里调用时，macOS 27 会让它**静默输出空内容**（退出码仍为 0）。在终端里直接运行是正常的。所以 netstat 只作补充，拿得到就合并。
   - 两者都看不到的代理（例如以 root 运行的代理内核），用常见端口兜底探测：1080、1086、1087、2080、6152、6153、7890–7893、7897–7899、8888、9050、10808、10809、20170–20172。兜底探到的代理，再从局域网地址连一次，能连上就算已对外开放。
2. **选候选端口**：
   - 监听在 `*` / `0.0.0.0` / 某个局域网 IP 上的端口全部探测。
   - 只监听 `127.0.0.1` 的端口，只有属于已知代理工具、并且这个进程没有任何对外端口时才探测。
   - **不要探测已有对外端口的进程的回环端口**：实测往 Surge 的内部端口（控制接口等）发探测数据后，Surge 会在一段时间内重置来自本机的所有新连接，包括 6152 和 6153，导致探测时好时坏。
3. **协议探测**（每个端口单独连接，握手超时 1.2 秒）：
   - SOCKS5：发送 `05 01 00`，回 `05 00` 为 SOCKS5，回 `05 FF` 为需要认证。
   - HTTP：发送 `CONNECT cp.cloudflare.com:443`，回 `200` 为 HTTP 代理，回 `407` 为需要认证。
   - 两种都通过的是混合端口（如 Clash 的 7890）。
4. **出口测试**：经这个代理请求 `http://cp.cloudflare.com/generate_204`，拿到 204 算正常，并记录延迟。SOCKS5 由代理解析域名。
5. **工具识别**（只用来显示名称和给提示）：Surge、ClashX / ClashX Meta、Clash Verge、Clash Party、FlClash、mihomo、sing-box、V2rayU、v2rayN、Xray、V2Ray、Stash、Hiddify、Shadowrocket、Quantumult X。
6. 代理**只监听 `127.0.0.1`** 时，提示它还没对局域网开放，并给出开启方法（例如 Surge 的配置项 `allow-wifi-access = true`）。
7. 本机实测：一次完整探测约 2.5 秒，大部分时间花在等待那些不回应的非代理端口超时上。

调试命令（在 `Core/` 目录下）：

```bash
swift run pbeam-detect              # 中文结果
swift run pbeam-detect --json       # JSON
swift run pbeam-detect --listeners  # 只列监听端口
PBEAM_DEBUG=1 swift run pbeam-detect  # 打印每一步探测的报错
swift run pbeam-serve               # 探测后启动服务并打印各平台命令（--port、--token、--mode pac、--host）
```

## 8. 本机地址选择

- 列出所有 IPv4 网卡，默认选 `en*` 上的私有地址（`192.168/16`、`10/8`、`172.16/12`）。
- 排除 `198.18.0.0/15`（Surge / Clash 的虚拟网卡）和回环地址。
- Tailscale 地址（`100.64.0.0/10`）可以手动选，适合不在同一局域网、但都装了 Tailscale 的设备。
- 主窗口可以切换地址，二维码和命令会跟着更新。

## 9. 安全

- 普通分享链接每次启动都会更新。PAC 令牌跨启动保留，节点令牌在每次开启节点共享时更新。除健康检查外，各接口均校验相应令牌。设置都在 App 窗口里完成，HTTP 服务不提供任何管理接口。
- Wi-Fi 密码只保存在内存里，只会出现在 `.mobileconfig` 中，不落盘、不打日志。
- 默认闲置 30 分钟后停止共享服务，可在设置中调整。PAC 模式、进行中的下载与节点共享期间不会自动停服。
- 下载中转只转发清单内的官方文件，不接受任意网址（见 6.6）。
- 提醒用户：代理一旦对局域网开放，同网段任何人都能使用，这是代理工具本身的设置，懒喵 LANMeow 不会改变它。

## 10. 技术选型（已定：原生 SwiftUI）

为了做到 macOS 27 的标准界面和真正的 Liquid Glass，Mac 端做成**原生 App**（2026-11-26 已确认）：

- **Swift 6 + SwiftUI**，最低系统 macOS 27。本机已装 Xcode 27.2 / Swift 6.4。
- **HTTP 服务**：用 Hummingbird 2（基于 SwiftNIO，支持流式响应和 Range）。
- **二维码**：Core Image 的 `CIQRCodeGenerator`，不需要第三方库。
- **下载中转**：AsyncHTTPClient（和 Hummingbird 同属 SwiftNIO，响应体可以直接按 ByteBuffer 流式转发），出站代理设为本机探测到的 HTTP 端口，没有 HTTP 时用 SOCKS5。
- **代理探测**：调用 `/usr/sbin/lsof`，协议探测用 `Network.framework`。
- **签名与分发**：通过 GitHub Releases 分发，使用本地签名，未公证。应用不开 App Sandbox。
- **系统权限**：
  - 要在 `Info.plist` 里写 `NSLocalNetworkUsageDescription`，第一次运行时系统会弹「本地网络」授权。
  - 第一次监听端口时，防火墙可能询问是否允许传入连接。
- **页面部分**：落地页、PowerShell 和 Shell 脚本、描述文件模板作为资源文件打进 App，页面用纯 HTML/CSS/JS。

没选 Node + TS 加网页控制页的原因：网页里只能模仿玻璃效果，不会跟随系统的透明度滑块和无障碍设置，达不到“macOS 27 标准”。

目录草案（`Core/` 已建好）：

```
Core/               Swift Package：ProxyBeamCore 库 + pbeam-detect 调试命令行 + 单元测试
App/                SwiftUI App（Swift Package 可执行目标），通过本地路径依赖 Core；`scripts/build-app.sh` 组装成 .app
  App/              ProxyBeamApp.swift（MenuBarExtra + 主窗口 + Settings）、各页面视图
  Resources/
    catalog.json
    web/            landing.html、landing.css、landing.js
    scripts/        win.ps1、win-off.ps1、mac.sh、mac-off.sh（模板）
```

`Core/Sources/ProxyBeamCore/` 下按模块分目录：`Detect/`（已完成）、`Server/`、`Render/`、`Downloads/`（后续里程碑）。

## 11. 界面设计规范（macOS 27 / Liquid Glass）

依据：macOS 27 Golden Gate（2026-09 正式版）在 macOS 26 Liquid Glass 的基础上做了以下调整：

- 系统设置里新增透明度滑块，可以从“几乎全透明”调到“完全着色”。
- 默认透明度降低，对复杂背景的模糊更强；玻璃边缘更暗、高光更亮。
- 窗口阴影加强，当前窗口更容易认出来。
- 窗口圆角全系统统一。
- 侧边栏改为贴边（edge-to-edge），顶部使用统一工具栏。
- 菜单项旁边的图标大幅减少。
- 红绿灯按钮也改成了玻璃材质。

懒喵 LANMeow 的界面全部按这些规则来做。

### 11.1 总原则

1. **只用系统组件和系统材质**：玻璃效果用 SwiftUI 的 `glassEffect` / `.buttonStyle(.glass)` / `.glassProminent` 和系统工具栏、侧边栏，**不自己画模糊和高光**。这样用户调透明度滑块、打开「降低透明度」「增强对比度」「减弱动态效果」时，界面会自动跟着变。
2. **玻璃只用在导航层**：按 HIG 的要求，Liquid Glass 只用于浮在内容之上的工具栏、侧边栏、按钮和弹出层，**二维码、命令、表格这类内容区不用玻璃**，用普通背景，保证二维码对比度和文字清晰。不在玻璃上再叠一层玻璃。
3. **圆角不写死**：使用系统容器和同心圆角（`ContainerRelativeShape` 及系统提供的同心形状），跟着系统统一的窗口圆角走。
4. **少即是多**：菜单项不加图标（遵循 macOS 27 的改动），图标只出现在侧边栏和工具栏，统一使用 SF Symbols。
5. 浅色、深色、着色三种外观都要逐一检查。

### 11.2 菜单栏图标（常驻）

- 平时常驻在菜单栏，用一个 SF Symbol 表示状态：服务运行中、已停止、没探测到可用代理（带警告标记）三种。
- 点开后是 `MenuBarExtra` 的窗口样式弹层（系统自带玻璃），内容从上到下：
  - 当前代理（如「Surge · HTTP 6152 / SOCKS5 6153 · 延迟 48 ms」）
  - 二维码（放在不透明的白色底上）
  - 「复制 Windows 命令」「复制 Mac 命令」两个按钮
  - 「打开懒喵 LANMeow」「停止服务」
- 弹层宽度固定，大约 320 pt，不需要滚动。

### 11.3 主窗口

```
窗口
├─ 统一工具栏：服务开关 ｜ 本机地址选择（192.168.50.100 ▾）｜ 刷新探测
├─ 侧边栏（贴边）
│   ├─ 概览        大二维码 + 落地页网址 + 当前代理状态
│   ├─ 代理        探测结果表格：进程、端口、协议、监听地址、延迟
│   ├─ iPhone      Wi-Fi 名称和密码、描述文件安装说明
│   ├─ 安卓        照着填的参数、Clash 导入说明
│   ├─ 电脑        Windows / Mac 配置命令和取消命令（等宽字体）
│   └─ 客户端下载   清单、版本、缓存状态、预下载
└─ 内容区：显示侧边栏当前选中项的内容
```

（侧边栏每项前配一个 SF Symbol，具体用哪个开发时再定。）

- `NavigationSplitView`，侧边栏贴边，跟随 macOS 27 的默认样式。
- 工具栏按钮放在 `GlassEffectContainer` 里。服务启动或停止时，按钮之间用 `glassEffectID` 做形变过渡；打开「减弱动态效果」时自动关闭这个动画。
- 设置窗口用标准 `Settings` 场景（⌘,），里面放这几项：服务端口、闲置自动停止时间、缓存上限、开机启动、默认代理方式（手动 / PAC）。
- 窗口最小尺寸约 760×520 pt。

### 11.4 文字、颜色与控件

- **字体**：系统字体 SF Pro，统一用系统文字样式（`.largeTitle`、`.headline`、`.body`、`.caption`），支持动态字号。IP、端口、命令、SHA-256 用 SF Mono（`.monospaced()`），并允许选中文字。
- **颜色**：跟随系统强调色，只用语义色（`.primary`、`.secondary`、`.tint`），不写死色值。状态色：可用用 `.green`，不可用用 `.red`，提示用 `.orange`，并且都配图标或文字，不只靠颜色区分。
- **控件**：Windows 和 Mac 的复制命令按钮并列，均用 `.glass`；开关、选择器、文本框全部用系统原生控件。
- **反馈**：复制成功后，在按钮上短暂显示「已复制」并换成对勾图标，不弹窗。

### 11.5 手机和浏览器上的落地页

落地页在 iPhone Safari、安卓 Chrome 和 Windows 浏览器里打开，只能用网页实现，因此**按 iOS 27 的视觉风格做网页版近似**，不追求跟原生完全一样：

- 窗口宽度达到 900 px 时使用双栏，左栏为配置步骤，右栏为客户端，内容最大宽度 1152 px。更窄的屏幕改为单栏。
- 玻璃只用在顶部标题栏和底部操作按钮：`backdrop-filter: blur() saturate()`，加一圈内阴影模拟边缘高光。内容卡片用不透明背景。
- 安卓 Chrome 支持 SVG 滤镜时，再加折射效果作为增强；iOS Safari 不支持这一点，保持只有模糊即可。
- 适配无障碍和外观设置：
  - `prefers-reduced-transparency`：改成不透明背景
  - `prefers-contrast: more`：加粗边框
  - `prefers-reduced-motion`：关闭动画
  - `prefers-color-scheme`：跟随浅色 / 深色
- 页面不依赖前端框架、网络字体或远程图片。客户端图标从应用资源中读取，以 Base64 嵌入页面，同一图标在多个平台间复用。

### 11.6 应用图标

应用图标采用蓝色渐变背景，闭眼趴着的白猫叼着一根橙色网线。菜单栏继续用 SF Symbols 表示运行和共享状态。素材及构建说明见[应用图标说明](docs/icon-request.md)。

## 12. 开发顺序

1. ✅ **M1 探测**：`Core` 包加一个调试用命令行，列出可用代理、协议和连通性（在本机应能识别出 Surge 6152/6153）。
2. ✅ **M2 电脑端**：HTTP 服务、token 校验、Mac / Windows 配置与取消脚本、PAC。
3. ✅ **M3 iPhone**：生成描述文件（⚠️ 还要真机验证安装、生效、删除三个环节）。
4. ✅ **M4 安卓**：落地页的照着填和 Clash 导入（⚠️ 还要真机验证）。
5. ✅ **M5 原生界面**：菜单栏弹层、主窗口、设置窗口，按第 11 节的规范做，并逐一检查浅色/深色/着色外观和透明度滑块的不同档位。
6. ✅ **M6 客户端下载中转**：清单、取版本、转发与缓存、SHA-256 校验、预下载。这部分不依赖 M3、M4，可以提前做，也可以和它们并行。
7. ✅ **M7 节点转换**（第 14 节）：Surge 节点解析 → mihomo / sing-box / Shadowrocket / 分享链接，`pbeam-convert` 命令行，App「节点转换」页和共享开关。不依赖 M3–M6。

以后可以做的：在 Windows 上运行懒喵 LANMeow、iOS 的 Shadowrocket / Surge 导入。

## 13. 已确认的决定（2026-11-26）

1. ✅ 已定：Mac 端做成原生 SwiftUI App。
2. ✅ 已定：默认用手动代理，只开放 SOCKS5 时自动改用 PAC。
3. ✅ 已定：最低系统 macOS 27。
4. ✅ 已定：终端环境变量只打印，不自动写入。
5. ✅ 已定：第 6.2 节的客户端全部列出，每个平台 FlClash 排第一。
6. ✅ 已定：下载缓存默认开启，上限 2 GB。

## 14. 节点转换（M7 已实现）

把 Surge 或 Clash / mihomo 配置里的**代理节点**，加上懒喵 LANMeow 探测到的 Mac 局域网代理，在本机转换成其他客户端能用的格式。**只转节点**，不转策略组和规则（2026-11-26 已定；Clash 输入 2026-11-27 加上）。转换全部在本机完成，不经过任何在线转换服务。

### 14.1 输入

- **Surge 配置**：从 `com.nssurge.surge-mac` 的 `ConfigDirectoryPath` 找到配置目录，列出里面的 `.conf` 让用户选，也可以手动选文件。
  - 读 `[Proxy]` 段；`#!include` 引入的文件和同目录的 `.list` 节点文件（如 `Proxies.list`）可以勾选一起读。
  - `wireguard` 节点按 `section-name` 去读对应的 `[WireGuard xxx]` 段。
- **Clash / mihomo 配置**（`.yaml`）：自动查找本机各 Clash 客户端的配置目录，只列出有节点的文件，按软件分组显示；也可以手动选文件。
  - FlClash：`~/Library/Application Support/com.follow.clash/profiles/`，配置名称从同目录上一级的 `database.sqlite`（profiles 表的 id、label）只读取出。
  - Clash Party：`~/Library/Application Support/mihomo-party/profiles/`，名称来自 `profile.yaml`。
  - Clash Verge Rev：`~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/profiles/`，名称来自 `profiles.yaml`（默认目录，待实测）。
  - ClashX / ClashX Meta / mihomo 命令行：`~/.config/clash`、`~/.config/clash.meta`、`~/.config/mihomo`。
  - 读 `proxies` 列表；`proxy-providers` 只读已经缓存在本机的文件（`path`），没下载过的给出提示，**不联网**。
  - YAML 用自带的小解析器（`YAMLReader.swift`），不加第三方依赖：块格式、流格式（含 JSON）、引号、`|` / `>`、锚点和 `<<` 合并都支持。
  - Clash 节点没有 Surge 原文，Shadowrocket 要用的 Surge 写法由 `SurgeLineWriter` 生成（wireguard 连段一起），测试里会用 Surge 解析器读回来对照。
- **Mac 局域网代理**：第 7 节探测到的 HTTP / SOCKS5 端口，作为一个名为「Mac · Surge」的节点，可勾选是否加入。
- 主窗口列出解析出的全部节点，每个可以单独勾选。

### 14.2 输出格式

| 格式 | 文件 | 给谁用 |
| --- | --- | --- |
| mihomo 完整配置 | `nodes.yaml` | FlClash、Clash Verge Rev、Clash Party、ClashX Meta、Clash Meta for Android、Stash |
| mihomo 节点文件 | `nodes-provider.yaml` | 只有 `proxies:`，给已有配置当 `proxy-providers` 引用 |
| sing-box 配置 | `nodes.json` | sing-box（SFA / SFW / SFM）、Hiddify |
| Shadowrocket 配置 | `nodes-shadowrocket.conf` | Shadowrocket（沿用 Surge 的 `[Proxy]` 写法，snell 也能保留） |
| 分享链接 / 订阅 | `nodes.txt`、`nodes-base64.txt` | v2rayN、v2rayNG、NekoBox 等；每行一个 `vless://`、`trojan://` 链接，另给 Base64 订阅 |

“只转节点”的格式也要能直接导入，所以 mihomo 和 sing-box 的完整配置里只加一层最小外壳：一个包含全部节点的手动选择组、局域网地址直连、其余全部走这个组。没有分流规则。

### 14.3 节点类型对照

| Surge 类型 | mihomo | sing-box | Shadowrocket | 分享链接 |
| --- | --- | --- | --- | --- |
| vless（含 reality、flow） | ✅ | ✅ | ✅ | ✅ `vless://` |
| vless + mlkem768 加密 | ✅ 需较新内核 | ❌ | ⚠️ 未确认 | ✅ `encryption=` |
| trojan（含 ws） | ✅ | ✅ | ✅ | ✅ `trojan://` |
| vmess（含 ws、tls） | ✅ | ✅ | ✅ | ✅ `vmess://` |
| custom（旧版 ss，含 obfs） | ✅ ss + obfs 插件 | ✅ ss + obfs-local | ✅ | ✅ `ss://` |
| snell | ⚠️ 只支持 v1–v3 | ❌ | ✅ | ❌ |
| wireguard | ✅ | ✅（endpoint） | ✅ | ✅ `wireguard://`（v2rayN） |
| ssh | ⚠️ 见下 | ⚠️ 见下 | ❌ | ❌ |
| http / socks5（含 Mac 局域网代理） | ✅ | ✅（socks5-tls ❌） | ✅ | ✅ `socks://` / `http://`（socks5-tls ❌） |
| hysteria2 / tuic v5 / anytls | ✅ | ✅ | ✅ | ✅ |
| tailscale、direct | 跳过 | 跳过 | 跳过 | 跳过 |

- 不支持的节点**跳过并列出原因**，不硬转成一个连不上的节点。每次转换都显示一份报告：转了几个、跳过几个、为什么。
- `tfo` 转成 mihomo 的 `tfo`、sing-box 的 `tcp_fast_open`；`reuse` 等目标不支持的参数直接去掉，在报告里注明。
- ⚠️ snell：mihomo 只支持 v1–v3，节点写的是 v4 以上就跳过。Shadowrocket 对 v5 以上的支持未确认，报告里会提示。
- ⚠️ vless 加密（Xray 的 `mlkem768x25519plus`）：mihomo 2025 年 9 月以后的内核才支持；sing-box 不支持，跳过。
- Shadowrocket 的节点行直接沿用 Surge 原文（参数一个不丢），wireguard 节点连同 `[WireGuard xxx]` 段一起带上。
- ⚠️ ssh：Surge 的 `private-key` 填的是密钥名称，密钥本身存在 Surge 里，配置文件里读不到。转换时让用户选一个本机私钥文件，选了才转，否则跳过。
- 节点名里的 emoji、国旗原样保留；重名时自动加序号。
- Clash 输入另外跳过的：ssr、hysteria v1、TUIC v4、grpc / h2 / http 等 tcp、ws 以外的传输、v2ray-plugin / shadow-tls 等 obfs 以外的 ss 插件、带 salamander 混淆的 hysteria2。`alterId` 不为 0、`dialer-proxy`（链式代理）等去掉后在报告里注明。
- Clash 的 ssh 节点：`private-key` 写的是私钥内容就直接用；写的是路径且能读到就读进内存；都不行时和 Surge 一样让用户选私钥文件。
- 报告只写节点名称和原因，不写任何地址、密码或密钥。
- sing-box 配置用 1.12 起的写法（新 DNS 服务器格式、wireguard 用 endpoint），fake-ip + TUN；旧版 sing-box 和基于旧内核的 Hiddify 可能不认，Hiddify 建议用订阅。
- ⚠️ 本机没装 mihomo 和 sing-box 命令行，生成的配置还没用它们校验过（测试里装了就会自动跑 `mihomo -t` / `sing-box check`），也还没在各客户端里实际导入过。

### 14.4 怎么拿到转换结果

1. **存成文件**：主窗口「导出」，选格式后存到本机。纯本地操作，不受下面的共享开关影响。
2. **命令行**：`pbeam-convert <配置文件（.conf / .yaml）> --to mihomo|mihomo-provider|sing-box|shadowrocket|uri|uri-base64 [--include <list 文件>] [--lan] [-o <输出文件>]`，结果输出到终端或文件，同样不开任何端口。
3. **共享给局域网设备**：见 14.5，打开开关后才能通过网址读取。

### 14.5 节点共享开关

节点里有服务器地址和密码，比 Mac 局域网代理敏感得多，所以单独控制：

- **默认关闭**，每次启动 App 都是关闭状态，不记住上次的选择。
- **关闭时读不到**：`/n/...` 一律返回 404，跟 token 错误时一样，不透露节点功能是否存在。
- **单独的 token**：节点链接不用落地页的 token，而是每次打开开关时重新生成一个；关掉再打开，旧链接全部作废。拿到落地页二维码的人看不到、也猜不到节点链接。
- **落地页里没有节点入口**，节点链接和二维码只在 Mac 的主窗口里显示。
- **自动关闭**：打开后 10 分钟自动关闭（可改为 5 / 30 分钟或「不自动关闭」）；另有「被读取一次后就关闭」的选项。
- **读取记录**：保留本次共享的读取时间、来源 IP 和格式，关闭后仍可查看，下一次开启时清空。
- 共享范围以开启时的勾选为准。自动生成的 Mac 节点跟随当前本机地址与代理端口。其他节点保持开启时的快照。

路由：

```
/n/<节点 token>/nodes.yaml              mihomo 完整配置（带 profile-title 头）
/n/<节点 token>/nodes-provider.yaml     mihomo 节点文件
/n/<节点 token>/nodes.json              sing-box 配置
/n/<节点 token>/nodes-shadowrocket.conf Shadowrocket
/n/<节点 token>/sub                     Base64 订阅
```

主窗口按客户端给出导入方式：Clash 类 `clash://install-config?url=...`、Stash `stash://install-config?url=...`、sing-box `sing-box://import-remote-profile?url=...`、Shadowrocket 直接扫订阅网址的二维码，v2rayN / v2rayNG 填订阅网址。

### 14.6 代码结构

```
Core/Sources/ProxyBeamCore/Nodes/
  NodeProfile.swift      解析结果、按扩展名选解析器、汇总本机所有配置文件
  SurgeProfile.swift     读 Surge 配置：分段、[Proxy] 行、引号、#!include、[WireGuard] 段
  ClashProfile.swift     读 Clash / mihomo 配置：proxies、本地 proxy-providers、各客户端配置目录；SurgeLineWriter
  YAMLReader.swift       YAML 子集解析器
  ProxyNode.swift        统一的节点模型（类型 + 地址 + 认证 + 传输 + TLS / reality）
  Exporters/             MihomoExporter、SingBoxExporter、ShadowrocketExporter、URIExporter
  ConversionReport.swift 转换报告
Core/Sources/ProxyBeamCore/Server/NodeShare.swift  共享开关、节点 token、自动关闭、读取记录
Core/Sources/pbeam-convert/main.swift
App/Sources/ProxyBeam/Views/NodesView.swift        「节点」页
```

测试（`NodeConversionTests`、`ClashProfileTests`）用虚构的 Surge 配置（`Fixtures/sample-surge.conf` + `sample.list`）和 Clash 配置（`Fixtures/sample-clash.yaml` + `clash-providers/`），不含真实节点，覆盖上表每种类型；导出结果再用 `mihomo -t` 和 `sing-box check` 校验（本机装了才跑，没装就跳过）。共享开关测试：关闭时 404、落地页 token 读不到、换 token 后旧链接 404、读取一次后关闭、超时自动关闭、落地页里没有 `/n/` 链接。

实现补充：

- 节点 token 16 位，比落地页的长；请求上下文 `ShareRequestContext` 记下对方 IP 用于读取记录。
- 懒喵 LANMeow 服务停止时自动关闭节点共享；共享期间不触发闲置自动停止。
- App 只在偏好设置里记住选了哪个配置文件和格式，节点内容、私钥只在内存里。导出文件权限 600。

## 15. 实现情况（2026-11-26，M3–M6）

### 15.1 怎么运行

```bash
scripts/build-app.sh --open    # 编译 Release，生成 build/懒喵 LANMeow.app 并打开
```

- App 包：`App/`（SwiftPM 可执行目标，没有用 Xcode 工程）。脚本把可执行文件、`Info.plist`、Core 资源包与 Sparkle 框架组装成 `.app`，再做 ad-hoc 签名。
- 不上架、不开沙盒。第一次运行时，系统可能询问「本地网络」权限，防火墙开着时也会询问是否允许传入连接。
- 调试命令行仍然可用：`cd Core && swift run pbeam-serve --ssid <Wi-Fi> --wifi-password <密码>`。

#### 发布可自动更新的版本

从 v0.2.0 起，应用菜单、菜单栏弹窗和设置共用一个 [Sparkle](https://sparkle-project.org/documentation/) 更新器。默认每天检查，用户可选择退出时安装。版本清单来自 GitHub 最新正式版的 `appcast.xml`，清单内的 ZIP 链接固定到该版本的标签。

1. 在 `App/Support/Info.plist` 更新 `CFBundleShortVersionString` 并递增 `CFBundleVersion`。后者是 Sparkle 比较新旧的构建号。
2. 运行 `scripts/package-update.sh`。脚本从本机钥匙串使用与 Bundle ID 同名的 Sparkle 密钥，核对内置公钥、解压后的应用签名、清单和更新包签名。首次使用时 macOS 可能要求允许签名工具访问钥匙串。构建普通应用无需私钥。
3. 将 `build/releases/v<版本号>/` 里本次生成的 ZIP、对应的 `.sha256` 和 `appcast.xml` 一起上传至同名的 GitHub Release，确认附件齐全后再发布为最新正式版。签名后不要重新压缩 ZIP 或编辑清单。

请单独保管更新签名密钥的离线备份，切勿把私钥放进仓库或上传为发布附件。启用签名清单后，直接换掉公钥会导致已安装版本无法验证新版本。

### 15.2 各部分

- **iPhone（M3）**：`Render/MobileConfig.swift`。`com.apple.wifi.managed` 描述文件，手动模式写 `ProxyServer` / `ProxyServerPort`，PAC 模式写 `ProxyPACURL` 并允许 PAC 取不到时直连。标识和 UUID 由 SSID 推导，同一个 Wi-Fi 重装会替换旧描述文件。页面每 15 秒检查一次配置版本，切回前台时也会检查。配置版本过期或没填 Wi-Fi 时，描述文件接口返回 409，落地页改为提示去 Mac 上填写，并给出不装描述文件的手动设置步骤。
  - macOS 27 读当前 SSID 会得到 `<redacted>`，所以 App 列出这台 Mac 保存过的 Wi-Fi 供选择（`networksetup -listpreferredwirelessnetworks`），密码可以手填或「从钥匙串读取」（会弹系统授权框）。
- **安卓（M4）**：`Render/Clash.swift`。配置里只有一个节点（优先 SOCKS5，支持 UDP），局域网和 CGNAT 地址直连，其余走 Mac。导入链接 `clash://install-config?url=...`。落地页另有 6 个品牌的 Wi-Fi 代理设置路径。
- **客户端下载（M6）**：`Downloads/`。清单在 `Resources/catalog/catalog.json`；10 个客户端的默认安装包规则都对照 GitHub 最新版核对过（每个平台都恰好匹配一个文件）。实测 NekoBox（14.5 MB）：经 Surge 首次下载约 3.5 秒，第二次从缓存 15 毫秒，SHA-256 与 GitHub 一致，Range 请求返回 206 且内容正确；不在清单里的文件和错误 token 都返回 404。
  - 未缓存时的 Range 请求直接转发给 GitHub，不写缓存。同一个文件正在写缓存时，第二个请求只转发不写。
  - iPhone 只列 App Store 链接：Shadowrocket、Surge、Stash、Quantumult X、Loon（ID 已用 iTunes Lookup 核实）。
- **落地页**：`Resources/web/landing.html`，单文件、不依赖外网，数据以 JSON 嵌入（`<` 转义，防止跳出 `<script>`）。顶栏和设备切换用玻璃（`backdrop-filter`），内容卡片不透明；适配深色、`prefers-reduced-transparency`、`prefers-contrast: more`、`prefers-reduced-motion`。页面是局域网 http，`navigator.clipboard` 不可用，复制退回 `execCommand('copy')`。设计稿里提到的安卓 Chrome SVG 折射效果没有做。
- **原生 App（M5）**：`App/Sources/ProxyBeam/`。
  - 菜单栏弹层（`MenuBarExtra` 窗口样式）：当前代理和延迟、二维码、复制 Windows / Mac 命令（均为 `.glass`，放在 `GlassEffectContainer` 里）、打开主窗口、启停服务。
  - 主窗口：`NavigationSplitView`，侧边栏 概览 / 代理 / iPhone / 安卓 / 电脑 / 客户端下载；工具栏有服务开关、本机地址选择、刷新探测。内容区用系统 `Form`，二维码放在白底上。
  - 设置（⌘,）：端口、闲置自动停止（默认 30 分钟，下载进行中不算闲置）、默认代理方式、开机启动、下载缓存开关和上限。
  - 闲置自动停止的是 HTTP 服务，App 本身不退出。
- **测试**：`cd Core && swift test`。

### 15.3 还没验证 / 没做

- ⚠️ 没有在 iPhone、安卓、Windows 真机上试过；Mac 设置脚本只在假 `networksetup` 上跑过（见 5.3、5.4、5.1 的 ⚠️）。
- ⚠️ 原生界面只确认了能编译、能启动、服务正常、没有报错；运行环境没有屏幕录制权限，**没有截图核对过界面**，透明度滑块各档位和着色外观也没检查。
- 开机启动用 `SMAppService.mainApp`，ad-hoc 签名的 App 可能注册失败（会弹出错误提示）。
- 没做：Windows 离线版脚本、iOS 的 Shadowrocket / Surge 导入链接、App 内的下载进度条。

