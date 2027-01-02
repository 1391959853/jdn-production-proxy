# JDN 节点使用说明（3.1.0 / 当前签名包 0.5.5）

本节点部署包自带 Linux 三架构可执行文件，**不需要安装 Go，也不需要编译**。
部署入口只有根目录的 [`install.sh`](../install.sh)：一张物理网口 = 一个节点容器
（默认 `jdn-1`、`jdn-2`…），容器内出口网卡统一为 `jdn`（旧 `mv0` 过渡保留），
没有 WebUI、没有 host 网络/管理 bridge、没有宿主机发布端口；中心经 OpenVPN
访问节点 8088/18089。

## 1. 部署前准备

| 项目 | 要求 |
|---|---|
| 系统 | Linux（amd64、arm64 或 armv7；ARMv6 及以下不支持） |
| Docker | 已安装并能正常运行，使用 root 或 sudo |
| 网络 | 节点机器能访问外网，并能访问中心 API |
| 网卡 | 至少一张已 UP 且有 IPv4 的物理网口（一张网口一个容器） |
| 内存 | 每节点至少 2 GB（Chromium + OpenVPN + worker） |

不需要手工准备签名令牌或页面密钥。32 位 ARM（`armv6l` 及以下）不支持。
Windows 版（amd64/386）见 [`README-WINDOWS.md`](../README-WINDOWS.md)；3.1.0 已重建两个 zip，
仍为手动安装，不进入 Linux 自动升级清单。

## 2. 部署

安装命令由中心生成，在节点机器直接粘贴执行（可加 `sudo`；脚本会自动探测）：

```bash
sudo sh install.sh \
  --center https://center.example \
  --repo https://github.com/<org>/jdn-production-proxy \
  --tag v3.1.0 \
  --enroll-token <一次性取配置凭据> \
  [--name jdn-1] [--node-name <显示名>] [--data-dir /var/lib/jdn] \
  [--iface enp2s0] [--ip 192.168.1.240] [--arch amd64|arm64|armv7]
```

- `--iface` 不传自动探测可用物理网卡；多张候选会列出并报错，不猜。
- `--ip` 不传时在网段内从尾部找空闲地址（ARP/ping 探测），需要 `arping` 或 `ping`。
- 容器名默认 `jdn-1`、`jdn-2`… 顺延；数据目录为 `<data-dir>/<容器名>`。
- 已有容器/身份/配置不会被覆盖；重复使用同名会拒绝。
- 环境变量 `CENTER_API_BASE`、`NODE_REPO`、`NODE_TAG`、`ENROLL_TOKEN`、`JDN_ARCH` 可替代对应参数；架构默认按 `uname -m` 探测。
- 多网口主机对每张物理网口各执行一次安装命令（每容器一个 enroll 凭据），
  不存在单容器多网口部署。

### 脚本行为

1. 下载固定 tag（也支持 40 位 commit）的节点仓库，校验 `bin/SHA256SUMS.txt`。
2. 基础镜像按候选顺序试拉（不测速）；Alpine APK 源测速选最快；构建节点镜像。
3. 创建独占 Docker macvlan 网络（父接口 = 所选物理网口），容器的占位地址在容器内
   替换成真实 LAN IP/网关；不接 host 网络、不接管理 bridge。
4. 写入 `<data-dir>/<容器名>/enroll.json`（0600，不打印 token），启动容器。
5. 节点读取 enroll.json，用一次性凭据取回中心预置的**加密配置**（含账号归属等
   全部信息），原子写盘成功后删除 enroll.json，再登记/心跳。
6. 可选安装宿主机 systemd 看护：容器退出拉起、IPv4 默认路由丢失修复、健康检查
   连续失败重启。

一次性 enroll 凭据只用于领取配置；归属来自中心加密配置的
`owner_user_id` / `owner_name` 等字段。

## 3. 启动与接入

```bash
docker ps
docker logs -f jdn-1
docker exec jdn-1 jdn status
docker exec jdn-1 sh -c 'curl -fsS http://127.0.0.1:8088/healthz'
```

没有本机配置页。节点启动后自动 enroll；如 enroll 接口暂不可用/需要人工导入初始配置，
可把中心生成的加密配置用 CLI 导入：

```bash
docker exec -i jdn-1 jdn provision - < /path/to/ciphertext
```

`/api/local/*` 与本机 WebUI 已删除；`/healthz`、`jdn status`、`/agent/storage` 保留。

## 4. 日常维护

- **数据**：`<data-dir>/<容器名>`（容器内 `/data`），包含设备身份、`config.json`、
  `enroll.json`（成功后删除）等；不要随意删除或外传。
