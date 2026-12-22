# 懒喵 LANMeow 应用图标

<img src="../App/Support/icon/LANMeow.png" alt="蓝色渐变背景上，闭眼趴着的白猫叼着橙色网线" width="160">

应用图标和设备配置页共用这张图。白猫右耳有橙色斑块，前爪按住橙色网线，右下角露出透明的 RJ45 插头。图标内不加文字。菜单栏仍用 SF Symbols 区分服务和节点共享状态。

## 素材与构建

- [确认的 PNG 原图](../App/Support/icon/LANMeow.png)为 1254 × 1254 像素，保留完整构图和透明圆角。等比缩放时避免重复叠加圆角、底板或阴影。
- [应用图标源文件](../App/Support/AppIcon.icon)使用 1024 × 1024 像素的 [PNG 图层](../App/Support/AppIcon.icon/Assets/LANMeow.png)。`scripts/build-app.sh` 调用 `actool` 编译图标，生成 `Assets.car` 和 `AppIcon.icns`。无法使用 `actool` 时，脚本改用[备用图标](../App/Support/AppIcon.icns)。
- [设备配置页图标](../Core/Sources/ProxyBeamCore/Resources/web/lanmeow.png)以 data URI 形式嵌入 HTML，供页头和浏览器标签页使用，手机无需额外请求图片。

## 更新与检查

1. 更换原图时，一次预览一版。确认后同步更新应用图标源文件、备用图标和设备配置页图标。
2. 在 16、32、128 像素下检查猫脸轮廓、网线辨识度和边缘留白。分别查看浅色、深色、着色和透明外观。
3. 运行 `scripts/build-app.sh --open`，检查 `build/懒喵 LANMeow.app` 在 Finder 和 Dock 里的图标，以及扫码打开的设备配置页。
