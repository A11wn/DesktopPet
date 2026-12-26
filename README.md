# 雪糕 · DesktopPet

![幼年雪糕](handbook/booklet/img/kitten.webp)

一只会在 Mac 桌面上散步、跟着光标跑、钻窝睡觉的猫。打开猫包，第一次点击头部，就开始了从幼年到成年的陪伴。

**这是 v1.0 的公开示例。** 开箱、照顾、睡眠和成长可在本机使用。客户端与测试使用独立应用标识，示例域名以 `.invalid` 结尾。仓库不提供线上服务、自动配对码、发布凭据或安装包。

| 想做什么 | 从这里开始 |
| --- | --- |
| 了解功能、素材和后续规划 | [PROJECT.md](PROJECT.md) |
| 在 Mac 上试用 | 用 Xcode 打开 [DesktopPet.xcodeproj](client/DesktopPet.xcodeproj)，选 `DesktopPet` 和 `My Mac`。最低 macOS 13，首次构建需要下载 Sparkle。详见 [客户端指南](client/README.md) |
| 查看桌宠玩法 | 用浏览器打开 [养成小册子](handbook/booklet/index.html) |
| 在 Windows 或 Mac 预览相册和后台 | 按 [服务端说明](server/README.md) 安装依赖并运行 `python -m server.preview` |
| 调试设备与云存档 | [双站说明](website.md) 和 [同步接口](server/README.md#日常-api) |

客户端使用 Swift、AppKit 和 AVFoundation。服务端使用 Python、Flask 和 SQLite。桌宠内含 28 段 HEVC 透明动画，克隆时请保留素材目录和几何数据。
