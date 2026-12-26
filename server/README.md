# 雪糕桌宠云服务与双站 · T23 / T24

从包含 `server/` 的项目根目录运行命令。默认域名、端口、部署路径和纪念日均使用示例值。先用独立的本地预览和测试数据，真实凭据通过服务器私有配置提供。

## Windows 本地启动和模拟测试

使用 Python 3.11 或更高版本运行完整测试套件，SQLite 需要支持 `DELETE … RETURNING`（3.35 或更高版本）。PowerShell 下执行以下命令。

```powershell
python -m venv .venv
$py = ".\.venv\Scripts\python.exe"
& $py -m pip install -r server/requirements.txt
& $py -m unittest discover -s server -t . -p "test_*.py" -v
node --test server/test_ops_appearance.mjs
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

Windows 本机预览的数据库和私有媒体保存在 `%LOCALAPPDATA%\Xuegao\PublicMemoryPreview`。停止后可用同一命令重新启动。登录后，首屏视频可暂停，月份照片可以留空，以后再添加。新建媒体库先显示项目桌宠动画。本机预览数据与正式站点独立。

## 单独启动 API

测试使用临时 SQLite 文件和 Flask 测试客户端，可在一台电脑上模拟两端心跳、离线事件重传、礼盒领取、换机确认及票据并发兑换。手动运行时另设本地数据库路径。应用首次启动会自动建表并启用 WAL。

```powershell
$env:XUEGAO_DATABASE = Join-Path $env:TEMP "xuegao-local.sqlite3"
& $py -m flask --app server:create_app run --host 127.0.0.1 --port 19164
```

在另一个终端查看健康响应。服务会校验 Host，访问地址可指向回环接口。

```powershell
curl.exe --noproxy "*" -H "Host: pet-api.example.invalid" http://127.0.0.1:19164/healthz
```

成功返回 `{"service":"pet-api","status":"ok"}`。若要手动模拟登录，先用 Ctrl+C 停止本地 Flask，在同一终端为 `ADMIN_HASH`、`VISITOR_HASH`、`PREVIEW_HASH` 设置 Werkzeug 密码哈希，然后重新运行上面的 Flask 启动命令。以下三次输入分别对应管理员、访客和自检口令。

```powershell
$env:ADMIN_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Admin password: ')))"
$env:VISITOR_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Visitor passphrase: ')))"
$env:PREVIEW_HASH = & $py -c "from getpass import getpass; from werkzeug.security import generate_password_hash; print(generate_password_hash(getpass('Preview passphrase: ')))"
```

使用真实浏览器验证登录时，通过 HTTPS 访问对应主机。自动测试通过独立测试域名验证 Secure Cookie。

## 生产服务与路由

以下是自建部署模板。需要先替换 `example.invalid` 域名、检查 Caddy 配置和系统服务路径。部署脚本会修改主机配置，请勿在无关服务器上运行。

Ubuntu 使用发行版提供的 Gunicorn，由 `desktop-pet-demo-api.service` 运行，监听 `127.0.0.1:19164`。发布目录为 `/srv/desktop-pet-demo-api/releases/<sha>`，`/srv/desktop-pet-demo-api/current` 指向当前版本。WSGI 入口为 `server:create_app()`。服务账号需要对 `/var/lib/desktop-pet-demo-api/` 有写权限，生产数据库默认为 `/var/lib/desktop-pet-demo-api/pet.sqlite3`，可通过 `XUEGAO_DATABASE` 指定其他路径。

部署脚本 [deploy.sh](deploy.sh) 接收已解包的发布目录，目录名取发布包的 64 位小写 SHA-256。发布文件须由 root 持有，组和其他用户只读，包内均为普通文件或目录。切换到该目录后，以 root 运行 `bash server/deploy.sh "$PWD"`。脚本配置系统服务、校验 Caddy 路由并通过 HTTPS 检查各主机。使用 `systemctl is-active desktop-pet-demo-api.service` 查看当前服务状态。

| 公网 HTTPS 主机 | 转发给 Flask 的路径 | 其他页面 |
| --- | --- | --- |
| `pet-api.example.invalid` | `/healthz`、`/share`、`/assets/sharing/*`、`/api/pet/*` | 其余路径沿用 19163 |
| `memory.example.invalid` | `/`、`/enter`、`/timeline`、`/keepsakes`、`/assets/memory/*`、`/api/memory/*` | 其余路径沿用 19161 |
| `studio.example.invalid` | `/`、`/preview` 及其时间轴和珍藏页、`/assets/ops/*`、`/assets/memory/*`、`/api/admin/*` | 其余路径沿用 19162 |

私有媒体默认保存在数据库同级的 `media/`，可用 `XUEGAO_MEDIA_ROOT` 指定目录。可用 [备份脚本](install-backup.sh) 设置定时器，每天 03:30（上海时区）备份，保留近七天。用 `python3 -B -m server.backup verify <快照目录>` 验证数据库和媒体。

Caddy 在转发应用路由时保留原始 Host，规范化客户端来源并传递 HTTPS 协议。Gunicorn 只接受本机连接。管理员在服务器本机以 root 身份读取首次登录文件 `/etc/desktop-pet-demo-api/first-login.txt`，该文件仅 root 可读。应用使用运行环境中的三份密码哈希校验登录。

## Sparkle 正式更新源

示例入口为 `https://pet-api.example.invalid/updates/appcast.xml`。更新文件使用现有下载服务的回环端口 `127.0.0.1:19163`。Caddy 将 `/updates/*` 映射至 `/srv/desktop-pet-demo-downloads/updates/`，其中 `appcast.xml` 使用 `Cache-Control: no-cache`。配对、心跳等 `/api/pet/*` 仍由 Gunicorn 的 19164 端口处理。

在发布 Mac 运行客户端的 `prepare-updates.py build` 和 `sign`。从产物中取 `client/.build/T26/stable/appcast.xml` 作为初始清单，这是已签名的空清单。`server/updates/appcast.xml` 是签名前模板。将已签名的空清单放到服务器部署目录的 `stable/appcast.xml`，从包含 `server/` 的该目录运行下列命令。[客户端构建与签名步骤](../client/README.md#软件更新与彩排包)

```sh
sudo bash server/install-update-feed.sh stable/appcast.xml
```

初始化脚本只接受已签名的空清单，不覆盖已有的更新清单。发布实际更新时，先上传并复验签名的 ZIP，随后替换含更新条目的清单。

## 设备首次启用云存档

此仓库不含注册码。如需支持自动注册，请自行准备受控配置。服务端在 `/etc/desktop-pet-demo-api/access.env` 的 `AUTO_PAIR_HASH` 保存其 SHA-256 小写十六进制摘要。注册码来自 32 字节安全随机数的无填充 Base64URL 编码，共 43 位，只在发行构建时注入客户端。管理员可以从装有新版本代码的发布目录运行以下命令，原子更新该摘要。输入文件只含 64 位摘要一行；随后重启服务加载配置。

```sh
cd /srv/desktop-pet-demo-api/current
sudo python3 -B -m server.manage set-auto-pair-hash /etc/desktop-pet-demo-api < /path/to/auto-pair.sha256
sudo systemctl restart desktop-pet-demo-api.service
```

客户端为每台 Mac 生成并保存独立 UUID 和随机令牌。首次提交在设备表创建 `visitor`，返回 HTTP 201。重复提交相同 UUID 和已绑定令牌返回 HTTP 200，两种成功响应均为 `{"deviceId":"<本机 UUID>","paired":true}`。随后心跳与互动业务使用本机的 `X-Pet-Token`。注册码可被同一个 DMG 的其他安装继续使用，持有者只获得新设备的注册资格。

```http
POST /api/pet/pair
Host: pet-api.example.invalid
Content-Type: application/json
X-Pet-Token: <本机已持久保存的随机令牌>

{"deviceId":"<本机 UUID>","autoPairCode":"<发行包注册码>","enableCloudSave":true}
```

配对每个五分钟窗口最多接收同一来源 IP 的 12 次尝试，全部来源合计最多 120 次，超限返回 429 及 `Retry-After`。管理员在后台「编辑设备」将测试机设为 `preview`，将主设备 标为主关注。公开注册设备须满足 Lv.3 和上述任一管理员认可条件，才能申请私人回忆票据。在线状态共享沿用设备持有人的单独授权。

**旧版邀请码兼容。** 原接口仍接受 `inviteCode`；每个请求只提交一种配对凭据。管理员可签发有效期为 30 分钟的单次邀请，角色选 `visitor` 或 `preview`。旧客户端从「更多 → 云存档 → 启用云存档…」输入邀请码或导入邀请文件。每次签发使用新的输出文件名。

```sh
cd /srv/desktop-pet-demo-api/current
sudo -u desktop-pet-demo-api env XUEGAO_DATABASE=/var/lib/desktop-pet-demo-api/pet.sqlite3 python3 -m server.manage invite \
  --role preview --out /var/lib/desktop-pet-demo-api/preview-invite-01.txt
```

## 日常 API

| 功能 | 请求 | 关键字段或响应 |
| --- | --- | --- |
| 同步养成 | `POST /api/pet/heartbeat` | 返回本设备的 `deviceId`、`appearanceControl`、`pendingGifts`。换机时另带 `inheritanceSnapshot`，客户端应用后用 `appliedInheritanceId` 确认 |
| 确认离线事件 | `POST /api/pet/events` | 请求含 `events`，响应含 `acceptedEventIds`。客户端据此移除已确认事件 |
| 查询、领取礼盒 | `GET /api/pet/gifts/pending`、`POST /api/pet/gifts/claim` | 列表按目标设备和投递时间返回礼盒详情。Mac 先保存领取记录和奖励，再提交 `{"giftId":"<礼盒 ID>"}`。服务端用 `deviceId`、`giftId` 和 `claimed` 回执确认，重复领取返回同一结果。 |
| 管理指定设备 | `PUT /api/admin/devices/<id>/appearance`、`POST /api/admin/devices/<id>/gifts`、`POST /api/admin/devices/<id>/inherit` | 管理员会话授权。外观请求示例为 `{"mode":"auto"}`，响应含 `appearanceControl.mode` 和 `appearanceControl.version` |
| 登录与注销 | `POST /api/admin/login`、`POST /api/memory/login` | 前者提交 `password`，后者提交 `passphrase`。同一前缀下 `GET /session` 查看角色，`POST /logout` 注销 |
| 桌宠打开回忆站 | `GET /api/pet/memory-url` | 达到 Lv.3 且满足设备授权条件时返回 `{"url":"https://memory.example.invalid/enter#ticket=<一次性票据>","expiresIn":120}` |
| 预留对话 | `POST /api/pet/chat` | 低于 Lv.7 返回 403。已解锁且提交有效 `message` 时返回 503 和 `{"error":"chat_not_enabled"}`，AI 接入另行实施 |

浏览器登录与管理写入使用同源 HTTPS Origin。脚本客户端如未发送 Origin，可发送 `X-CSRF-Protection: 1`。管理端和回忆站分别签发主机专属的 Secure、HttpOnly Cookie。桌宠跳转时，回忆站从 URL 片段取票，清除地址栏中的票据，同源提交兑换后以 303 跳转到 `/`。每张票只能成功兑换一次。登录每个来源每 15 分钟限 10 次，每类门禁同期总限 60 次。

## 换机继承

源设备可以在心跳中附上 `growthSnapshot`，其 `version` 为 `1`。服务端同时支持两种继承格式。

| 继承版本 | 目标设备可取得的数据 |
| --- | --- |
| v1 | 在养成摘要之外，保留领养阶段 `adoption`（`waiting`、`opening`、`adopted`）、真实时期、亲密度、最高解锁等级、抽奖档位及余额。原始计分字段包含 `todayCounts`、`headPatCount`、`headPatDay`、`lastSettledDay`，另有本次心跳的本地日期 `asOfDay`。即使目标设备已跨日、当天显示次数归零，存档仍保有源设备的计数和最后结算日。 |
| v0 | 旧客户端发送的心跳摘要，包含是否已领养、真实时期、亲密度、等级、当天上报的计数、抽奖余额及档位等。仅凭摘要无法还原等待开箱与开箱中的区别，也无法还原原始计分日期。 |

1. 管理员向 `POST /api/admin/devices/<目标设备 UUID>/inherit` 提交 `sourceDeviceId` 和本次操作的 UUID `requestId`。若目标已有存档，还须明确提交 `"confirmOverwrite":true`。响应含 `deviceId`、`inheritanceId` 和 `version`。重试同一操作时沿用原 `requestId`。
2. 目标 Mac 的心跳收到 `inheritanceSnapshot`，其中 `id` 对应此次继承，`version` 标明格式，`state` 为待恢复存档。客户端校验格式，将恢复的成长状态和待确认编号一起写入本地。
3. 客户端通过心跳回传继承时保存的状态及 `appliedInheritanceId`。期间如有新互动，待继承确认后再同步后续进度。v1 要求原始计数、计分日期、领养阶段等与源快照一致，允许目标设备的 `asOfDay` 更新。状态不匹配返回 409。确认成功后，服务端保存目标状态，后续心跳不再附带该指令。

## 数据保存与后续验收

服务保存每台设备最新的养成快照、奖励档位、外观版本和礼盒状态。离线事件只保留设备 ID 与事件 ID 组成的去重收据，管理员操作保留相关变更审计。网站访问轨迹、心跳时间线、互动明细及聊天正文均不归档，对话请求也不会传给模型。登录限流使用短期散列计数。数据库中的会话、票据及设备令牌均以摘要比对。

信件回执由访客主动发送，按发布版本去重。设备持有人可通过服务端授权页开启一小时状态共享或撤销。授权期间的主设备升级可以触发已配置的通知。当前客户端尚无授权页入口。
