# TeslaMate CN 升级指南

## 升级至 5.0 单容器版

已有 PostgreSQL 和 Fleet 配置的实例，请按[单容器迁移说明](deployment/single/README.md)执行。5.0 新增唤醒线索、操作审计和电池极值表。单容器配置首次迁移时关闭旧主动轮询，保留原数据、账号和授权。已有 5.0 实例只需导入新版本的单镜像，按该说明更新。

## 从已有统一平台更新到 4.2

如果已经通过统一平台登录且只使用 `3000` 端口，按本节更新即可。后文“旧双端口部署”专用于仍在运行 Grafana 和旧采集器的实例。

1. 记录当前 Git 版本和镜像 ID，备份 PostgreSQL、`.env`、Compose、地图与 Fleet 配置及原密钥文件。用 `pg_restore --list` 检查自定义格式备份，并在隔离数据库试恢复。核实数据库名、网络、原 `ENCRYPTION_KEY`、`SECRET_KEY_BASE` 和 `SIGNING_SALT` 保持不变。
2. 从目标版本构建应用，保持原数据库及卷挂载。只让一个应用实例执行迁移，避免旧、新采集器重叠运行。下例适用于现有 1Panel 的本地构建，使用其他部署方式时请换成该实例正在用的 Compose 文件或服务管理方式。
3. 确认启动日志中的迁移成功，再检查原账号、旧行程、账单、最近采样时间和充电费用。首次登录后到“休眠记录”核对保护设置。

```bash
# 在已经切到目标版本的项目目录执行。先核实配置和备份。
export TESLAMATE_REVISION="$(git rev-parse HEAD)"
docker compose -f docker-compose.1panel.yml config --quiet
docker compose -f docker-compose.1panel.yml build teslamate
docker compose -f docker-compose.1panel.yml up -d --no-deps teslamate
docker compose -f docker-compose.1panel.yml logs --tail 120 teslamate
```

从迁移 `20260927090000` 升级会执行两项新增迁移。

| 版本             | 变化                                                                                            | 对已有数据的影响                                 |
| ---------------- | ----------------------------------------------------------------------------------------------- | ------------------------------------------------ |
| `20261221090000` | 为 `drives`、`charging_processes`、`states`、`updates` 并发创建 `(car_id, start_date, id)` 索引 | 保留原索引与历史行。大库请预留索引空间和构建时间 |
| `20261221090500` | `car_settings.wake_confirm_seconds` 可为空，约束为 0 至 600 秒                                  | 旧车保留空值并继承环境默认值                     |

新安装也会执行这些迁移。旧的 `20190330190000` 定义移除了新版本 Ecto 拒绝的无效选项，保留当时可空的列定义，仍由 `20211022103654` 加入非空约束。已完成的迁移无需重跑。

可选的 `POLLING_WAKE_CONFIRM_SECONDS` 默认为 180 秒。缺少近期活动信号时，记录起点可能延后一个确认窗口和下一次轻量状态检查。设置为 0 可在首次轻量在线响应后尝试读取详情，已明确报告空功率的流式信号仍会阻止误判。每辆车都可以在系统设置中单独调整。

检查采集时请确认最近采样时间与车辆状态。实时详情缺少经纬度、行驶、充电或车辆状态的时间戳等必要字段时，采集器会保留上一次有效数据并退避。反复出现 `Discarded incomplete fetch result` 时，请检查 Fleet 定位授权或代理返回的字段。导入历史文件仍使用原有格式。

在已有库核对迁移进度时可运行以下只读查询。

```sql
SELECT version FROM schema_migrations WHERE version >= 20261221090000 ORDER BY version;
SELECT c.relname AS index_name, i.indisready, i.indisvalid
FROM pg_index i
JOIN pg_class c ON c.oid = i.indexrelid
WHERE c.relname IN (
  'drives_car_id_start_date_id_index', 'charging_processes_car_id_start_date_id_index',
  'states_car_id_start_date_id_index', 'updates_car_id_start_date_id_index'
);
SELECT car_id, wake_confirm_seconds FROM car_settings ORDER BY car_id;
```

如果索引创建中断，请检查四个索引的 `indisready` 和 `indisvalid`。发现无效索引时先让数据库管理员修复，再继续升级。应用版本需要退回紧邻的上一版时，恢复原镜像和配置，保留新增索引、可空列以及升级后采集的记录。避免运行重置数据库、删除卷或清空历史表的命令。

