# 雪糕 macOS 客户端

示例使用 AppKit 和 AVFoundation，最低 macOS 13。保留与 `client/` 同级的素材目录和定位数据。`invalid.example.DesktopPet` 使用独立的存档与钥匙串命名空间。

## 打开和运行

在 Xcode 打开 `DesktopPet.xcodeproj`，选择 `DesktopPet` / `My Mac`，点击 Run。当前使用本机临时签名。也可以双击 `run.command`，使用本机 Swift 工具链构建并启动。

```sh
xcodebuild -project client/DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release -derivedDataPath client/.build/XcodeDerivedData build
```

正式应用按 bundle identifier 保留最早实例；构建新版本后需先退出旧的“雪糕”，再启动新产物。

## 软件更新与彩排包

公开示例默认关闭自动检查。`SUFeedURL` 与 `DesktopPetAPIBaseURL` 指向无效示例地址，`SUPublicEDKey` 为独立的占位公钥，没有可用的签名私钥。自建服务须替换主机配置、签名账户和公钥，并单独准备发布凭据。

Xcode 构建会下载 [Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1) 并验证固定 SHA-256。准备好自己的 Sparkle 钥匙串账户和公钥后，才可进行下面的签名步骤。

```sh
python3 client/Scripts/prepare-updates.py build
python3 client/Scripts/prepare-updates.py sign
```

`build` 构建双架构基础版 `1.0.0`（build 1）和候选版 `1.0.1`（build 2）。`sign` 对照钥匙串公钥，用 Sparkle 的 `sign_update` 签署并复验候选 ZIP 和两份清单。已有构建目录时可直接运行 `sign`，另做一轮构建可给两条命令指定相同的新 `--output` 目录。以下均为相对项目根目录的默认产物。

| 路径 | 用途 |
| --- | --- |
| `client/.build/T26/baseline/DesktopPet.app` 和同目录 `DesktopPet-1.0.0.zip` | 升级起点 |
| `client/.build/T26/updates/DesktopPet-1.0.1.zip` 和同目录 `appcast.xml` | 本地候选包，清单仅列出 build 2 |
| `client/.build/T26/stable/appcast.xml` | 正式更新源的已签名初始清单，含零条更新 |

升级演练请使用独立环境。发布时使用 `build --apps <基础版.app路径> <候选版.app路径> --output <新目录>` 复用最终应用，再对同一目录运行 `sign`。先上传并复验 ZIP，再发布含更新条目的清单。

## T27 拖拽安装包

本节介绍本地打包和自建发布流程。先检查域名、证书、下载路径和构建配置。

在 Mac 上从项目根目录构建双架构 Release，指定不存在的新 DMG 输出路径。

```sh
xcodebuild -project client/DesktopPet.xcodeproj -scheme DesktopPet -configuration Release \
    -derivedDataPath client/.build/T27/input-build 'ARCHS=arm64 x86_64' \
    ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- build
client/Scripts/package-dmg.sh client/.build/T27/input-build/Build/Products/Release/DesktopPet.app client/.build/T27/input-build/雪糕.dmg
```

双击彩排 DMG，在 Finder 中将左侧的「雪糕」拖到右侧「应用程序」。复制完成后推出映像，再从应用程序文件夹启动「雪糕」。

应用包内嵌雪糕的透明抠图，拖到应用程序目录后会显示同一图标。本机 DMG 文件和挂载后的磁盘也使用这张抠图。通过项目的 HTTPS 直链下载时，文件图标取决于访达，卷内和应用中的透明图标随映像一起传输。[图标资源](Installer/Xuegao.icns)

会员生效且 T22 配置完成后，在发布 Mac 上使用十位 Apple 团队 ID 和已保存的公证钥匙串配置名生成正式包。将示例中的 `TEAMID`、`PROFILE`、`SSH_ALIAS` 替换为实际值，SSH 账户须能在服务器的 `/srv/desktop-pet-demo-downloads` 暂存文件，并能向其 `updates/` 子目录写入版本文件。

```sh
python3 client/Scripts/release-dmg.py build --team-id TEAMID --notary-profile PROFILE
python3 client/Scripts/release-dmg.py publish --team-id TEAMID --ssh-host SSH_ALIAS
```

