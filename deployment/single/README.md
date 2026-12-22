# 特友会 5.0 单容器部署

单个 `teslamate-cn:5.0.3` 镜像包含 Web 应用、Tesla 官方签名代理、Fleet Telemetry 接收器和内部 MQTT。内置 Eclipse Mosquitto 2.1.2，兼容原 2.1 密码文件。健康检查同时核对接收器和应用的内部连接。数据库沿用已有 PostgreSQL。容器内的服务以不同的非特权用户运行，由 tini 和启动脚本管理。不要把注册过的应用签名私钥、数据库密码、证书或用户数据打进镜像。

## 已完成 5.0 部署后的更新

**从 5.0.2 之前的版本升级** 后，请重新登录。原有 Tesla 授权、配对和历史数据保持不变。反向代理应把 `CHECK_ORIGIN` 配置为带协议和非默认端口的外部地址，例如 `https://car.example.com`。采集器写入接口要求有效管理员会话、同源请求和 CSRF 令牌。手动唤醒需要验证本站密码，已开启两步验证时还要提供验证码。

从可信渠道取得新版单镜像包，核对发布的 SHA-256。保持 `/opt/teslamate-cn`、`/opt/teslamate-fleet` 和现有数据库不变。将下载的镜像放到 `/root/teslamate.tar.gz` 后执行以下命令。

```bash
cd /opt/teslamate-cn
./teslamate-v5 update /root/teslamate.tar.gz
```

脚本读取镜像版本，备份现有 PostgreSQL 数据库并用 pg_restore 检查可读性，然后导入本地镜像，只更新应用服务，等待健康检查通过。需要 Bash、Python 3.9+、flock、Docker Compose v2.20+ 和存有数据库容器名的 `.teslamate-postgres`。数据库容器内应提供 PostgreSQL 工具及 `POSTGRES_USER`。每次备份保存在部署目录上一级独立的 `teslamate-backup-*` 目录，仅限管理员访问。另行安全备份整套 Fleet 配置和密钥。不要直接公开 Compose 完整配置或日志。

```bash
cd /opt/teslamate-cn
./teslamate-v5 ps
./teslamate-v5 backup
./teslamate-v5 logs --tail 80 teslamate
```

## 首次从旧版迁移

1. 保存原镜像、源版本、Compose 文件、所有环境文件、Fleet 配置和原始密钥。对业务数据库做完整备份，在单独数据库试恢复，核对原车、授权、位置、行程、充电和车主账号。停止旧应用及旧接收器后确认没有其他写入。请勿删除数据卷。未迁至多用户平台的原版 TeslaMate 请先看[历史迁移说明](../../UPGRADE.zh-CN.md)。
2. 从单镜像包导入，或在本分支源码根目录执行下方构建命令。将仓库根目录的 `docker-compose.single.yml` 和本目录的 `teslamate-v5` 放到原部署目录。保持原 `.env` 中的数据库参数、`ENCRYPTION_KEY`、`SECRET_KEY_BASE`、`SIGNING_SALT` 不变。继续沿用原域名和受信任的反向代理配置。
3. PostgreSQL 应在原有的 `1panel-network` 网络可访问。可用 `PANEL_NETWORK` 指定其他外部网络。Web 只映射宿主机 `127.0.0.1:3000`，反向代理需支持 WebSocket。遥测单独使用 TCP 8444 和车辆双向 TLS。仅代理网页无法代替遥测入口。
4. 保留原 `/opt/teslamate-fleet/{app-config,proxy,receiver,mqtt}` 与 `compose.env`。若首次接入，请按 [Fleet 配置说明](../fleet-telemetry/README.md) 注册应用和配置回调、密钥、接收器证书及 MQTT 密码与 ACL。应用读取配置的 UID 为 10000，签名代理和接收器用 1000，消息服务用 1883。内部别名为 `fleet-proxy:4443` 和 `fleet-mqtt:1883`，均指向容器回环接口。接收器状态端口为 8080，内部服务不映射到公网。
5. 把真实 PostgreSQL 容器名写入 `.teslamate-postgres`。旧分体服务应保持停止并关闭自动重启。只启动新版应用，核对旧数据、登录、公共密钥和接收状态。应用会自行执行未完成的迁移。首次执行 20261221123000 时，`TESLAMATE_PASSIVE_ON_UPGRADE=true` 将原采集开关关闭一次。之后重启会保留手动设置。

```bash
# 从源码构建时执行。已有镜像可以直接 docker load -i 导入。
docker build --target single --build-arg TESLAMATE_REVISION="$(git rev-parse HEAD)" -t teslamate-cn:5.0.2 .
install -m 0750 deployment/single/teslamate-v5 ./teslamate-v5
printf '%s\n' '替换为原数据库容器名' >.teslamate-postgres
./teslamate-v5 config --quiet
./teslamate-v5 up -d --no-build --pull never --wait --wait-timeout 180 teslamate
```