## 旧双端口部署

本指南适用于当前服务器已有以下资源的部署：

- TeslaMate 运行在 `127.0.0.1:4000`；
- Grafana 运行在 `127.0.0.1:3000`；
- PostgreSQL 是外部现有服务，容器内使用 `postgres:5432`；
- Nginx/1Panel 把公网 HTTPS 域名代理到 `127.0.0.1:3000`；
- 已有 Grafana 数据卷；它的 Docker 实际名称可能带 Compose 项目前缀，例如
  `teslamate-cn_teslamate-grafana-data`。

升级后的统一应用接管宿主机 3000，4000 不再发布。旧 Grafana 只停止并移除容器，其数据卷、用户、仪表板和 SQLite 数据均保留。TeslaMate 遥测数据继续使用原 PostgreSQL。

## 迁移改变了什么

| 项目       | 升级前                            | 升级后                         |
| ---------- | --------------------------------- | ------------------------------ |
| 公网应用   | Grafana                           | TeslaMate CN 统一平台          |
| 宿主机端口 | Grafana 3000 + TeslaMate 4000     | 仅 `127.0.0.1:3000`            |
| 平台登录   | Grafana 账号或旧 Tesla token 页面 | 独立平台账号、注册与会话       |
| 车辆权限   | Grafana 组织/全局访问             | 管理员全车；普通用户按车辆授权 |
| PostgreSQL | 外部 `postgres:5432`              | 原地址、原库、原数据           |
| Grafana 卷 | 运行中，名称可能带项目前缀        | 精确原名保留，默认不挂载运行   |

账号表从 `20260801090000` 引入，后续迁移还包括个人 Fleet 连接、独占车辆归属、会话与两步验证、注册邀请及验证码设置。请先阅读[账号与车辆归属规则](ACCOUNT_SECURITY.zh-CN.md)，尤其是旧库含有多个管理员或同车多账号绑定时。更新前保留原数据库及密钥，按顺序执行尚未完成的迁移。

## 一、升级前检查与备份

在服务器执行：

```bash
cd /opt/teslamate-cn
set -e

OLD_COMMIT="$(git rev-parse HEAD)"
BACKUP_DIR="/opt/teslamate-upgrade-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
printf '%s\n' "$BACKUP_DIR" > /opt/teslamate-upgrade-current.path
chmod 600 /opt/teslamate-upgrade-current.path

printf '%s\n' "$OLD_COMMIT" > "$BACKUP_DIR/old.commit"
cp -a .env "$BACKUP_DIR/env.before"
cp -a docker-compose.1panel.yml "$BACKUP_DIR/docker-compose.1panel.before.yml"
for LOCAL_BACKUP in .env.bak.* docker-compose.1panel.yml.bak.*; do
  [ ! -e "$LOCAL_BACKUP" ] || cp -a "$LOCAL_BACKUP" "$BACKUP_DIR/"
done

docker compose -f docker-compose.1panel.yml config \
  > "$BACKUP_DIR/compose.effective.before.yml"
docker compose -f docker-compose.1panel.yml ps \
  > "$BACKUP_DIR/containers.before.txt"

# 从正在运行的旧容器检测真实卷名，不能根据 Compose 中的逻辑名称猜测。
GRAFANA_CONTAINER="$(docker compose -f docker-compose.1panel.yml ps -q grafana)"
test -n "$GRAFANA_CONTAINER"
GRAFANA_VOLUME_NAME="$(docker inspect "$GRAFANA_CONTAINER" --format \
  '{{range .Mounts}}{{if eq .Destination "/var/lib/grafana"}}{{.Name}}{{end}}{{end}}')"
test -n "$GRAFANA_VOLUME_NAME"
printf '%s\n' "$GRAFANA_VOLUME_NAME" > "$BACKUP_DIR/grafana-volume.name"
docker volume inspect "$GRAFANA_VOLUME_NAME" \
  > "$BACKUP_DIR/grafana-volume.before.json"

chmod 600 "$BACKUP_DIR"/*
git status --short
```

先核对所有输出。已知的 `.env.bak.*` 和 `docker-compose.1panel.yml.bak.*`
可以保留，但必须已复制到 `$BACKUP_DIR`；若有其他未知修改，停止升级。不要让
`git pull` 覆盖人工修改。

