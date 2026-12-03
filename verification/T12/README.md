# T12 开发环境与正式客户端起步记录

日期：2026-12-03，第二十二轮。用户明确授权完成 T12 并开始正式客户端开发。

## T12 结果：完成

| 项目 | 已验证结果 |
| --- | --- |
| Xcode | 从 App Store 安装 27.2，`xcodebuild -version` 返回 27B52 |
| 首次启动 | 用户确认 Apple 许可后完成系统组件初始化；`xcodebuild -checkFirstLaunchStatus` 返回 0 |
| 开发工具目录 | `/Applications/Xcode.app/Contents/Developer` |
| 工具链 | Apple Swift 6.4.2；macOS SDK 27.2 |
| 平台 | macOS 内置 SDK；未下载 iOS/watchOS/tvOS/visionOS 模拟器 |
| 正式工程 | `client/DesktopPet.xcodeproj`；已在 Xcode 图形界面打开，目标为 DesktopPet / My Mac |
| 构建 | Debug 本机临时签名构建成功，`xcode-build.log` 末尾为 `BUILD SUCCEEDED` |
| 目录同步 | 复用当前项目工作区；构建时校验并复制 S01–S28 到应用资源包；未执行 Git 提交/远端推送 |

完整环境记录：[environment.json](environment.json)。

## 已完成的验证

- 28 条 MOV 的实际 SHA-256 同 manifest、用户 acceptance 和对应输入绑定一致，构建时全部检查。
- 6 项屏幕位置测试：屏幕边缘/Dock、负坐标副屏、移除显示器、暂时无显示器、超大画布、上下排列屏幕。
- 4 项素材测试：完整验收批次、拒绝已改视频、拒绝旧几何绑定、拒绝重复镜头。
- 使用 **Xcode Debug 产物**创建独立检查应用并由 macOS 原生启动，11 项运行检查通过：视频层就绪、完整待机重播、透明角部穿透、猫身 alpha 可命中、置顶切换、恢复桌面层级、暂停、隐藏时暂停、显示恢复、不获取键盘焦点、无播放器错误。
- [unit-tests.log](unit-tests.log) 和 [client-smoke.json](client-smoke.json) 保存实际结果。运行检查约 5.26 秒，完成 1 次整段待机重播。
- [smoke-provenance.json](smoke-provenance.json) 核对检查应用与 Xcode 产物的全部架构可执行代码段一致。检查应用使用单独标识重新临时签名，因此签名字节允许不同。

命令执行环境直接启动 AppKit 可执行文件曾在系统应用注册阶段退出；同一应用通过 macOS 原生启动后正常显示，最终运行检查采用原生启动。Xcode 命令行日志包含受限环境的缓存/模拟器服务诊断，以及未使用 AppIntents 的提取提示；macOS 目标仍完整编译、签名并构建成功。

## T13 当前范围

已实现透明非激活窗口、S03待机、桌面/置顶切换、显示/隐藏、暂停/继续、回到屏幕中央、拖拽位置保存、显示器变更后回收窗口、按视频alpha进行鼠标穿透。菜单栏使用爪印入口。

T13仍未勾选完成：实际鼠标拖拽、多桌面、全屏、显示器拔插及长时间资源占用尚未逐项真机验收。程序化位置测试不等于实测多显示器。单条视频采用整段重复，不声明无缝；当前拖拽仍显示待机。T14领养成长、T15状态机/自然衔接、T16养成与存档、T18状态卡片和自启未完成。没有添加手动切回幼年形象的入口，也没有注册开机启动。

原片、透明MOV和T11验收文件未在本轮修改。正式源码及构建入口见 [client/README.md](../../client/README.md)。
