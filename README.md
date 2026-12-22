# TeslaMate CN

**面向多用户的 Tesla 车辆数据平台：采集、登录、车辆授权、轨迹、电池、充电与分析统一运行在一个 Web 应用中。**

[![DevOps](https://github.com/kafuunochino/teslamate/actions/workflows/devops.yml/badge.svg?branch=main)](https://github.com/kafuunochino/teslamate/actions/workflows/devops.yml)
[![Build GHCR images](https://github.com/kafuunochino/teslamate/actions/workflows/ghcr_build.yml/badge.svg?branch=main)](https://github.com/kafuunochino/teslamate/actions/workflows/ghcr_build.yml)
[![OSV-Scanner](https://github.com/kafuunochino/teslamate/actions/workflows/osv-scanner.yml/badge.svg?branch=main)](https://github.com/kafuunochino/teslamate/actions/workflows/osv-scanner.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue.svg)](LICENSE)

[无损升级指南](UPGRADE.zh-CN.md) · [权限与安全模型](PLATFORM_SECURITY.zh-CN.md) · [English](README.en.md)

## 项目定位

TeslaMate CN 基于 [TeslaMate](https://github.com/teslamate-org/teslamate) 的车辆采集器和 PostgreSQL 遥测模型，重新构建了适合家庭、车队或受控共享场景的中文多用户前端。

它不是简单的 Grafana 主题，也不再依赖 TeslaMate 4000 端口给 Grafana 提供认证代理。登录、注册、车辆授权、首页、轨迹、电池、充电和分析均由 Phoenix LiveView 应用直接提供。

> [!IMPORTANT]
> 这是独立维护的衍生项目，不是 Tesla、TeslaMate 官方服务，也不提供官方车辆诊断、保险评分或驾驶安全结论。

> [!CAUTION]
> 平台保存车辆精确位置、完整轨迹和加密的 Tesla API Token。生产环境只能将应用绑定到 `127.0.0.1:3000`，公网必须通过 HTTPS 反向代理访问。不要直接公开 PostgreSQL、MQTT、旧 Grafana 或 4000 端口。

## 特友会 5.0

[5.0 使用指南与演示截图](docs/teyouhui/v5.md) · [单容器部署与日常更新](deployment/single/README.md) · [历史迁移步骤](UPGRADE.zh-CN.md)

![特友会 5.0 首页，使用演示数据](docs/teyouhui/v5-dashboard.png)

新版按「爱车、出行、能源、车务、我的」组织功能。首页按车辆局部更新，出行时间线串联行程、充电和软件升级。车辆档案展示年度月报与历史记录。车辆控制根据 Tesla 官网实际授权、钥匙和车辆状态检查可用性。车辆信号可以按类别、是否收到和新鲜程度筛选。

[车辆档案](docs/teyouhui/v5-garage.png) · [用车动态](docs/teyouhui/v5-journey.png) · [电池与极值](docs/teyouhui/v5-battery.png) · [温度与电压](docs/teyouhui/v5-temperatures.png) · [四轮胎压](docs/teyouhui/v5-tires.png) · [休眠历史查询](docs/teyouhui/v5-sleep-range.png) · [唤醒线索](docs/teyouhui/v5-sleep.png)

单容器版默认被动接收。管理员按车开启主动采集后，驾驶员在座、行驶或充电等新鲜信号可触发记录。停止后最多保留 60 秒，休眠、待机或断连立即停止。打开仪表盘不发起取车请求。原数据库独立保留，兼容早期分体部署的配置和钥匙。

## 历史版本 4.2 与分体部署

![特友会首页示例，使用虚构车辆和行程](docs/teyouhui/dashboard.png)

[查看页面实拍和使用说明](docs/teyouhui/README.md) · [从现有单端口实例更新](UPGRADE.zh-CN.md#从已有统一平台更新到-42)

车辆数据页在原位置更新数值，保留滚动位置、当前筛选和输入焦点。切到后台后暂停定时读数，回到前台再同步。首页监听本地采集消息，同时每 5 秒检查最近采样，每分钟更新历史统计。打开网页、切换车辆和点击数据页的刷新按钮只读取本地记录与采集器缓存。

| 页面                           | 可以做什么                                                                                       |
| ------------------------------ | ------------------------------------------------------------------------------------------------ |
| 首页与行车仪表盘               | 查看最近采样时间、车辆状态、胎压、位置、方向、速度、功率和海拔。使用 `Ctrl / ⌘ + K` 快速切换页面 |
| 行程轨迹                       | 按时间、里程与出行类型查看分组，联动轨迹和采样曲线，导出 CSV 或单程 GPX                          |
| 电池                           | 查看续航、电量、车内温度、模组最高和最低温度、整包直流电压。按日期对比实测值与极值时间           |
| 四轮胎压                       | 按时间或车轮查询历史曲线，查看每轮最高与最低胎压、采样时间和同次记录的四轮压差                   |
| 充电                           | 查看不同充电方式和地点、功率曲线、起止电量、电费与待补账单，按单价或总价记账，导出 CSV           |
| 分析                           | 比较前后两个周期，按星期、出发时段、单程距离与车外温度查看规律                                   |
| 用车日历                       | 跨年浏览月度里程、每日行程和充电费用，追溯历史软件版本                                           |
| 休眠记录                       | 按月或自选日期查看休眠、离线、短暂上线、停车电量和唤醒线索                                       |
| 车辆中心、Tesla 连接与地理围栏 | 管理车辆绑定、个人授权、遥测接收状态、常用地点和计费规则                                         |
| 账号设置                       | 修改资料、密码和两步验证，查看登录设备，撤销会话或申请注销                                       |
| 系统管理                       | 管理注册邀请、账号、车辆归属、审计事件、采集参数、兼容采集器和历史导入                           |

### 分体版的历史轮询策略

管理员可在“系统设置”中按车设置在线确认时间，留空时继承 `POLLING_WAKE_CONFIRM_SECONDS`，默认 180 秒。对于休眠、离线或刚启动的采集器，先通过轻量接口观察车辆状态。新鲜的有效流式数据或 Fleet 行驶、充电信号可以提前确认活动。手动暂停不会发起 `vehicle_data` 详情请求。

缺少活动信号时，确认窗口和下一次状态检查可能延迟记录短途开头。可以先在“休眠记录”对照停车和上线时间，再针对具体车辆调整。休眠记录无法确定唤醒来源，哨兵、空调、定时充电、Tesla 手机应用或其他服务均可能影响车辆。

## 权限模型

| 能力                                   | 未登录               | 普通用户   | 首个管理员 |
| -------------------------------------- | -------------------- | ---------- | ---------- |
| 注册                                   | 由注册和邀请策略决定 | —          | —          |
| 修改个人资料、启用两步验证             | 否                   | 本人       | 本人       |
| 查看记录、下载 CSV / GPX、编辑充电费用 | 否                   | 仅绑定车辆 | 全部车辆   |
| Tesla 官网授权、配对与遥测配置         | 否                   | 本账号     | 本账号     |
| 创建、编辑和删除个人围栏               | 否                   | 自己的围栏 | 自己的围栏 |
| 分配车辆、撤销授权、管理邀请码         | 否                   | 否         | 是         |
| 全局采集器、系统设置、采集控制 API     | 否                   | 否         | 是         |

普通账号默认没有车辆。每辆车只能绑定一个账号，管理员保留全车查询权限。授权、车辆认领和 Tesla 官网回调都会检查已有归属。管理员需要先核实并撤销旧绑定才能转交车辆。服务端在详情、数据刷新、导出和写入时再次校验权限。

个人 Tesla OAuth 连接与兼容采集器分开管理。应用在服务端保存加密凭据。注册、归属、会话及七天注销冷静期详见[账号安全说明](ACCOUNT_SECURITY.zh-CN.md)。

## 系统架构

```mermaid
flowchart LR
    Browser[浏览器 / 手机 / 平板] -->|HTTPS| Proxy[1Panel / Nginx]
    Proxy -->|127.0.0.1:3000| App[TeslaMate CN\n统一前后端 + 采集器]
    App -->|postgres:5432| DB[(PostgreSQL\n遥测 + private 账号表)]
    App --> MQTT[Mosquitto\n仅容器网络]
    App --> Tesla[Tesla API]
    Legacy[旧 Grafana\nlegacy-grafana profile] -.默认关闭.-> Volume[(检测到的原 Grafana 卷)]
    Legacy -.只读查询.-> DB
```

| 组件                  | 默认行为                                                     |
| --------------------- | ------------------------------------------------------------ |
| `teslamate`           | 采集器、统一前后端、登录与权限；容器及宿主机均使用 3000      |
| PostgreSQL            | 1Panel 部署连接现有 `postgres:5432`，不会新建或替换数据库    |
| `mosquitto`           | 仅在 Docker 网络内使用，不发布宿主机端口                     |
| `grafana`             | 仅作为 `legacy-grafana` 兼容 profile，默认不启动且不发布端口 |
| `GRAFANA_VOLUME_NAME` | 固定到旧容器真实挂载卷，不删除、不重新初始化                 |

默认网络边界：

```text
Internet ──HTTPS──> 1Panel/Nginx ──HTTP──> 127.0.0.1:3000
```

宿主机不应再监听 TeslaMate 4000。

## 选择部署方式

已部署 Fleet 且希望只运行一个应用容器时，请使用 [5.0 单容器版](deployment/single/README.md)。下方是标准版的独立部署方式。

### 从现有 1Panel 部署升级

适用于已经运行以下架构的服务器：

- Grafana：`127.0.0.1:3000`
- TeslaMate：`127.0.0.1:4000`
- 外部 PostgreSQL：`postgres:5432`
- 1Panel/Nginx：代理到 `127.0.0.1:3000`

请严格按照 [1Panel 无损升级指南](UPGRADE.zh-CN.md) 操作。升级会先备份
PostgreSQL、`.env` 和 Compose，构建完成后停止旧 Grafana 并完整复制其数据，
确认备份有效才释放 3000，最后启动统一应用。

不要直接执行：

```bash
git pull && docker compose up -d --build
```

更不要执行：

```bash
docker compose down -v
docker volume rm teslamate-grafana-data
rm -rf /var/lib/grafana
```

升级的重要保证：

- 不修改 `ENCRYPTION_KEY`、`DATABASE_PASS`、`DATABASE_HOST` 或 `DATABASE_NAME`；
- 不新增或替换外部 PostgreSQL；
- 按顺序补齐尚未执行的迁移，包括账号与授权表、历史查询索引及可空的按车配置列；
- 不删除车辆、行程、位置、充电、地址或地理围栏；
- 从旧容器检测并固定 Grafana 真实卷名，原卷原样保留；
- Nginx 上游继续使用 `http://127.0.0.1:3000`；
- 数据库迁移由新容器入口脚本自动执行。

### 全新 Docker Compose 安装

全新安装可使用包含 PostgreSQL 的 `docker-compose.zh-CN.yml`。

1. 准备环境变量：

   ```bash
   cp .env.example .env
   chmod 600 .env
   ```

2. 分别生成四个长期保存且互不相同的随机值。

   ```bash
   openssl rand -hex 24  # DATABASE_PASS
   openssl rand -hex 32  # ENCRYPTION_KEY
   openssl rand -hex 64  # SECRET_KEY_BASE
   openssl rand -hex 32  # SIGNING_SALT
   ```

   将四项输出分别写入 `.env`。不要把 `.env` 提交到 Git。

3. 构建并启动：

   ```bash
   TESLAMATE_REVISION="$(git rev-parse HEAD)" \
     docker compose -f docker-compose.zh-CN.yml \
     up -d --build teslamate mosquitto database
   ```

4. 创建首个平台管理员：

   ```bash
   read -r -p '管理员邮箱: ' ADMIN_EMAIL
   read -r -s -p '管理员新密码（至少 12 位）: ' ADMIN_PASSWORD
   printf '\n'

   docker compose -f docker-compose.zh-CN.yml exec \
     -e TESLAMATE_ADMIN_EMAIL="$ADMIN_EMAIL" \
     -e TESLAMATE_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
     -e TESLAMATE_ADMIN_NAME="平台管理员" \
     teslamate bin/teslamate eval 'TeslaMate.Release.create_admin_from_env()'

   unset ADMIN_PASSWORD
   ```

5. 访问 `http://127.0.0.1:3000/sign_in`。公网部署必须先配置 HTTPS 反向代理。

## 关键环境变量

| 变量                             | 说明                                                                     | 1Panel 建议值      |
| -------------------------------- | ------------------------------------------------------------------------ | ------------------ |
| `ENCRYPTION_KEY`                 | 加密 Tesla Token，已有部署绝不能重新生成                                 | 保留原值           |
| `SECRET_KEY_BASE`                | Cookie 和平台会话签名密钥                                                | 独立随机值         |
| `SIGNING_SALT`                   | LiveView 签名盐                                                          | 独立随机值         |
| `DATABASE_HOST`                  | PostgreSQL 主机                                                          | `postgres`         |
| `DATABASE_PORT`                  | PostgreSQL 端口                                                          | `5432`             |
| `PANEL_NETWORK`                  | PostgreSQL 和应用共同使用的外部 Docker 网络                              | `1panel-network`   |
| `GRAFANA_VOLUME_NAME`            | 旧 Grafana `/var/lib/grafana` 的真实卷名                                 | 从旧容器检测       |
| `VIRTUAL_HOST`                   | 公网域名，不包含协议                                                     | 实际域名           |
| `CHECK_ORIGIN`                   | 允许的浏览器 Origin                                                      | `https://实际域名` |
| `TESLAMATE_TRUSTED_PROXIES`      | 可以信任转发头的反向代理 IP/CIDR，见 [真实客户端 IP](CLIENT_IP.zh-CN.md) | 实际代理容器地址   |
| `POLLING_WAKE_CONFIRM_SECONDS`   | 无活动信号时的连续在线确认时间，单位为秒，取值 0 至 600                  | `180`              |
| `TESLAMATE_ACCOUNT_SESSION_DAYS` | 登录会话期限，最大 90 天                                                 | `30`               |

完整示例和防爆破参数见 [.env.example](.env.example)。

## 注册与车辆绑定

1. 首次启动后先创建管理员并验证登录。新安装默认关闭注册。
2. 在“用户与权限”中开启注册，可同时要求邀请码。此设置立即生效，旧配置项 `TESLAMATE_ALLOW_SIGN_UP` 不再控制注册。
3. 用户可在 `/register` 注册。管理员可直接分配未被占用的车辆，或给用户发送一次性认领码。认领码和注册邀请码用途不同。
4. 用户也可在“Tesla 连接”完成个人官方授权。已被其他账号绑定的车辆不会自动改绑。
5. 车辆解绑和撤销权限会保留行程和充电历史。通过可信渠道单独传递邀请码与认领码。

建议为管理员启用身份验证器两步验证，并离线保存恢复码。当前没有邮件验证和自助密码找回功能。

## HTTPS 反向代理

1Panel/Nginx 上游保持：

```text
http://127.0.0.1:3000
```

代理至少需要转发：

```text
Host
X-Forwarded-Proto
X-Forwarded-For
Upgrade
Connection
```

生产 `.env` 示例：

```dotenv
VIRTUAL_HOST=car.example.com
CHECK_ORIGIN=https://car.example.com
# 示例地址；请按实际代理地址填写，不要直接信任整个 Docker 网段
TESLAMATE_TRUSTED_PROXIES=172.18.0.1
TESLAMATE_API_ORIGIN_CHECK=true
```

浏览器会话 Cookie 在生产镜像中使用 `Secure`、`HttpOnly` 和 `SameSite=Strict`。反向代理负责 HTTP 到 HTTPS 跳转；确认域名永远只提供 HTTPS 后再启用 HSTS。

## 创建或重置平台管理员

该命令可重复执行。邮箱已存在时会恢复管理员状态并更新密码，密码不会写入 Git：

```bash
COMPOSE_FILE=docker-compose.1panel.yml

read -r -p '管理员邮箱: ' ADMIN_EMAIL
read -r -s -p '管理员新密码（至少 12 位）: ' ADMIN_PASSWORD
printf '\n'

docker compose -f "$COMPOSE_FILE" exec \
  -e TESLAMATE_ADMIN_EMAIL="$ADMIN_EMAIL" \
  -e TESLAMATE_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  -e TESLAMATE_ADMIN_NAME="平台管理员" \
  teslamate bin/teslamate eval 'TeslaMate.Release.create_admin_from_env()'

unset ADMIN_PASSWORD
```

## 标准版日常更新

单容器版使用 [teslamate-v5 更新命令](deployment/single/README.md)，不需要启动旧服务。

现有 1Panel 部署第一次迁移前必须使用 [无损升级指南](UPGRADE.zh-CN.md)，不能直接套用本节。

完成统一平台迁移后的日常更新：

```bash
cd /opt/teslamate-cn
git status --short
git fetch origin
git pull --ff-only origin main

docker compose -f docker-compose.1panel.yml config

TESLAMATE_REVISION="$(git rev-parse HEAD)" \
  docker compose -f docker-compose.1panel.yml build --no-cache teslamate

docker compose -f docker-compose.1panel.yml \
  up -d --force-recreate teslamate

docker compose -f docker-compose.1panel.yml ps
docker compose -f docker-compose.1panel.yml logs --tail=200 teslamate
```

如果 `git status` 有未知修改，或 `git pull --ff-only` 被拒绝，应停止更新并检查，不要使用 `git reset --hard`。

## 运行验证

```bash
COMPOSE_FILE=docker-compose.1panel.yml

docker compose -f "$COMPOSE_FILE" ps
docker compose -f "$COMPOSE_FILE" logs --tail=200 teslamate

curl -fsS -o /dev/null -w '%{http_code}\n' \
  http://127.0.0.1:3000/sign_in

curl -sS -o /dev/null -D - \
  http://127.0.0.1:3000/ | sed -n '1,10p'

ss -ltn | grep -E '127\.0\.0\.1:(3000|4000)'
```

预期：

- `/sign_in` 返回 200；
- 未登录 `/` 跳转到 `/sign_in`；
- 只有 `127.0.0.1:3000`，没有 4000；
- 默认 Compose 服务中没有运行 Grafana；
- 公网 HTTPS 域名显示统一平台登录页。

## 旧 Grafana 数据

统一平台默认不使用 Grafana。1Panel 首次迁移会从旧容器的
`/var/lib/grafana` 挂载检测真实卷名，并把它保存为 `GRAFANA_VOLUME_NAME`；这可
兼容 `teslamate-cn_teslamate-grafana-data` 一类带项目名前缀的卷。该卷声明为
external，Compose 不会在名称错误时悄悄创建空白替代卷。需要检查或导出旧内容
时，可以临时启动不发布宿主机端口的 profile：

```bash
docker compose -f docker-compose.1panel.yml \
  --profile legacy-grafana up -d grafana

docker compose -f docker-compose.1panel.yml \
  --profile legacy-grafana logs --tail=100 grafana
```

已有数据卷不会因为环境变量变化而修改管理员密码。Grafana 13 可使用：

```bash
docker compose -f docker-compose.1panel.yml \
  --profile legacy-grafana exec grafana \
  grafana cli admin reset-admin-password '新的强密码'
```

使用完成后只停止并移除容器，不能删除卷：

```bash
docker compose -f docker-compose.1panel.yml \
  --profile legacy-grafana stop grafana

docker compose -f docker-compose.1panel.yml \
  --profile legacy-grafana rm -f grafana
```

## 数据迁移与回滚

账号信息保存在 `private` 架构中。4.2 还会新增四个历史查询索引及 `car_settings.wake_confirm_seconds` 可空列。回退到紧邻的上一版可保留这些结构和新增记录。

标准回滚使用升级前保存的 Git 提交、`.env` 和 Compose 副本。不要默认恢复 PostgreSQL 备份，因为这会丢失备份后新增的车辆遥测。完整命令见 [无损升级指南的回滚章节](UPGRADE.zh-CN.md#八回滚不删除任何卷)。

## 安全与隐私

- 密码使用 PBKDF2-HMAC-SHA256、每用户随机盐和 600,000 次迭代。
- 会话 Token 和车辆认领码在数据库中只保存 SHA-256 哈希。
- 登录与注册带按 IP、邮箱的速率限制；生产环境还应在反向代理/WAF 配置限流。
- 角色、账号状态或密码变化会撤销相关会话。
- 首个账号是唯一管理员，不能停用、降级或注销。
- 普通用户无法读取 Tesla Token、管理采集器或调用车辆控制 API。
- 管理员可以查看全部车辆位置和轨迹，应保护登录设备并定期检查审计日志。
- 地图服务商可能获知客户端 IP 与地图显示区域，详见[地图服务设置](MAPS.zh-CN.md)。

完整权限矩阵、威胁边界、审计事件和当前限制见 [权限与安全模型](PLATFORM_SECURITY.zh-CN.md)。

## 技术栈与目录

| 路径                        | 作用                                          |
| --------------------------- | --------------------------------------------- |
| `lib/teslamate`             | Tesla 采集器、账号上下文、车辆权限和数据查询  |
| `lib/teslamate_web`         | Phoenix、LiveView、登录、管理后台和响应式页面 |
| `priv/repo/migrations`      | PostgreSQL 增量迁移                           |
| `assets`                    | CSS、JavaScript、地图和交互 Hook              |
| `grafana`                   | 默认关闭的旧 Grafana 兼容镜像和仪表板         |
| `docker-compose.1panel.yml` | 连接外部 PostgreSQL 的 1Panel 生产部署        |
| `docker-compose.zh-CN.yml`  | 包含 PostgreSQL 的全新 Docker 安装            |
| `test`                      | 账号、会话、权限、采集器和 Web 测试           |

主要技术：Elixir、Phoenix、Phoenix LiveView、Ecto、PostgreSQL、Docker Compose、Mosquitto、Leaflet 和原生响应式 CSS。

## 质量检查

主分支 GitHub Actions 会执行：

- Elixir 编译与完整测试；
- Dialyzer 静态分析和未使用依赖检查；
- Nix/treefmt 格式检查；
- 简体中文可见文本和翻译审计；
- Grafana 仪表板校验；
- 1Panel Compose 模型和统一应用 Docker 镜像构建；
- amd64/arm64 GHCR 镜像构建；
- OSV 依赖漏洞扫描。

本地可执行：

```bash
node scripts/validate-china-dashboards.mjs
node scripts/audit-visible-text.mjs --check --sql-aliases
node scripts/audit-zh-hans-translations.mjs
git diff --check
```

## 当前限制与路线图

- 增加邮件验证、邀请邮件和自助密码找回；
- 支持 MFA/Passkey；
- 将单实例 ETS 登录限流迁移到共享存储；
- 支持自托管地图瓦片，减少位置元数据外泄；
- 增加更完整的审计查询、数据导出和通知；
- 在严格隔离采集凭据的前提下评估多 Tesla 账号/多租户采集。

## 上游与许可证

本项目保留并持续同步 TeslaMate 的采集能力与兼容迁移，同时独立维护中文多用户平台。提交上游兼容更新时，必须确保车辆权限、外部 PostgreSQL、单端口网络边界和现有数据安全不被破坏。

项目使用 [GNU Affero General Public License v3.0](LICENSE)。公开部署修改后的版本时，请遵守 AGPL-3.0 的源代码提供义务。