确认外部 PostgreSQL 的网络和别名：

```bash
docker inspect <PostgreSQL容器名> --format '{{json .NetworkSettings.Networks}}'
```

`PANEL_NETWORK` 必须选择一个已经连接 PostgreSQL、且其中存在
`DATABASE_HOST` 对应 DNS 别名的网络。例如 `DATABASE_HOST=postgres` 只在
`teslamate-cn_default` 上显示别名 `postgres` 时，应设置
`PANEL_NETWORK=teslamate-cn_default`，不要把数据库主机名改成另一个值。

如果旧的 `DATABASE_HOST` 别名已经随 PostgreSQL 容器重建而丢失，不要仅靠
`docker network connect` 临时补接：1Panel 下次重建容器仍可能丢失该连接。
应从 PostgreSQL 自身的 Compose 配置确认持久网络和服务名，让应用加入相同的
外部网络，并使用该网络内稳定的服务名（例如 `postgresql`）。这种修复可能
需要更正 `DATABASE_HOST`；必须先使用原有用户名、密码和库名验证连接到的是
同一个数据库，并核对车辆和遥测行数。下文要求保留数据库主机配置，是为了
防止误连新库；不禁止经过上述验证后修正失效的 DNS 别名。

创建外部 PostgreSQL 自定义格式备份。把 `<PostgreSQL容器名>` 替换为真实容器名；不要改数据库密码、主机或库名：

```bash
DB_BACKUP="$BACKUP_DIR/teslamate-before.dump"
docker exec <PostgreSQL容器名> \
  pg_dump -U teslamate -d teslamate -Fc > "$DB_BACKUP"
test -s "$DB_BACKUP"

docker exec -i <PostgreSQL容器名> \
  pg_restore --list < "$DB_BACKUP" \
  > "$BACKUP_DIR/teslamate-before.list"
test -s "$BACKUP_DIR/teslamate-before.list"
```

记录关键遥测行数，升级后对比：

```bash
docker exec <PostgreSQL容器名> psql -U teslamate -d teslamate -Atc \
  "SELECT 'cars='||count(*) FROM cars
   UNION ALL SELECT 'drives='||count(*) FROM drives
   UNION ALL SELECT 'positions='||count(*) FROM positions
   UNION ALL SELECT 'charging_processes='||count(*) FROM charging_processes;" \
  | tee "$BACKUP_DIR/telemetry-counts.before.txt"
```

`grafana-volume.before.json` 和 `grafana-volume.name` 已保存真实卷信息。迁移后
所有卷检查都必须读取这个名称，不能硬编码逻辑名称。

若 SSH 会话中断，先执行下面两行恢复本指南使用的变量，再继续当前章节：

```bash
BACKUP_DIR="$(cat /opt/teslamate-upgrade-current.path)"
test -d "$BACKUP_DIR"
```

## 二、处理仓库中的 1Panel Compose 文件

旧服务器的 `docker-compose.1panel.yml` 通常是未跟踪文件；新版本开始由仓库维护同名文件。先把旧文件移出工作树，避免 `git pull` 因“untracked working tree file would be overwritten”失败：

```bash
set -e
BACKUP_DIR="$(cat /opt/teslamate-upgrade-current.path)"
test -d "$BACKUP_DIR"

if ! git ls-files --error-unmatch docker-compose.1panel.yml >/dev/null 2>&1; then
  mv docker-compose.1panel.yml "$BACKUP_DIR/docker-compose.1panel.local.yml"
fi

git fetch origin
git pull --ff-only origin main
git rev-parse HEAD | tee "$BACKUP_DIR/new.commit"
```

若 `git pull --ff-only` 拒绝执行，不要使用 `git reset --hard`。检查本地分支/提交并人工处理。

## 三、补充环境变量

保留原 `.env` 中以下值，绝不重新生成或修改：

```text
ENCRYPTION_KEY
DATABASE_PASS
DATABASE_HOST
DATABASE_NAME
```

只为新平台增加两个稳定密钥，并固定刚才检测到的 Grafana 真实卷名。以下命令
不会覆盖已有密钥；若 `.env` 已配置了不同的 Grafana 卷名，会中止而不是猜测：

