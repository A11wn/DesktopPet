# T14 猫包领养、成长与外观设置

日期：2026-12-03（第二十六轮）。T14客户端逻辑完成；T23–T24后台登录、管理员权限和网络同步尚未接入。

## 交付行为

- 全新状态在主屏幕中央临时置顶播放 S01 猫包；忽略 T13 旧窗口坐标。点击可见箱体后先保存 `opening`，再播放一次 S02。
- 只有真实播放结束才保存 `adopted`，切到 Lv.0 幼年待机并退回桌面底层。开箱时暂停、隐藏或休眠不会按墙钟时间提前领养。中断后可从头重播开箱，已领养状态启动后直接恢复待机。
- 首次点击猫头升至 1 分 / Lv.1；透明点击、拖动和取消手势不会破冰。4pt 移动阈值分开点击与拖拽。Lv.0 的照料冻结标志已提供给后续 T16。
- 当前分数、历史最高解锁和实际成长分开。100 分升青年、400 分升成年；掉分不回退成长或解锁，满级 816 锁定。完整每日计分、衰减、四维状态和抽奖仍由 T16 实现。
- 外观设置为自动/幼年/青年/成年，与真实成长独立。固定外观期间仍可成长，恢复自动显示真实最高时期。设置采用递增版本，拒绝重复和乱序版本，保存后离线和重启保留。
- 按显示时期选择 S03/S11/S20 待机，转换素材脚点为 AppKit 坐标并保持地面锚点；靠屏幕边缘时约束完整画布。衣服资格按最高解锁判断，显示兼容性按当前外观判断；背包/换装尚属 T17。
- 未完成领养前不能通过菜单退到桌面底层；她端没有时期切换菜单、URL scheme、管理命令行或管理员凭据。
- 存档使用 `schemaVersion: 1`，原子写成功才更新内存和画面。坏档、非法状态和未知版本保留原文件并报告错误，写入失败不提交内存。

## 验证证据

| 检查 | 结果 | 文件 |
| --- | --- | --- |
| Xcode Release 构建（arm64 + x86_64） | BUILD SUCCEEDED | `xcode-build.log` |
| 窗口几何 / alpha命中 / 成长脚点 | 18项通过 | `unit-tests.log` |
| 领养 / 等级边界 / 不可逆成长 / 外观隔离 / 文件持久化 | 96项通过 | `unit-tests.log` |
| 素材防混版 | 4项通过；28条素材哈希和几何绑定一致 | `unit-tests.log` |
| 原生领养与成长播放 | 54项通过，约19秒 | `lifecycle-runtime.json` |
| T13窗口、暂停、休眠通知和透明区回归 | 20项通过，约10秒 | `window-runtime.json` |
| 正常版本启动与菜单 | 已退出旧版，目视确认猫包；右键“回到桌面底层”禁用；关闭菜单后保留待领养 | `provenance.json` |

共192项检查通过。原生检查从创建窗口时即设为不可见，使用独立UUID临时存档，完成后清理并退出。未创建或修改正常用户领养存档。

原生领养检查实际播放 S01 循环与完整 S02，验证暂停/隐藏、未完成开箱的文件重载、真实片尾完成、Lv.0首次摸头、成长换片、固定外观与恢复自动。点击与拖拽为进程内合成 NSEvent；“重启”用控制器重建与实际文件重新读取验证，**不是OS进程重启或真人鼠标验收**。

## 范围和后续

- 本地 `applySynchronizedAppearance` 是应用已认证服务端结果的接口，**不是管理员身份验证**。T23–T24需实现真实后台、认证、客户端只读权限和在线同步，不能因这里通过测试便勾选后台任务。
- T14只接入首次破冰，后续摸头计分、喂食等由 T15/T16继续；现阶段没有日常自主行为或完整养成计时器。
- 待机↔摸头、待机↔拎起的自然衔接仍在 T15。整段待机重复不声称无缝，素材沿用T11已验收版本，未修改视频。
- 四维、每日额度、抽奖、物品及互动记录尚未开发；后续扩展存档时须版本迁移，并保持外观操作不更改这些数据。
- 原生检查未进行真正后台权限联调、真人开箱、外接显示器插拔或长期驻留；对应完整验收在T28。

## 重跑

```sh
bash client/Scripts/test.sh
xcodebuild -project client/DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release -derivedDataPath client/.build/XcodeDerivedData build
bash client/Scripts/prepare-lifecycle-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T14/lifecycle-runtime.json
bash client/Scripts/prepare-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T14/window-runtime.json 10
```

分别通过macOS启动 `client/.build/DesktopPetLifecycleSmoke.app`、`client/.build/DesktopPetSmoke.app`，等待其报告和自动退出。正常版本路径为 `client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app`；若旧版仍在运行，先从其菜单退出，避免单实例保护保留旧代码。
