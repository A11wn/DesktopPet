# T15 日常行为、环绕交互与动画过渡

日期：2026-12-03。本轮交付客户端行为与交互；T16完整养成结算、T17衣柜、T18菜单栏卡片与T23–T24后台仍按各自任务推进。

**亲密度UI补充已完成**：按用户确认移除摸头按钮、保留直接点头，新增亲密度条和爱心/+1，接入每天前三次摸头的持久计分。新版683项检查通过，详见[补充报告](affinity-update/README.md)。下方584项为最初T15交付记录。

## 交付内容

- 领养后可以在桌面自主走动。鼠标悬停猫身约0.35秒展开奶油色环绕按钮，移开后保留约0.65秒方便移动到按钮；进入控制区时停止自主走动。默认18–35秒间歇散步、安静约3分钟后入窝休息；暂停、隐藏和系统休眠不推进这些时钟。
- 主按钮提供喂粮、添水、玩球、回窝/叫醒和更多；摸头通过直接点头触发。更多包括光标逗猫、撒娇、回忆小屋、衣柜与聊天。未解锁项标明等级。窗口和按钮不取得键盘焦点，透明间隙与气泡鼠标穿透，边缘重排避免按钮出屏。
- 功能资格按历史最高真实解锁，片源按当前显示外观。后台固定幼年外观时，已解锁的撒娇采用幼年S05蹭头兼容表现，不切成青年或成年；真实分数回落不回锁能力。
- 摸头/吃粮/喝水/玩球/撒娇播放一次后回到该期待机；普通动作可以点击后直接切换。摸头进入与返回使用校准后的尺寸、脚底定位和0.24秒过渡，保存原落点以避免反复切换累积漂移。
- 拖动超过4pt进入该期稳定悬空片段，进入时按后颈参考对齐，短过渡后后颈跟随鼠标；松手按抓取偏移换算待机脚底并平滑回落。边缘受可见区域约束。暂停动画时仍可拖动位置，视频保持暂停。
- 旧透明帧保留到新片实际解码就绪，避免换片空闪；新旧回调按加载代数隔离，旧片的结束不会覆盖新动作。只在所需交互使用短过渡，普通动作准备好后直接切换。
- 三期睡觉均使用0–4秒入窝、4–6秒熟睡循环、6秒到片尾醒来出窝。熟睡约60秒后可自然醒来，也可点击叫醒；睡觉时摸头会先出窝再回应。醒来后重新计时，避免立即再次入睡。
- 光标逗猫用步行素材在当前屏幕追随指针，单次约15秒；窗口移动按实际时间和边界约束，唤醒后不跳跃。T16可通过精力接口阻止继续玩耍并转入睡眠；暂停期间耗尽精力也会在恢复时生效。
- 主动日常话语只在最高解锁Lv.6后出现。Lv.0–Lv.5保持安静，仅用户操作后的短回应；气泡自动消失、不打断输入。

## 素材与过渡依据

原MOV及T11验收哈希未修改。客户端新增播放参数覆盖层，分别量测三期的瞳距、脸颊与脚底，避免因悬空姿势拉长而错误缩小整只猫。详细数值见 `animation-profile-notes.md`，对照图为 `interaction-scale-comparison.png`；睡觉逐帧依据为 `sleep-segments.png`。

稳定拎起循环为4–5秒，不重复原片坐姿→升起过程。步行循环取0–5秒。所选循环区间保持正确用途，不宣称AI源片首尾逐像素相同；已接受的S14耳缘触边等源素材事实保留。

## 验证

Xcode Release构建成功，包含arm64与x86_64；`codesign --verify --deep --strict`通过。自动检查合计 **584项通过，0项失败**；28镜与T11验收哈希一致。

| 检查 | 通过数 | 记录 |
| --- | ---: | --- |
| 窗口几何与alpha命中 | 20 | `unit-tests.log` |
| 生命周期、成长与存档 | 96 | `unit-tests.log` |
| 行为、权限、片源与移动 | 223 | `unit-tests.log` |
| 素材防混版 | 4 | `unit-tests.log` |
| 原生三期行为与过渡 | 167 | `behavior-runtime.json` |
| 原生领养与成长回归 | 54 | `lifecycle-runtime.json` |
| 原生窗口与播放回归 | 20 | `window-runtime.json` |

`hover-controls.png`为实际AppKit控件离屏绘制的Lv.0/Lv.6对照，已检查锁定提示、标签可读性及按钮/猫体/气泡不重叠；它不是整桌面截图，系统弹出菜单不在该图中。`hover-controls.json`保留按钮状态及绘制范围。源码、测试报告与最终可执行文件哈希见`provenance.json`。

已退出旧正式进程并启动最终Release产物，原生窗口截图确认正常幼年雪糕显示；现有存档仍为已领养、自动外观、Lv.1、亲密度1。未重置用户进度。

原生自动检查从创建起使用不可见窗口及UUID临时存档。长时间悬空通过应用自身拖拽回调测试，短手势使用进程内NSEvent；悬停通过注入指针位置走真实计时、alpha命中与显示流程。它们不冒充用户物理鼠标验收。三期实际播放与结束、稳定悬空循环、睡眠分段、暂停超过片长仍不结束、隐藏恢复、旧回调隔离和真实等级/外观分离均有覆盖。

## 后续边界

T15亲密度UI补充已接入每日三次摸头计分，其余日常结算仍待T16。`onInteraction`、`onPlayTime`、`onRestTime`及`setEnergyAvailable`供T16接入其他每日限额、四维状态与睡眠恢复；后续不得对已结算的摸头事件再次加分。当前并非T16的完整养成闭环。

回忆网站尚无正式URL，衣柜随v1.1、实时聊天需云端接入；对应已解锁入口显示简短准备提示，不冒充已实现外部服务。客户端没有外观时期切换入口或管理员凭据。

## 重跑

```sh
bash client/Scripts/test.sh
xcodebuild -project client/DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release -derivedDataPath client/.build/XcodeDerivedData build
bash client/Scripts/prepare-behavior-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T15/behavior-runtime.json
bash client/Scripts/prepare-lifecycle-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T15/lifecycle-runtime.json
bash client/Scripts/prepare-smoke.sh \
  client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app \
  verification/T15/window-runtime.json 10
```

通过macOS分别启动三个独立检查包，报告完成后自动退出。正常使用Release产物或`client/run.command`；已有旧版本时先退出，正式应用单实例保护不会用新构建替换仍运行的旧代码。