```bash
set -e
BACKUP_DIR="$(cat /opt/teslamate-upgrade-current.path)"
test -d "$BACKUP_DIR"

grep -q '^SECRET_KEY_BASE=' .env || \
  printf 'SECRET_KEY_BASE=%s\n' "$(openssl rand -base64 64 | tr -d '\n')" >> .env

grep -q '^SIGNING_SALT=' .env || \
  printf 'SIGNING_SALT=%s\n' "$(openssl rand -base64 32 | tr -d '\n')" >> .env

DETECTED_GRAFANA_VOLUME="$(cat "$BACKUP_DIR/grafana-volume.name")"
CONFIGURED_GRAFANA_VOLUME="$(sed -n 's/^GRAFANA_VOLUME_NAME=//p' .env | tail -n 1)"
if [ -n "$CONFIGURED_GRAFANA_VOLUME" ] && \
   [ "$CONFIGURED_GRAFANA_VOLUME" != "$DETECTED_GRAFANA_VOLUME" ]; then
  echo 'GRAFANA_VOLUME_NAME 与旧容器实际挂载不一致，停止升级'
  exit 1
fi
grep -q '^GRAFANA_VOLUME_NAME=' .env || \
  printf 'GRAFANA_VOLUME_NAME=%s\n' "$DETECTED_GRAFANA_VOLUME" >> .env

chmod 600 .env
```

编辑 `.env`，确认或新增：

```dotenv
DATABASE_USER=teslamate
DATABASE_HOST=postgres
DATABASE_PORT=5432
DATABASE_NAME=teslamate
# 必须是 DATABASE_HOST 在其中确实存在相同 DNS 别名的网络
PANEL_NETWORK=实际匹配网络
GRAFANA_VOLUME_NAME=上一步检测出的真实卷名

VIRTUAL_HOST=你的公网域名
CHECK_ORIGIN=https://你的公网域名
TESLAMATE_API_ORIGIN_CHECK=true
TESLAMATE_TRUSTED_PROXIES=1Panel反向代理容器IP或网段

# 注册策略由管理员登录后在“用户与权限”设置
POLLING_WAKE_CONFIRM_SECONDS=180
TESLAMATE_ACCOUNT_SESSION_DAYS=30
```

不要把 `.env`、数据库备份或上面的 `$BACKUP_DIR` 提交到 Git。

## 四、切换端口并启动统一平台

先验证新 Compose。它必须只列出外部 PostgreSQL 连接，不能有 `database` 服务：

```bash
set -e
BACKUP_DIR="$(cat /opt/teslamate-upgrade-current.path)"
test -d "$BACKUP_DIR"
COMPOSE_FILE=docker-compose.1panel.yml

docker compose -f "$COMPOSE_FILE" config > /tmp/teslamate-compose-check.yml
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana config \
  > /tmp/teslamate-compose-legacy-check.yml
docker compose -f "$COMPOSE_FILE" config --services
grep -n '127.0.0.1:3000' /tmp/teslamate-compose-check.yml
EXPECTED_GRAFANA_VOLUME="$(cat "$BACKUP_DIR/grafana-volume.name")"
RESOLVED_GRAFANA_VOLUME="$(sed -n \
  '/^  teslamate-grafana-data:$/,/^  [^ ]/s/^    name: //p' \
  /tmp/teslamate-compose-legacy-check.yml)"
test "$RESOLVED_GRAFANA_VOLUME" = "$EXPECTED_GRAFANA_VOLUME"
docker volume inspect "$EXPECTED_GRAFANA_VOLUME" >/dev/null
if grep -n '4000:4000' /tmp/teslamate-compose-check.yml; then
  echo '检测到旧 4000 映射，停止升级'
  exit 1
fi
```

构建统一应用。此时旧容器仍在服务，不会提前中断：

```bash
TESLAMATE_REVISION="$(git rev-parse HEAD)" \
  docker compose -f "$COMPOSE_FILE" build --no-cache teslamate
```

旧 Grafana 占用宿主机 3000，必须先停止。停止后先通过 Docker API 把一致状态的
`/var/lib/grafana` 完整复制到备份目录；复制失败会恢复旧容器并中止，不会移除
数据卷：