- **重启/停止**：`docker restart jdn-1`；容器带 `--restart unless-stopped`，开机自启。
  停止用 `docker stop jdn-1`。
- **升级**：中心调用 `POST /agent/upgrade`，由 `jdn-boot` 切换/回滚 worker；
  容器内身份、配置与浏览器登录态保留。
- **签名组件**：内嵌 0.5.5；节点接入后自动复用 Agent 凭据启动，无需手工
  `JDN_SIGN_TOKEN`。仍可通过 `/v1/upgrade` 单独升级，版本以 `/healthz` 为准。

### 4.1 节点基座

- 容器 PID1 是 `jdn-boot`，worker 是 `/data/bin/current/jdn serve`；版本目录
  `/data/bin/versions/<version>-<sha12>/`，`current`/`previous` 原子切换，连续启动失败
  自动回滚。
- 节点用设备签名头 + Agent Bearer 做 register/heartbeat；`vpn_ip` 必须与登记一致。
- `GET /healthz`、`GET /agent/status`、`/agent/storage`、`/agent/egress/probe`、
  `/agent/egress/rotate`、`/agent/upgrade`、`/agent/provision` 保持不变。

### 4.2 出口与换 IP

- 业务流量（转发、签名、JA4/h5st、换票、浏览器）只走节点本地 `jdn` 出口：
  IPv6 优先，失败或没有 AAAA 时兜底节点 IPv4。兜底打标并随心跳上报
  `egress.fallbackUsed`/`fallbackAt`；中心按节点每天最多发一次“无ipv6请检查”。
- 目标域名、IP、端口不设限制；业务连接绑定出口网卡，不经 VPN/tun 返回中心。
- 换 IP：节点切换 `jdn`/旧 `mv0` 的 MAC 触发新 IPv6；down 前保存 IPv4 默认路由，
  up 后先恢复 IPv4 默认路由再等 IPv6；换完立即做一次中心可达性验证。失败自动回滚。
  接口 `POST /agent/egress/rotate` 由节点 Agent 凭据鉴权，冷却 30 秒。
- `/agent/status` 的 `node.rotate` 始终输出 `mode: "macvlan"`、`ipv4_restore: true`；
  旧节点过渡期 `iface` 可能为 `mv0`。

### 4.3 core 文件与磁盘水位

- worker 与 `jdn-boot` 把 `RLIMIT_CORE` 设为 0（可用 `JDN_CORE_LIMIT_MB` 覆盖），
  启动时清理历史 core；`/agent/storage` 返回 `/data` 与根文件系统容量/占用。

## 5. 辅助脚本只在节点运行

签名、换票、CK/出口探测、浏览器签名等辅助脚本与 sidecar 只在节点运行。中心只跑
调度、API 与业务主脚本；节点缺失、配置缺失、版本不匹配或不可达时一律硬失败，
没有中心本地实现、旧路径、兼容开关或降级。

## 6. 出问题怎么办

| 现象 | 处理 |
|---|---|
| 提示无 Docker 或 Docker 不可用 | 启动 Docker，用 root/sudo 执行 |
| 自动选 IP 失败 | 用 `--ip <空闲地址>` 指定；确保已安装 arping 或 ping |
| 找不到/多张网卡 | 用 `--iface <物理网卡>` 指定；`ip link` 查看 |
| 容器启动后马上退出 | `docker logs --tail 100 jdn-1` |
| 节点一直未登记 | 检查中心可达、`enroll.json` 权限 0600、一次性凭据是否过期/已被使用 |
| 签名 sidecar 没启动 | 接入成功后等待 2 秒；`/agent/status` 看 `signing`；`docker logs` 查错 |
| 换 IP 后离线 | 确认 IPv4 默认路由恢复/网关；宿主机看护会修复路由；查看 `rotate.last_error` |
| 基础镜像拉取失败 | 用 `--base <可达镜像>`；APK 源用 `--apk-mirror` |
| 浏览器报 profile in use | `entrypoint.sh` 启动时会清理 `/data/browser-profile/Singleton*` |
| 节点版本过低/过高 | 看中心清单与 `/healthz`；不能降级，升级失败按中心策略失败 |

## 7. 注意事项

- 节点容器不使用 host 网络/管理 bridge，不发布宿主机端口；macvlan 是节点唯一出口。
- 节点不保存京东账号 Cookie；Cookie 由中心管理。
- 业务请求不再有域名/端口白名单；请勿把节点 8088/18089 直接暴露公网。
- 发布仓 Windows 3.1.0 已重建为 amd64/386 两个 zip；历史 3.0.3 包保留原名，Windows 不进入 Linux 自动升级清单。
- 更多发布仓维护说明见 [`release-sync.md`](release-sync.md)。
