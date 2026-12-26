<p align="center">
  <img src="App/Support/icon/LANMeow.png" width="88" alt="懒喵 LANMeow 应用图标">
</p>

<h1 align="center">懒喵 LANMeow</h1>

<p align="center">
  <strong>把 Mac 上的代理分享给手机和电脑</strong><br>
  手机扫码看步骤，电脑复制一行命令。
</p>

<p align="center">
  <strong><a href="https://github.com/erjin-zhi/LANMeow/releases/latest">下载懒喵 Mac 版</a></strong> · Apple Silicon · macOS 27 或更高版本
</p>

<p align="center">
  <a href="#快捷安装">快捷安装</a> · <a href="#手机扫码">手机扫码</a> · <a href="#电脑接入">电脑接入</a> · <a href="#客户端下载">代下载</a> · <a href="#节点分享">限时分享</a>
</p>

## 快捷安装

推荐使用 [Homebrew](https://github.com/erjin-zhi/homebrew-tap) 一键安装（会自动解除首次打开的系统隔离拦截）：

```bash
brew tap erjin-zhi/tap
brew trust erjin-zhi/tap # Homebrew 7+ 首次需要
brew install --cask lanmeow
```

也可以前往 [GitHub Releases](https://github.com/erjin-zhi/LANMeow/releases/latest) 手动下载 ZIP，解压后将「懒喵 LANMeow」拖入「应用程序」（手动下载因采用本地签名未经 Apple 公证，首次打开可能需在系统设置中放行）。

## 从 Mac 菜单栏开始

只需在提供代理的 Mac 上安装懒喵。让设备连到同一个可信局域网，在 Surge、Clash 等代理工具里开启「允许局域网连接」。

打开懒喵，它会自动找到可用的代理。以后点一下菜单栏图标，就能调出二维码和命令。

<p align="center">
  <img src="docs/screenshots/overview.png" width="820" alt="懒喵概览，左侧供手机扫码，右侧供电脑接入，可复制网址或 Windows、Mac 代理命令">
</p>

> 图中均为示例数据。接入时请用自己 Mac 上生成的二维码或命令。

<details>
<summary>懒喵怎么更新？</summary>

从 v0.2.0 起，懒喵默认每天在后台检查一次新版，发现更新后会提示你安装。点击菜单栏里的懒喵图标，选择「检查更新…」也能随时检查。

在「设置 → 软件更新」中可以关闭自动检查，或开启「自动下载并在退出时安装」。有设备正在下载文件或使用共享节点时，建议等它们用完再重启懒喵。

v0.1.0 用户需要先从[发布页](https://github.com/erjin-zhi/LANMeow/releases/latest)手动安装一次 v0.2.0 或更高版本。

</details>

## 手机扫码

用相机扫「概览」里的二维码，网页会根据手机显示对应步骤。想临时用一下，照着页面填写 Wi-Fi 代理即可。

- **iPhone 用户** 在 Mac 的「iPhone」页填好 Wi-Fi 信息，扫码安装描述文件。以后连上这个 Wi-Fi 就能用代理。
- **安卓用户** 按手机品牌展开设置步骤，复制主机名和端口。装了 FlClash 或 Clash Meta 的可以一键导入。

<p align="center">
  <img src="docs/screenshots/iphone.png" width="42%" alt="iPhone 扫码页，下载 Wi-Fi 代理描述文件并按四步提示安装">
  &nbsp;&nbsp;
  <img src="docs/screenshots/android.png" width="42%" alt="安卓扫码页，复制代理地址和端口，展开小米与 Redmi 的设置路径">
</p>

## 电脑接入

在「概览」右侧找到「电脑接入」。用另一台电脑的浏览器打开这里的网址，按网页提示设置。也可以直接复制对应的代理命令，在那台电脑的 PowerShell（Windows）或「终端」（Mac）中运行。

脚本会先备份原设置。用完再运行「取消代理」命令，优先从备份恢复。

![Mac 接入页，左边是设置和取消代理的命令，右边是 Surge、FlClash 等客户端的下载入口](docs/screenshots/mac.png)

<details>
<summary>查看 Windows 接入页</summary>

![Windows 接入页，提供 PowerShell 命令和 Windows 客户端下载](docs/screenshots/windows.png)

</details>

## 客户端下载

**新设备还连不上 GitHub？** 在接入页点「下载」，Mac 会从 GitHub 获取安装包，再通过局域网传给设备。也可以在 Mac 上点「预下载」，下次安装同一版本时直接用缓存。

[客户端图标](docs/client-icons/README.md)随应用打包。Surge 提供 [Mac 官网下载](https://dl.nssurge.com/mac/v6/Surge-latest.zip)和 [iPhone 美区 App Store](https://apps.apple.com/us/app/surge-6/id1442620678) 入口，这两处由设备直接访问。

## 节点分享

**只想分享几个节点？** 在「节点转换」里打开 Surge 或 Clash / mihomo 配置，勾选要分享的节点。懒喵在 Mac 本机完成转换，可导出 mihomo、sing-box、Shadowrocket 配置、分享链接或 Base64 订阅。

开启「共享节点给局域网设备」后，会生成**单独的二维码**。默认 10 分钟后关闭，也可以设为读取一次就关闭。普通接入页看不到这些节点。

## 用完怎么断开？

**停止懒喵的共享服务不会撤销其他设备的代理设置。**

| 设备 | 取消方式 |
| --- | --- |
| iPhone | 手动设置的，在当前 Wi-Fi 中关闭代理。装过描述文件的，到「设置 → 通用 → VPN 与设备管理」移除对应描述文件。 |
| 安卓 | 把当前 WLAN 的代理改为「无」，或在客户端中停用导入的配置。 |
| Windows / Mac | 在原电脑、原用户下运行「取消代理」命令。即使上游代理已退出，也能在懒喵的「电脑」页复制取消命令。若懒喵已停服，请先启动服务。 |

<details>
<summary>Mac 和懒喵需要一直开着吗？</summary>

通过 Mac 使用代理时，Mac 和原代理工具要保持可用。

- **手动代理** 配好后可以停止懒喵的共享服务。默认闲置 30 分钟自动停止，下载或共享节点时除外。
- **自动代理（PAC）** 需要懒喵持续提供配置文件，服务不会因闲置停止。只有 SOCKS5 端口时会自动使用 PAC。首次从旧版升级、本机 IP 或服务端口变化时，请更新设备上的 PAC 地址。代理不可用时，PAC 规则允许直连。

</details>

## 分享前请留意

- 局域网内的配置链接通过 HTTP 明文传输。不要公开二维码、链接或命令。运行命令前请核对地址，命令会从这台 Mac 下载并执行脚本。
- iPhone 描述文件包含填写的 Wi-Fi 密码。不想分享密码时，可以手动设置。
- 节点配置可能包含密码和 SSH 私钥。分享前请核对勾选项，关闭共享无法撤回已导入的内容。

<details>
<summary>从源码构建与测试</summary>

使用 Xcode 27 和 macOS 27 SDK，在仓库根目录运行以下命令。首次构建需要联网下载依赖。

```sh
scripts/build-app.sh --open
```

脚本会生成并打开 `build/懒喵 LANMeow.app`。省略 `--open` 可只打包，添加 `--debug` 可构建调试版。

```sh
swift test --package-path Core
swift test --package-path App
```

更多细节见 [设计与验证记录](DESIGN.md)。

</details>