```bash
GRAFANA_CONTAINER="$(docker compose -f "$COMPOSE_FILE" \
  --profile legacy-grafana ps -q grafana)"
test -n "$GRAFANA_CONTAINER"
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana stop grafana

mkdir -p "$BACKUP_DIR/grafana-data.before"
if ! docker cp "$GRAFANA_CONTAINER:/var/lib/grafana/." \
  "$BACKUP_DIR/grafana-data.before/"; then
  docker start "$GRAFANA_CONTAINER"
  echo 'Grafana 数据复制失败，已恢复旧 Grafana，停止升级'
  exit 1
fi
if [ ! -s "$BACKUP_DIR/grafana-data.before/grafana.db" ]; then
  docker start "$GRAFANA_CONTAINER"
  echo '备份中没有有效 grafana.db，已恢复旧 Grafana，停止升级'
  exit 1
fi

docker compose -f "$COMPOSE_FILE" --profile legacy-grafana rm -f grafana
docker volume inspect "$(cat "$BACKUP_DIR/grafana-volume.name")" >/dev/null
```

只重新创建应用和 MQTT；入口脚本会自动执行增量数据库迁移：

```bash
docker compose -f "$COMPOSE_FILE" up -d --force-recreate mosquitto teslamate
docker compose -f "$COMPOSE_FILE" ps
docker compose -f "$COMPOSE_FILE" logs --tail=200 teslamate
```

不要执行 `docker compose down -v`。

## 五、创建首个平台管理员

管理员命令可重复执行：邮箱已存在时会把该账号恢复为有效管理员并更新密码。密码通过临时环境变量传入，不会写进仓库或 shell 历史：

```bash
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

预期输出包含：

```text
Administrator ready: ...
```

登录 HTTPS 域名后，管理员应能看到全部现有车辆、历史行程、充电和电池趋势。Tesla 采集 token 已使用原 `ENCRYPTION_KEY` 从原数据库读取，不需要重新输入；若此前没有有效 token，再进入“系统管理 → Tesla 连接”。

## 六、自动与人工验证

### 容器与端口

```bash
docker compose -f "$COMPOSE_FILE" ps
curl -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3000/sign_in
curl -sS -o /dev/null -D - http://127.0.0.1:3000/ | sed -n '1,10p'
ss -ltn | grep -E '127\.0\.0\.1:(3000|4000)'
```

预期：

- `/sign_in` 返回 200；
- 未登录 `/` 返回 302 并跳转 `/sign_in`；
- 只有 `127.0.0.1:3000`，没有 4000；
- 默认 `ps` 中没有 Grafana；
- Nginx 原上游 `127.0.0.1:3000` 可直接显示平台登录页。

### 数据库与迁移

```bash
docker exec <PostgreSQL容器名> psql -U teslamate -d teslamate -Atc \
  "SELECT table_schema||'.'||table_name
   FROM information_schema.tables
   WHERE table_schema='private'
     AND table_name IN ('users','user_sessions','user_cars','vehicle_claims','audit_events')
   ORDER BY table_name;"

docker exec <PostgreSQL容器名> psql -U teslamate -d teslamate -Atc \
  "SELECT 'cars='||count(*) FROM cars
   UNION ALL SELECT 'drives='||count(*) FROM drives
   UNION ALL SELECT 'positions='||count(*) FROM positions
   UNION ALL SELECT 'charging_processes='||count(*) FROM charging_processes;" \
  | tee "$BACKUP_DIR/telemetry-counts.after.txt"
```

升级期间采集器可能继续新增少量记录，因此“after”应等于或大于“before”，不应减少。

### 权限隔离

人工执行一次最小验收：

1. 管理员登录，确认能选择全部车辆。
2. 在“用户与权限”中临时开启邀请注册，用一次性邀请码创建普通测试账号。
3. 测试账号首次登录必须显示“尚未绑定车辆”，不能枚举行程 URL 或 GPX。
4. 管理员为其中一辆车生成一次性认领码。
5. 测试账号兑换后只能看到该车；重复兑换相同认领码必须失败。
6. 管理员撤销车辆权限后，该账号刷新页面应立即失去访问。
7. 恢复先前的注册和邀请策略。验证旧页面、详情、CSV 与 GPX 均无法再读取被撤销车辆。

```bash
docker compose -f "$COMPOSE_FILE" up -d --force-recreate teslamate
```

## 七、旧 Grafana 管理员密码

统一平台不使用 Grafana 密码。若迁移期需要查看旧卷，先临时启动无宿主机端口的 profile，再重置：

```bash
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana up -d grafana
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana exec grafana \
  grafana cli admin reset-admin-password '新的强密码'