`build` 归档并导出 Developer ID 应用，分别提交应用和 DMG 公证、装订并验证票据，再核验 Gatekeeper。默认输出目录 `client/.build/T27/release/` 包含应用、正式的 `雪糕.dmg` 和 `release.json`。

`publish` 复验安装包后，将它上传到按版本和构建号划分的目录，再经公网 HTTPS 重新下载。同一版本及构建号仅接受相同的安装包。文件的 SHA-256 一致后，终端才会输出可分享的网址。Sparkle 稳定清单沿用原发布流程。

## 当前功能（T12–T16、T18、T25）

- 首次无领养存档时，S01 猫包临时置顶并显示在屏幕中央。点击箱体播放一次 S02，完成后保存领养状态、退回桌面底层，并显示 Lv.0 雪糕。
- 直接点击清醒雪糕的头部触发摸头。隐藏哄睡手势的第 10 下会直接触发入窝。当天前三次有效摸头各加 1 分，爱心和「+1」上浮约 1 秒后淡出。第 4 次起只有爱心。首次破冰占当天一次，拖动、透明点击及唤醒不占次数。
- 开箱中暂停、隐藏或休眠会暂停动画；重启会重播未完成的开箱。已领养后重启直接恢复对应待机，不重复开箱。
- 成长在首次达到 100/400 分时进入青年/成年。日常扣分只消耗本级进度，已经获得的等级、真实成长时期与解锁能力永久保留。816 满级锁定。每日结算和成年奖励共用同一份本地存档。
- 真实成长、外观设置和最终显示时期分开。自动模式按最高成长显示；固定外观期间成长继续，恢复自动显示真实时期。离线和重启保留最近已同步设置，旧版本设置不会覆盖新版本。
- S03/S11/S20 按对应时期素材显示，切换按脚底锚点对齐，并限制在屏幕可见区。衣服资格按最高真实解锁判断；幼年/青年外观暂不显示成年衣服，具体背包和换装由 T17 实现。
- 透明非激活窗口、透明区鼠标穿透、按住猫身拖动并保存位置。菜单栏和猫身右键可置顶、显示/隐藏、暂停/继续、复位及退出。未完成领养时禁用退层操作。
- 隐藏、系统/屏幕休眠和会话离开时暂停。
- 再次打开雪糕图标会显示原来的窗口，并在原位置浮到前面约 3 秒，然后恢复原来的窗口层级。手动暂停会保留。日常版、可见交互验收版和 T28 桌面彩排共用一个可见实例，先启动的版本继续使用自己的存档。切换日常档和彩排档时，请先退出当前那只雪糕。

平时桌面只有雪糕。清醒时悬停约 0.35 秒展开喂食、添水、玩球、更多四个按钮，移开约 0.65 秒后收起。喂食、添水、陪玩实际加分时分别上浮无底板的 `+2`、`+2`、`+3`，接近满级按实际入账分值显示。超额照常播放动作、给出回应，加分数字只在真实入账时出现。互动升到新等级时，头顶气泡会给出等级、称号与成长或解锁提示。首次到 Lv.3 时显示「升到 Lv.3 熟悉彼此 啦，咪长成青年小猫啦～」。Lv.6 起还会主动搭话。

v1.0 在猫身右键、悬停「更多」和菜单栏「更多」均收起回忆小屋入口。v1.1 将根据存档的历史最高解锁等级，向已达 Lv.3 的雪糕直接开放入口。

各互动按显示时期选片，按历史最高解锁开放。幼年外观的已解锁撒娇用幼猫蹭头表现。

三期走路原片 S04、S12、S21 均朝左。散步启动时按目的地锁定朝向。追光标时按水平方向转身，水平距离不足 4 pt 时维持原朝向。向左用正片，向右围绕本镜头的脚底锚点水平镜像，回到待机或其他互动时恢复正片。猫身的 Alpha 命中随画面翻转，桌面按钮和文字始终正向。

摸头按脚底对齐、拎起按后颈配准，两类交互进入与返回使用0.24秒过渡，普通动作直接切换。新视频就绪前保留旧透明帧。拎起循环取4–5秒；睡眠按0–4秒入窝、4–6秒熟睡循环、6秒到片尾出窝；步行循环取0–5秒。