### 异常与回退

更新失败时先保留当前数据库和备份，停止新服务，检查健康状态和版本。仅当表结构兼容时可指定已保存的上一镜像 ID 启动。结构不兼容时，把升级前的数据库备份恢复到新库，在隔离环境验证并对账升级期间的数据，再切换数据库连接、旧镜像与配套配置。不要覆盖当前库，不要执行 `down -v`，不要同时启动两套采集器。回退到分体服务时也要确认原轮询策略是否符合休眠需求。

## 使用说明

- **位置隐私**。单容器默认关闭服务器向 OpenStreetMap Nominatim 发送坐标的地址查询。管理员可在「系统设置 → 地图」明确开启外部地址查询，同时补齐全站历史记录中缺少的地址。地图浏览仍会加载所选地图服务。
- **默认只接收**。打开页面和刷新只读本地数据。车辆已经配置的遥测继续入库。车主令牌续期只访问授权服务。仅被动接收时不保证生成完整新行程、轨迹、充电过程或持续休眠状态。
- **随车自动记录**。5.0.3 单容器版对新绑定车辆默认启用。已有车辆保留原开关，管理员可在「系统设置」按车辆管理。需要有效的车辆数据和位置授权及遥测配置。仅新鲜的驱动、行驶或充电信号可启动详情采集。每次读取详情前先检查车辆在线状态。静置在线、驾驶员在座、零功率、重连及浏览网页均不会触发读取。自动间隔为行驶 5 秒、充电和收尾 15 秒，停车或结束充电后最多收尾 60 秒，待机、休眠、离线或遥测断开时立即停。手动唤醒是独立的确认操作。
- **车速订阅**。为已有车辆启用自动记录时，只在原遥测目标匹配本站时合并车速、挡位与充电状态等字段，保留电池和其他选配项。新配置包含车速和挡位，发生变化时最快每秒上报一次。不会自动订阅位置。采集和遥测可能产生官方 API 费用。
- **状态来源**。开启自动记录的车辆每 3 分钟共用一次所属账号的 Tesla 云端车辆列表请求。静置或休眠时不读取车辆实时详情。关闭随车记录会同时停止云端状态采样，只保留已有的车辆主动上报。云端采样只补充缺失的时段。没有状态来源时不推断车辆休眠。
- **授权失效**。若 Tesla 拒绝刷新，页面会提示重新授权。使用原账号在「Tesla 连接」重新授权，保留车辆位置权限。请勿删除车辆、解除已有绑定或上传令牌。授权恢复后，系统继续待处理的订阅同步与后续记录，缺失的历史位置无法追补。
- **车务 → 休眠记录**。选择 24 小时、3 天、7 天或 30 天，按本站唤醒请求、主动采集、车辆上报、读取与设置、旧版日志筛选。「预调温」单独列出开关状态、变化区间与同帧温度。断开遥测不能直接判定为休眠。时间重合无法确定外部应用或钥匙是否触发了唤醒。
- **权限和费用**。在「车务 → Tesla 连接」检查官网实际授予的权限。需要控制时保留位置并选择车辆控制及充电与账单，通过 Tesla 官网授权。车辆配对、权限、车型、地区和固件都会影响操作可用性。命令不自动唤醒、不自动重试。接口查询和增加遥测频率可能产生费用。
- **能源 → 电池**。只为同一车、同一测量时刻的极值和编号建立关联。电芯组电压和模组温度分开记录。电压差达到 30 / 80 mV、温差达到 5 / 10 °C 或最高温达到 45 / 55 °C 时分别标黄 / 红，低于提示阈值标绿，缺测、不同步或超过 120 秒显示灰色。色标供观察，不能作为安全诊断。兼容固件可在「车务 → Tesla 连接 → 启用或调整遥测频率」手动更新同步上报。已接收的独立读数仍可查看。
- **公开能力**。接口覆盖按[车辆命令](https://developer.tesla.com/docs/fleet-api/endpoints/vehicle-commands)、[车辆接口](https://developer.tesla.com/docs/fleet-api/endpoints/vehicle-endpoints)和[遥测字段](https://developer.tesla.com/docs/fleet-api/fleet-telemetry/available-data)维护。Tesla 没有公开供第三方使用的实时摄像头视频流，也没有提供每一颗电芯的完整实时电压与温度列表。在「爱车 → 车辆控制」搜索「摄像头」可查看适用地区的说明和哨兵模式设置。中国大陆暂不支持手机远程实时看车。
