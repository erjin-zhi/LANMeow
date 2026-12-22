# 客户端图标

懒喵使用各客户端在项目仓库、官网或 App Store 发布的图标，帮助用户识别下载项。图标和商标归相应权利人所有，公开分发前请核对各项目的使用条件。

[原始文件](originals)保留下载时的字节内容。[应用资源](../../Core/Sources/ProxyBeamCore/Resources/icons)保存 128 × 128 的 WebP 缩略图。Mac 客户端列表和设备配置页共用这套资源。表里的外部链接仅用于核对出处，构建和打开页面都无需从外网加载图标。

## 项目仓库

表中标识来自获取原图时 GitHub 返回的源码树。跨平台客户端使用同一张标识图，sing-box 取自官方 Android 图形客户端。

| 客户端 | 本地原图 | 上游仓库 | 源文件路径 | 源码树 |
| --- | --- | --- | --- | --- |
| FlClash | [原图](originals/flclash.png) | [concord-net/FlClash](https://github.com/concord-net/FlClash) | `assets/images/icon.png` | `d488ab617865` |
| Clash Meta for Android | [原图](originals/clash-meta-android.png) | [MetaCubeX/ClashMetaForAndroid](https://github.com/MetaCubeX/ClashMetaForAndroid) | `app/src/main/res/mipmap-xxxhdpi/ic_launcher.png` | `a4d06cee6b71` |
| Clash Verge Rev | [原图](originals/clash-verge-rev.png) | [clash-verge-rev/clash-verge-rev](https://github.com/clash-verge-rev/clash-verge-rev) | `src-tauri/icons/icon.png` | `9ad3c7c8e206` |
| Clash Party | [原图](originals/clash-party.png) | [mihomo-party-org/clash-party](https://github.com/mihomo-party-org/clash-party) | `build/icon.png` | `8f3165aa842b` |
| ClashX Meta | [原图](originals/clashx-meta.png) | [MetaCubeX/ClashX.Meta](https://github.com/MetaCubeX/ClashX.Meta) | `ClashX/Images.xcassets/AppIcon.appiconset/icon_512x512@2x.png` | `471b3e041536` |
| v2rayNG | [原图](originals/v2rayng.png) | [2dust/v2rayNG](https://github.com/2dust/v2rayNG) | `fastlane/metadata/android/en-US/images/icon.png` | `c149b06cdcc7` |
| v2rayN | [原图](originals/v2rayn.png) | [2dust/v2rayN](https://github.com/2dust/v2rayN) | `v2rayN/v2rayN.Desktop/v2rayN.png` | `c7d410653685` |
| Hiddify | [原图](originals/hiddify.png) | [hiddify/hiddify-app](https://github.com/hiddify/hiddify-app) | `android/app/src/main/ic_launcher-playstore.png` | `7e365e46e453` |
| sing-box | [原图](originals/sing-box.png) | [SagerNet/sing-box-for-android](https://github.com/SagerNet/sing-box-for-android) | `app/src/main/ic_launcher-playstore.png` | `30f14607bda9` |
| NekoBox | [原图](originals/nekobox.png) | [MatsuriDayo/NekoBoxForAndroid](https://github.com/MatsuriDayo/NekoBoxForAndroid) | `app/src/main/ic_launcher-playstore.png` | `5768494d8ae3` |

## 官网和商店

Surge Mac 使用官网产品图标。iPhone 图标使用 Apple 美区商店公开条目中的 `artworkUrl512` 对应文件。下表列出商店页方便核对，应用里的下载地区由客户端清单指定。

| 客户端 | 本地原图 | 来源 |
| --- | --- | --- |
| Surge Mac | [原图](originals/surge.png) | [Surge Networks](https://nssurge.com/) |
| Shadowrocket | [原图](originals/ios-932747118.jpg) | [Shadow Launch Technology Limited](https://apps.apple.com/us/app/shadowrocket/id932747118) |
| Surge | [原图](originals/ios-1442620678.jpg) | [Surge Networks Inc.](https://apps.apple.com/us/app/surge-6/id1442620678) |
| Stash | [原图](originals/ios-1596063349.jpg) | [STASH NETWORKS LIMITED](https://apps.apple.com/us/app/stash-rule-based-proxy/id1596063349) |
| Quantumult X | [原图](originals/ios-1443988620.jpg) | [Cross Utility Ltd](https://apps.apple.com/us/app/quantumult-x/id1443988620) |
| Loon | [原图](originals/ios-1373567447.jpg) | [Loon Lab Limited](https://apps.apple.com/us/app/loon/id1373567447) |

## 维护

[客户端清单](../../Core/Sources/ProxyBeamCore/Resources/catalog/catalog.json)中的 GitHub 和官网下载项使用各自的 `id` 作为文件名。iPhone 应用使用 `ios-商店数字ID`。更新原图后可在项目根目录使用 libwebp 的 `cwebp` 重新导出。常规构建直接使用仓库里的 WebP 文件。

```sh
for src in docs/client-icons/originals/*.png docs/client-icons/originals/*.jpg; do
  name=$(basename "${src%.*}")
  cwebp -quiet -resize 128 128 -lossless -m 6 "$src" -o "Core/Sources/ProxyBeamCore/Resources/icons/$name.webp"
done
swift test --package-path Core --filter landingEmbedsEveryBundledClientIcon
```