## 菜单栏状态卡和登录项

点击菜单栏的雪糕图标打开养成面板。卡片展示当前等级和称号、外观对应的「幼年期」「青年期」或「成年期」、当前状态短语，以及摸头、喂食、添水、陪玩各自的今日计分次数和上限。玩球和追光标共用陪玩额度。真实成长与显示外观分别上报给管理员。

亲密度数字显示累计总分与下一级门槛。进度条从当前等级起点算起：Lv.2 刚开始显示 `20 / 100`、进度 0%，到 `60 / 100` 为 50%。Lv.6 首次显示分母 816，Lv.7 固定 `816 / 816` 且满格。八级的称号和门槛见 [PROJECT.md 第 4.3 节](../PROJECT.md)。

卡内喂食、添水、玩球三个快捷操作与桌面互动共用计分规则。可用状态取决于成长解锁和当前动作。菜单栏会区分「正在入窝」和「睡觉中」。雪糕进入熟睡循环后，单击猫身即可提前唤醒。

菜单栏平时显示爪印。本机收到礼盒后，图标会变成礼盒，点开状态卡可选择「查看礼盒」。查看内容后点「拆开礼盒」，即可收下留言和物品。也可以选「稍后」。礼盒全部领取后，仍可用「更多 → 查看礼盒…」查看本机已收到的物品及数量。换装和抽奖消费仍在规划中。

卡片的「更多」、右键菜单栏图标或右键雪糕，都能打开置顶、显示/隐藏、暂停/继续、复位及退出等操作。在「登录时打开雪糕」可设置登录后自动启动。全新正式安装首次尝试登记 macOS 登录项，已有存档的升级及 Xcode 开发包沿用当前系统设置。系统要求批准时，使用「前往系统设置允许登录时打开…」。关闭登录项后，后续启动会尊重这个选择。

## 每日养成

首次摸头破冰后按本机日历计分。每日前三次摸头各 +1，两次喂食各 +2，一次添水 +2，玩球和追光标合计一次 +3。额度用完后仍能照顾雪糕。每天凌晨最多扣 3 分，最低停在本级起点。Lv.0 至 Lv.7 的保底依次为 0、1、20、100、220、400、600、816 分。到保底时，本级进度条回到 0%，满级则固定为 100%。离线跨日会在下次运行时补结，日期回拨不会刷新额度。

首次达到或越过 400 分获得成年礼 3 抽，升级气泡提示「可以通过抽奖给咪换好玩玩具和好吃零食啦～」。420 到 800 分每首次跨过一个 20 分档位再获 1 抽，累计 23 抽。例如从 425 分跌到 416 分后再到 420 分，账本里已有的 420 分奖励不会重复发放。v1.2 的 T17 接入抽奖消费、背包与换衣。

## 自动小憩与隐藏哄睡手势

雪糕清醒时会待机或左右散步。每轮随机选取 5–10 分钟的无互动时长。点雪糕、操作桌宠菜单、喂食、添水、陪玩或拖动会重新选取时长并计时。仅悬停或自动散步时继续原计时，到时雪糕自动钻进猫窝。

也可以快速左键连点猫身有效区域 10 下哄睡。手势只在已领养且处于待机、散步或摸头动画时生效。相邻两下间隔最多 1.0 秒，超过后从本次点击重新计为第 1 下。即使第一下触发了摸头动画，后面的点击仍会累计。第 10 下清零连击并立即切入入窝动画，不冒爱心、不加分，也不占摸头次数。猫包和其他动作期间不累计连击。

两种方式都会先完整播放约 4 秒的入窝段，其间忽略多余点击。雪糕进入熟睡循环后开始计时，随机睡 10–20 分钟，自然醒来伸懒腰出窝。此时也可左键单击猫身提前唤醒。从入窝到出窝结束，环绕按钮收起，拖动不能拎起雪糕。唤醒点击不占摸头额度，出窝结束后重新开始无互动计时。

暂停、隐藏、系统休眠或会话离开会冻结行为时钟，恢复后继续。重启应用则从清醒开始。

## 存档与后台接入

