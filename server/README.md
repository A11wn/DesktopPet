# 雪糕桌宠云服务与双站 · T23 / T24

T23 的设备配对、云存档、礼盒、管理员外观与门禁 API 已在生产运行。T24 内容 v1 于 2026-12-03 17:06（上海时间）正式上线，可访问[回忆站](https://memory.xuegaohome.cn/)及[管理后台](https://ops-m7q4.xuegaohome.cn/)。每台设备独立启用云存档，SQLite 按设备 UUID 分开保存进度。以下命令均从包含 `server/` 的项目根目录运行。

## Windows 本地启动和模拟测试

使用 Python 3.11 或更高版本运行完整测试套件，SQLite 需要支持 `DELETE … RETURNING`（3.35 或更高版本）。PowerShell 下执行以下命令。

```powershell
python -m venv .venv
$py = ".\.venv\Scripts\python.exe"
& $py -m pip install -r server/requirements.txt
& $py -m unittest discover -s server -t . -p "test_*.py" -v
```

## 双站本机预览

在上面创建的 Windows 虚拟环境中启动演示，保持终端运行。

```powershell
& .\.venv\Scripts\python.exe -m server.preview
```

| 本机站点 | 临时示例口令 | 体验方式 |
| --- | --- | --- |
| [雪糕回忆相册](http://127.0.0.1:18641/) | 访客 `memory-demo-24`，自检 `memory-check-24` | 查看两个纪念日和循环视频，进入成长月轴或打开觅食／睡觉／玩耍／可爱四格。访客可手动送出当前来信回执。 |
| [设备与内容工作台](http://localhost:18642/) | 管理员 `studio-demo-24` | 内容工作台可设置首屏 MP4、到家日和破壳日，按年月补照片与题注，给四个分类选择素材及封面。保存草稿后可预览、发布或恢复历史版本。相册前台每约 20 秒检查发布版本，阅读来信或播放媒体时暂缓刷新。 |

Windows 本机预览的数据库和私有媒体保存在 `%LOCALAPPDATA%\Xuegao\MemoryPreview`。停止后可用同一命令重新启动。登录后，首屏视频可暂停，月份照片可以留空，以后再添加。新建媒体库先显示项目桌宠动画。本机预览数据与正式站点独立。个人照片、真实手机体验与通知送达仍待 W08 验收。

## 单独启动 API

测试使用临时 SQLite 文件和 Flask 测试客户端，可在一台电脑上模拟两端心跳、离线事件重传、礼盒领取、换机确认及票据并发兑换。手动运行时另设本地数据库路径。应用首次启动会自动建表并启用 WAL。

```powershell
$env:XUEGAO_DATABASE = Join-Path $env:TEMP "xuegao-local.sqlite3"
& $py -m flask --app server:create_app run --host 127.0.0.1 --port 18164
```

在另一个终端查看健康响应。服务会校验 Host，访问地址可指向回环接口。

```powershell
curl.exe --noproxy "*" -H "Host: pet-api.xuegaohome.cn" http://127.0.0.1:18164/healthz
```

成功返回 `{"service":"pet-api","status":"ok"}`。若要手动模拟登录，先用 Ctrl+C 停止本地 Flask，在同一终端为 `ADMIN_HASH`、`VISITOR_HASH`、`PREVIEW_HASH` 设置 Werkzeug 密码哈希，然后重新运行上面的 Flask 启动命令。以下三次输入分别对应管理员、访客和自检口令。

```powershell
$env:ADMIN_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Admin password: ')))"
$env:VISITOR_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Visitor passphrase: ')))"
$env:PREVIEW_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Preview passphrase: ')))"
```

使用真实浏览器验证登录时，通过 HTTPS 访问对应主机。自动测试通过独立测试域名验证 Secure Cookie。

## 生产服务与路由

Ubuntu 使用发行版提供的 Gunicorn，由 `xuegao-api.service` 运行，监听 `127.0.0.1:18164`。发布目录为 `/srv/xuegao-api/releases/<sha>`，`/srv/xuegao-api/current` 指向当前版本。WSGI 入口为 `server:create_app()`。服务账号需要对 `/var/lib/xuegao-api/` 有写权限，生产数据库默认为 `/var/lib/xuegao-api/pet.sqlite3`，可通过 `XUEGAO_DATABASE` 指定其他路径。

部署脚本 [deploy.sh](deploy.sh) 接收已解包的发布目录，目录名取发布包的 64 位小写 SHA-256。发布文件须由 root 持有，组和其他用户只读，包内均为普通文件或目录。切换到该目录后，以 root 运行 `bash server/deploy.sh "$PWD"`。脚本配置系统服务、校验 Caddy 路由并通过 HTTPS 检查各主机。使用 `systemctl is-active xuegao-api.service` 查看当前服务状态。

| 公网 HTTPS 主机 | 转发给 Flask 的路径 | 其他页面 |
| --- | --- | --- |
| `pet-api.xuegaohome.cn` | `/healthz`、`/share`、`/assets/sharing/*`、`/api/pet/*` | 其余路径沿用 18163 |
| `memory.xuegaohome.cn` | `/`、`/enter`、`/timeline`、`/keepsakes`、`/assets/memory/*`、`/api/memory/*` | 其余路径沿用 18161 |
| `ops-m7q4.xuegaohome.cn` | `/`、`/preview` 及其时间轴和珍藏页、`/assets/ops/*`、`/assets/memory/*`、`/api/admin/*` | 其余路径沿用 18162 |

本次上线在 Ubuntu 通过 45 项测试。两个正式根页均返回 200，管理员、访客、自检三种角色的 HTTPS 登录与注销均已验证。私有视频在未登录时返回 401，登录后分段请求返回 206。17:11 从本机复核十项公网 HTTPS 路径，线上 CSS、JS 与发布包哈希一致。[首发验收记录](../verification/T24/first-release-checks.json)

私有媒体默认保存在数据库同级的 `media/`，可用 `XUEGAO_MEDIA_ROOT` 指定目录。首次快照已校验数据库和 1 个私有媒体文件。`xuegao-api-backup.timer` 已启用，上海时间每日 03:30 备份，保留七天；可用 `systemctl list-timers xuegao-api-backup.timer` 查看下次执行时间。

Caddy 在转发应用路由时保留原始 Host，规范化客户端来源并传递 HTTPS 协议。Gunicorn 只接受本机连接。管理员在服务器本机以 root 身份读取首次登录文件 `/etc/xuegao-api/first-login.txt`，该文件仅 root 可读。应用使用运行环境中的三份密码哈希校验登录。

## 设备首次启用云存档

1. 管理员在服务器签发一次性邀请，有效期 30 分钟。自用预演设备选 `preview`，访客设备选 `visitor`。以 systemd 服务用户从当前发布目录运行，把结果写入其私有目录中的**新文件**。每次邀请使用不同文件名。

   ```sh
   cd /srv/xuegao-api/current
   sudo -u xuegao-api env XUEGAO_DATABASE=/var/lib/xuegao-api/pet.sqlite3 python3 -m server.manage invite \
     --role preview --out /var/lib/xuegao-api/preview-invite-01.txt
   ```

2. 设备使用者选择启用云存档后，设备生成 UUID 和随机令牌。令牌在本地用 `secrets.token_urlsafe(32)` 或等价安全随机源生成，先与 UUID 一起持久保存，再提交配对。Mac 接入时使用钥匙串保存令牌。
3. 设备将邀请文件中的邀请码填入 `inviteCode`。若请求发出后失去响应，使用相同的 UUID、令牌、邀请码及同意标记重试，避免重复创建设备。后续设备 API 均携带已绑定的 `X-Pet-Token`。

```http
POST /api/pet/pair
Host: pet-api.xuegaohome.cn
Content-Type: application/json
X-Pet-Token: <本机已持久保存的随机令牌>

{"deviceId":"<本机 UUID>","inviteCode":"<一次性邀请码>","enableCloudSave":true}
```

首次成功返回 HTTP 201，重复提交已绑定设备的相同配对请求返回 HTTP 200。响应正文均为 `{"deviceId":"<本机 UUID>","paired":true}`。

## 日常 API

| 功能 | 请求 | 关键字段或响应 |
| --- | --- | --- |
| 同步养成 | `POST /api/pet/heartbeat` | 返回本设备的 `deviceId`、`appearanceControl`、`pendingGifts`。换机时另带 `inheritanceSnapshot`，客户端应用后用 `appliedInheritanceId` 确认 |
| 确认离线事件 | `POST /api/pet/events` | 请求含 `events`，响应含 `acceptedEventIds`。客户端据此移除已确认事件 |
| 查询、领取礼盒 | `GET /api/pet/gifts/pending`、`POST /api/pet/gifts/claim` | 领取提交 `{"giftId":"<礼盒 ID>"}`，响应含 `deviceId`、`giftId` 和 `claimed` |
| 管理指定设备 | `PUT /api/admin/devices/<id>/appearance`、`POST /api/admin/devices/<id>/gifts`、`POST /api/admin/devices/<id>/inherit` | 管理员会话授权。外观请求示例为 `{"mode":"auto"}`，响应含 `appearanceControl.mode` 和 `appearanceControl.version` |
| 登录与注销 | `POST /api/admin/login`、`POST /api/memory/login` | 前者提交 `password`，后者提交 `passphrase`。同一前缀下 `GET /session` 查看角色，`POST /logout` 注销 |
| 桌宠打开回忆站 | `GET /api/pet/memory-url` | Lv.3 起返回 `{"url":"https://memory.xuegaohome.cn/enter#ticket=<一次性票据>","expiresIn":120}` |
| 预留对话 | `POST /api/pet/chat` | 低于 Lv.7 返回 403。已解锁且提交有效 `message` 时返回 503 和 `{"error":"chat_not_enabled"}`，AI 接入另行实施 |

浏览器登录与管理写入使用同源 HTTPS Origin。脚本客户端如未发送 Origin，可发送 `X-CSRF-Protection: 1`。管理端和回忆站分别签发主机专属的 Secure、HttpOnly Cookie。桌宠跳转时，回忆站从 URL 片段取票，清除地址栏中的票据，同源提交兑换后以 303 跳转到 `/`。每张票只能成功兑换一次。登录每个来源每 15 分钟限 10 次，每类门禁同期总限 60 次。

## 换机继承

源设备可以在心跳中附上 `growthSnapshot`，其 `version` 为 `1`。服务端同时支持两种继承格式。

| 继承版本 | 目标设备可取得的数据 |
| --- | --- |
| v1 | 在养成摘要之外，保留领养阶段 `adoption`（`waiting`、`opening`、`adopted`）、真实时期、亲密度、最高解锁等级、抽奖档位及余额。原始计分字段包含 `todayCounts`、`headPatCount`、`headPatDay`、`lastSettledDay`，另有本次心跳的本地日期 `asOfDay`。即使目标设备已跨日、当天显示次数归零，存档仍保有源设备的计数和最后结算日。 |
| v0 | 旧客户端发送的心跳摘要，包含是否已领养、真实时期、亲密度、等级、当天上报的计数、抽奖余额及档位等。仅凭摘要无法还原等待开箱与开箱中的区别，也无法还原原始计分日期。 |

1. 管理员向 `POST /api/admin/devices/<目标设备 UUID>/inherit` 提交 `sourceDeviceId` 和本次操作的 UUID `requestId`。若目标已有存档，还须明确提交 `"confirmOverwrite":true`。响应含 `deviceId`、`inheritanceId` 和 `version`。重试同一操作时沿用原 `requestId`。
2. 目标设备的心跳持续收到 `inheritanceSnapshot`，其中 `id` 对应此次继承，`version` 标明格式，`state` 为待恢复存档。可以先核对版本和源存档，再在本机落盘。
3. 客户端在后续结算或互动前，通过心跳回传已应用的状态及 `appliedInheritanceId`。v1 要求原始计数、计分日期、领养阶段等与源快照一致，允许目标设备的 `asOfDay` 更新。状态不匹配返回 409。确认成功后，服务端保存目标状态，后续心跳不再附带该指令。

以上为服务端已实现的交接流程。Mac 客户端的 v1 快照上报、落盘和确认接入在 W09 完成，双机实际换机验收归入 W10。

## 数据保存与后续验收

服务保存每台设备最新的养成快照、奖励档位、外观版本和礼盒状态。离线事件只保留设备 ID 与事件 ID 组成的去重收据，管理员操作保留相关变更审计。网站访问轨迹、心跳时间线、互动明细及聊天正文均不归档，对话请求也不会传给模型。登录限流使用短期散列计数。数据库中的会话、票据及设备令牌均以摘要比对。

T24 的信件回执由访客主动发送，按当前发布版本去重。设备持有人可开启一小时状态共享或提前关闭；共享期内的主设备升级可触发已配置的 Bark 或企业微信提醒。运营后台可验证渠道设置，实际手机送达待真机验收。Lv.7 聊天继续返回预留接口状态。

W09 负责 Mac 配对和同步接线，W10 负责双机验收；T25 继续验证目标设备上的礼盒提醒、实际拆盒和领取回执。
