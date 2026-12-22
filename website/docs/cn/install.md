---
title: 安装与升级
description: 判断现有部署类型，保留原有数据和密钥，验证统一平台的启动与采集。
pagination_next: null
---

特友会将登录、采集、车辆权限、轨迹和统计放在一个应用中。默认只发布 `127.0.0.1:3000`。公网访问需配置 HTTPS 反向代理并支持 WebSocket。5.0.6 单镜像内含应用、签名代理、遥测接收器和内部 MQTT。PostgreSQL 继续使用现有实例。

## 已使用 5.0 单镜像

先保存部署目录、Fleet 配置、证书和密钥。升级前核对所下载镜像的 SHA-256 校验值。若部署目录是 `/opt/teslamate-cn`，镜像包保存在 `/root/teslamate.tar.gz`，可执行以下命令。

```bash
cd /opt/teslamate-cn
./teslamate-v5 config --quiet
./teslamate-v5 update /root/teslamate.tar.gz
./teslamate-v5 ps
```

更新脚本会备份数据库、检查备份可读性并等待应用恢复健康。保留原有 `ENCRYPTION_KEY`、`SECRET_KEY_BASE` 和 `SIGNING_SALT`。5.0.6 继续读取原加密格式，新增温度、电压和胎压历史表与索引。为备份、镜像和索引构建预留空间。启动后用原账号核对车辆权限、旧行程和[历史曲线](guide.mdx#signals)。

## 旧系统迁移

1. 从仓库读取与目标版本匹配的 `UPGRADE.zh-CN.md` 和 `deployment/single/README.md`。若 3000 端口仍是 Grafana，先按双端口步骤确认外部数据库和数据卷。
2. 保存原镜像与版本，备份数据库、配置、挂载和密钥。在隔离环境中恢复并核对原车、授权、位置、行程、充电和账号。
3. 切换前停止原应用和旧接收器。只让一个应用执行迁移，避免两套采集器同时读取车辆。新实例沿用原数据库与密钥，保留原数据卷。
4. Web 反向代理继续指向 `http://127.0.0.1:3000`。Fleet Telemetry 另需独立的 TCP 8444 入口和双向 TLS。请勿把数据库、内部 MQTT 或签名代理暴露到公网。

## 首次安装

准备 PostgreSQL、独立的随机密钥和 HTTPS 域名，按仓库 `deployment/single/README.md` 配置单镜像部署。需要车辆遥测时参考 `deployment/fleet-telemetry/README.md` 配置官方应用、回调地址、证书和消息权限。保密配置文件权限应为 `600`。备份与密钥应分开保管。

按根目录 README 中的命令创建首个管理员，访问站点的 `/sign_in`。在「Tesla 连接」核对官网账号授权，再到「车辆中心」确认绑定。车辆钥匙配对和账号授权分别生效。