正常应用沿用 `~/Library/Application Support/invalid.example.DesktopPet/lifecycle.json`。正式应用启动时验证版本 1–3 的旧档，在首次结算前一次性原子升级到版本 4。第一次拆礼盒时，应用把礼盒编号和物品明细一起写入版本 5 存档，再向服务端确认领取。回执丢失或重启时沿用同一礼盒编号补发确认，物品只记一次。继承成长存档后，目标 Mac 保有自己已拆的礼盒。旧档若曾跌至历史最高等级以下，客户端启动时把分数补到该等级起点，已有抽奖记录和待传事件沿用原档。只读检查不会改写存档。已记录的领养、亲密度、历史解锁、真实成长、外观、每日额度与结算日、抽奖账本、设备绑定和待传事件均会继承。旧版的 `stats`、精力休息锁和护理时钟随迁移移除。未记录衰减日期的旧档从首次结算日起计算；未记录成年奖励的旧档依可证明的历史分数档位补记。互动结果、奖励和待传事件一起原子写盘，写入成功后才更新显示。损坏或未知版本的存档会保留并提示错误。

**使用自建云服务。** 默认没有自动配对码。部署自己的 HTTPS 服务后可以使用一次性邀请。若配置发行包自动注册，首次联网时会按设备建档，用户可在菜单栏「更多 → 云存档」查看状态、立即同步、暂停或恢复。

发行时先在构建副本的 `Contents/Info.plist` 设置 HTTPS `DesktopPetAPIBaseURL`，并从受限文件注入 43 位 `DesktopPetAutoPairCode`，再清理扩展属性、签名及封装。公开版不提供自动码，打包脚本不负责注入。只有标识为 `invalid.example.DesktopPet` 的包会读取这两项进行配对。Smoke 和彩排包使用各自的应用标识；旧客户端及未配置自动码的正式标识构建仍支持一次性邀请。[服务端配对与权限](../server/README.md#设备首次启用云存档)

客户端复用钥匙串里的设备 ID，并在首次配对前把本机生成的随机令牌存入钥匙串。配对成功后立即同步，之后每 60 秒同步一次。断网期间的互动保存在本机，重连后沿用原事件 ID 补传，收到服务端确认才出队。管理员下发外观指令后，雪糕按版本应用设置，下次心跳回报显示时期和已应用版本。

**换机继承。** 心跳携带 v1 成长快照，包含领养阶段、亲密度、最高解锁等级、真实时期、原始每日计数及结算日期，以及抽奖账本。目标 Mac 将继承的成长状态和待确认编号一同写入本地，再向服务端确认。断网或重启后可继续确认。旧版 v0 摘要按已有字段恢复，未领养的雪糕回到等待开箱，当日次数以恢复日为基准。[换机继承](../server/README.md#换机继承)

## 素材同步

`Scripts/sync_assets.py` 每次构建核验 S01–S28 的 SHA-256、验收状态和几何数据绑定，再复制透明 MOV 与 `catalog.json`。缺片、重复编号、素材改版或几何记录不匹配会阻止构建。运行时只读取应用包资源，不依赖项目绝对路径。

播放校准在 `AnimationPlaybackProfile.swift` 中。调整素材后要重新验收画面并同步清单、几何绑定和播放区间。

## 检查

```sh
bash client/Scripts/test.sh
build_app=client/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app
reports=client/.build/smoke-results
bash client/Scripts/prepare-status-smoke.sh "$build_app" "$reports/status-runtime.json"
open -W client/.build/DesktopPetStatusSmoke.app
bash client/Scripts/prepare-behavior-smoke.sh "$build_app" "$reports/behavior-runtime.json"
open -W client/.build/DesktopPetBehaviorSmoke.app
bash client/Scripts/prepare-smoke.sh "$build_app" "$reports/window-runtime.json" 10
open -W client/.build/DesktopPetSmoke.app
bash client/Scripts/prepare-lifecycle-smoke.sh "$build_app" "$reports/lifecycle-runtime.json"
open -W client/.build/DesktopPetLifecycleSmoke.app
```

四种原生检查均使用独立应用标识，完成后自动退出。养成数据与正常存档隔离，登录项测试使用独立偏好和模拟系统状态。

`Scripts/prepare-interaction.sh` 仅用于排查可见交互，验收后应退出，避免多只猫。日常不要运行测试包。