```

Grafana 13 当前镜像推荐的兼容命令路径仍是 `grafana cli admin reset-admin-password`。完成后停止并移除容器即可，不能删除卷：

```bash
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana stop grafana
docker compose -f "$COMPOSE_FILE" --profile legacy-grafana rm -f grafana
```

## 八、回滚（不删除任何卷）

应用回滚时优先恢复旧版本、密钥、网络和配置，保留数据库。跨越账号归属或平台架构变化时，请先在备份副本演练，并核对旧版本的管理员和车辆访问规则。

```bash
cd /opt/teslamate-cn
BACKUP_DIR="$(cat /opt/teslamate-upgrade-current.path)"
test -d "$BACKUP_DIR"
COMPOSE_FILE=docker-compose.1panel.yml

# 停止统一应用，保留所有卷和外部 PostgreSQL
docker compose -f "$COMPOSE_FILE" stop teslamate

OLD_COMMIT="$(cat "$BACKUP_DIR/old.commit")"
git switch --detach "$OLD_COMMIT"

# 恢复升级前的本地 Compose 与环境文件副本
cp -a "$BACKUP_DIR/docker-compose.1panel.before.yml" docker-compose.1panel.yml
cp -a "$BACKUP_DIR/env.before" .env

TESLAMATE_REVISION="$OLD_COMMIT" \
  docker compose -f docker-compose.1panel.yml up -d --build
```

此时会恢复旧的 Grafana 3000 和 TeslaMate 4000 行为；Nginx 仍指向 3000。
`grafana-volume.name` 中记录的原 Grafana 卷和 PostgreSQL 均未删除。

只有在数据库迁移本身异常且需要回到升级前的“完全一致状态”时，才考虑停止所有会写入数据库的 TeslaMate 实例并恢复 `$DB_BACKUP`。恢复备份会丢失备份后新增的遥测，必须由管理员单独确认，不能作为普通回滚步骤自动执行。

准备重试升级时：

```bash
git switch main
git pull --ff-only origin main
```

## 九、必须人工确认的事项

- 真实 PostgreSQL 容器名与用户是否为 `teslamate`；
- `DATABASE_HOST` 是否在 `PANEL_NETWORK` 上以同名网络别名可解析；
- 1Panel/Nginx 是否转发 WebSocket、`Host`、`X-Forwarded-Proto` 和 `X-Forwarded-For`；
- `CHECK_ORIGIN` 是否精确包含公网 HTTPS Origin；
- 首个管理员邮箱由谁保管，是否使用密码管理器中的独立强密码；
- 是否需要开放注册；若开放，是否接受当前版本尚无邮件验证/找回流程；
- OpenStreetMap 瓦片的外部请求是否符合你的轨迹隐私要求；
- `GRAFANA_VOLUME_NAME` 是否等于旧容器 `/var/lib/grafana` 的真实挂载卷；
- 旧 Grafana 卷需要保留多久以及是否已完成离线备份。

## 十、重启或容器重建后的连通性验证

Docker 的 `Up` 只表示入口进程仍在运行。若日志持续显示
`waiting for postgres`，采集器尚未启动，不能把它当作数据采集正常。
1Panel Compose 的应用健康检查同时检查 Web 监听和数据库 TCP 连接；它用于
显示就绪状态，不会自动修改网络，也不会仅因 `unhealthy` 重启容器。

```bash
docker compose -f docker-compose.1panel.yml ps
docker compose -f docker-compose.1panel.yml exec teslamate \\
  sh -c 'getent hosts "$DATABASE_HOST" && nc -z -w 2 "$DATABASE_HOST" "$DATABASE_PORT"'
docker compose -f docker-compose.1panel.yml logs --tail=50 teslamate
```

应用和外部 PostgreSQL 都必须在各自的 Compose 文件中声明同一个网络；
数据库地址应使用该网络上的持久服务名，不要固定容器 IP 或依赖手工补接的
网络别名。两侧都保留 `restart: always`，并确认 Docker 服务开机启动。
数据库启动较慢时，应用入口会等待连接可用，再执行迁移和启动 Web 与采集器；
迁移失败会退出并由 Docker 重试。重建应用后应恢复 `healthy`，历史记录行数
不应减少。TCP 健康检查不能替代数据库查询、Tesla Token 和实际采集状态验证。
