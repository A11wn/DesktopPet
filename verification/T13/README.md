# T13 原生透明桌面窗口引擎

日期：2026-12-03（第二十三轮）。

T13 的窗口引擎已实现；用户已实际拖动并确认“能正常拖动并停住”。本轮只交付窗口层、鼠标交互和待机播放，不包含 T14 领养成长或 T15 拎起/摸头动画衔接。

## 交付行为

- AppKit 透明、无边框、无阴影的非激活面板，使用已验收 S03 HEVC Alpha 待机视频。
- 每次启动默认桌面层：桌面图标上方、普通软件窗口下方。不会成为键盘焦点。
- 菜单栏爪印和猫身右键菜单共用置顶/桌面、隐藏/显示、暂停/继续、位置复位、退出操作。置顶模式支持加入其他应用的全屏空间。
- 按实际解码 alpha 识别猫身，透明区域穿透；命中映射考虑等比缩放的留白。
- 拖拽保留抓取偏移，按鼠标所在显示器限制窗口范围；松手保存位置。切换空间、显示器变化、休眠或隐藏会结束遗留拖动。
- 拔除显示器后的坐标回收、负坐标副屏及上下排列屏幕有自动几何测试。
- 隐藏、系统休眠、屏幕休眠及用户会话离开会暂停。分别追踪休眠原因，避免某一唤醒通知提前恢复播放；用户手动暂停会保留。
- 鼠标不在窗口内时不复制视频帧作命中检测；隐藏或休眠时停止命中定时器。
- 正式应用按 bundle identifier 只保留最早启动的实例。测试包使用独立标识；自动运行检查窗口设为完全透明，避免再次显示第二只猫。

## 验证证据

| 检查 | 结果 / 证据 |
| --- | --- |
| Xcode Release 构建 | `xcode-build.log`，`BUILD SUCCEEDED` |
| 窗口几何及 alpha 映射 | 15 项通过，`unit-tests.log` |
| 素材防混版 | 4 项通过；28 条 MOV 的哈希、验收状态及几何绑定通过 |
| 原生运行回归 | 20 项通过，`client-smoke.json`；最终构建复核见 `final-runtime.json` |
| 连续待机 | `soak-180s.json`：180 秒、35 次重播、无播放器错误 |
| 资源采样 | 上述样本平均 CPU 4.34%（单核 100%）；峰值 RSS 75,530,240 字节，较第 5 秒基线增长 475,136 字节。仅计本进程，不包含系统视频解码服务，也不代表整天驻留性能 |
| 真实鼠标拖动 | 用户明确确认可跟随鼠标、松手停住；`user-drag-confirmed.json` 记录窗口在桌面层、`dragging=false`、`is_key=false`；用户操作后读取到已保存坐标 `[1453,264]` |
| 菜单操作 | 实际打开右键菜单，切换置顶后条目变为“回到桌面底层”；再次切换恢复桌面层。`pin-menu.json`、`first-interaction-session.json` 保留状态 |
| 全屏空间 | Finder 实际进入/退出全屏；置顶时能打开猫身菜单，原生报告确认其位于当前空间；切回底层后层级恢复为 `-2147483602`。`fullscreen-desktop-mode.json` 保留底层状态 |

## 验收期间出现的双实例

用户看到的两只猫分别是独立的“雪糕交互验收”和“雪糕运行检查”进程。已通过活动监视器退出多余运行检查，并确认进程列表只剩交互验收。随后补上正式客户端重复启动保护，并将后续自动检查窗口设为不可见。最终再次尝试打开同一标识的第二份构建后，活动监视器仅剩正式“雪糕”进程（PID 44017），没有测试进程。`provenance.json` 保存该观察及正式/自动检查产物的机器代码段一致性核验。

## 验证范围

本机只有一个显示器；外接显示器真实插拔、不同 DPI 的跨屏拖动和更长时间驻留属于 T28 扩展回归，不能把几何自动测试写成真实硬件验收。普通桌面的更多 Space/Stage Manager 组合也保留到 T28。本轮实际检查了桌面与 Finder 全屏空间间的切换。

当前拖动仍播放待机；自然拎起和摸头衔接属于 T15。测试版不注册开机自启，不创建领养/成长存档。原动画素材未修改。

## 重跑

```sh
bash client/Scripts/test.sh
xcodebuild -project client/DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release -derivedDataPath client/.build/XcodeDerivedData build
bash client/Scripts/prepare-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T13/final-runtime.json 10
```

通过 macOS 启动 `.build/DesktopPetSmoke.app` 后，会在不可见窗口中检查并自动退出；报告不代替目视验收。`prepare-interaction.sh` 生成带状态记录的独立交互验收包，只用于排查；普通构建不启动记录定时器、不写诊断文件。验收后退出测试包再启动正式应用。

窗口行为依据本机 SDK 的 `NSWindow.h` 与 [Apple 的窗口集合行为说明](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct) 配置。
