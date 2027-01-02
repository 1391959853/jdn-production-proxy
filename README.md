# JDN 节点（v3.1.0）

节点只通过一个部署脚本 [`install.sh`](install.sh) 安装：**一张物理网口 = 一个节点容器**
（容器名默认 `jdn-1`、`jdn-2`…），容器内出口网卡统一为 `jdn`。节点没有 WebUI、不发布
宿主机端口、不使用 host 网络和管理 bridge；中心经 OpenVPN 访问节点 8088/18089。

## 环境要求

- Linux `amd64` / `arm64` / `armv7`，已安装 Docker，使用 root 执行。
- 每节点建议至少 2 GB 内存（Chromium + OpenVPN + worker）。
- 一张 UP 且有 IPv4 地址的物理网口；节点需要 IPv4 联系中心，业务优先 IPv6。
- Windows 版见 [`README-WINDOWS.md`](README-WINDOWS.md)。

## 一键部署

安装命令由中心生成，用户在节点机直接粘贴执行。脚本自行探测网卡名、网段、网关、
局域网空闲 IP 和架构，并自动做基础镜像试拉、Alpine APK 源测速：

```bash
sudo sh install.sh \
  --center https://center.example \
  --repo https://github.com/<org>/jdn-production-proxy \
  --tag v3.1.0 \
  --enroll-token <一次性取配置凭据> \
  [--name jdn-1] [--node-name <显示名>] [--data-dir /var/lib/jdn] \
  [--iface enp2s0] [--ip 192.168.1.240] [--arch amd64|arm64|armv7]
```

- `--iface` 不传时自动探测物理网卡；有多张候选会列出并报错，不猜。每次命令只部署
  一张网口、一个容器；多网口主机对每张网口各执行一次（每容器一个 enroll 凭据）。
- 容器名默认按 `jdn-1`、`jdn-2`… 顺延；数据目录为 `<data-dir>/<容器名>`。已有身份/
  配置不会被覆盖，重复使用同名会拒绝。
- `--center` / `--repo` / `--tag` / `--enroll-token` 也可用环境变量
  `CENTER_API_BASE` / `NODE_REPO` / `NODE_TAG` / `ENROLL_TOKEN` 传入；架构默认按
  `uname -m` 探测，也可用 `--arch` / `JDN_ARCH` 指定。
- `--base`、`--apk-mirror` 可覆盖基础镜像和 APK 源；不传时基础镜像按候选顺序试拉，
  APK 源测速选最快。

### 脚本做了什么

1. 下载固定 tag 的节点仓库，校验 `bin/SHA256SUMS.txt`。
2. 选择基础镜像（能拉取即可，不测速）、测速选择 Alpine APK 源、构建节点镜像。
3. 创建独占的 Docker macvlan 网络（父接口 = 所选物理网口），容器内地址换成真实
   LAN 地址和网关；不使用 host 网络、不接管理 bridge。
4. 写入 `<数据目录>/enroll.json`（0600，不打印 token），启动容器。
5. 节点读取 enroll.json，用一次性凭据向中心取回预置的**加密配置**（含账号归属等
   全部信息），原子写盘成功后删除 enroll.json，再登记/心跳。
6. 可选安装宿主机看护（systemd timer）：容器退出拉起、IPv4 默认路由丢失修复、
   健康检查连续失败重启。
7. 任一步失败（包括容器启动失败或健康检查超时）时，自动清理本次新建的容器、
   macvlan 网络和数据目录，镜像保留；不会删除已有的节点容器/数据目录。数据目录含
   本次写入的 `enroll.json`，若一次性凭据已经被容器消费，重装前需向中心重新申请安装命令。

一次性 `enroll` 凭据只用于取配置；归属只来自中心加密配置里的
`owner_user_id` / `owner_name` 等字段。

## 保留的接口（兼容中心）

- 节点→中心：`POST /api/node/register`、`POST /api/node/heartbeat`（现有设备签名头）；
  心跳 `egress` 增加 `fallbackUsed`、`fallbackAt`。
- 中心→节点：`GET /healthz`、`GET /agent/status`、`POST /agent/provision`（Bearer）、
  `POST /agent/egress/probe`、`POST /agent/egress/rotate`、`POST /agent/upgrade`，
  同端口 forward CONNECT 与 `/browser`、`/browser/`。
- 签名 sidecar：`/v1/sign/call`、`/v1/sign/app-h5st`、`/v1/egress/ja4-request`、
  `/v1/jskey/refresh`、`/v1/browser/*`、`/v1/applegacy/*`、`/v1/upgrade`、`/healthz`。
- `/api/local/*` 与管理页面已删除；`/healthz`、`jdn status`、`/agent/storage` 保留，
  人工导入初始配置可用 `jdn provision <密文文件|->`。

`/agent/status` 的 `node.rotate` 始终输出 `mode: "macvlan"`、`ipv4_restore: true`。
旧节点继续用本机接口名 `mv0`（过渡期），新容器为 `jdn`。

## 流量与出口

- **业务流量**（转发、签名、JA4/h5st、换票、浏览器）只走节点本地出口 `jdn`：
  IPv6 优先，失败或没有 AAAA 时兜底节点 IPv4；IPv4 兜底会打标并随心跳上报，
  中心按节点每天最多发一次“无ipv6请检查”。
- 目标域名、IP、端口不做任何限制。
- 业务连接显式绑定出口网卡，不会经 VPN/tun 返回中心；中心不提供业务出口回退。
- 控制面登记/心跳/升级/OpenVPN 走现有通道；`/agent/status` 的出口探测保持双栈。

## 数据、升级与排查

```bash
docker ps
docker logs -f jdn-1
docker exec jdn-1 jdn status
```

- 数据在 `<data-dir>/<容器名>`（容器内 `/data`），包含设备身份、config.json、
  enroll.json（成功后删除）等。
- 升级经中心清单触发，由 `jdn-boot` 切换/回滚；换 IP 前后保存/恢复 IPv4 默认路由。
- 签名组件内嵌版本 0.5.5；节点在接入后自动用 Agent 凭据启动 sidecar，无需手工
  `JDN_SIGN_TOKEN`（显式 token 仍可通过环境变量覆盖）。
- 容器重建若遇 Chromium 单实例锁残留，`entrypoint.sh` 启动时会自动清理
  `/data/browser-profile/Singleton*`。
- 离线/健康说明：节点换 IP 后先验证中心可达；持续不可达由中心按心跳超时通知用户。

## 发布仓维护

- 发布物从上游 `节点/` 同步；同步前记录 `git rev-parse --short HEAD`、`VERSION` 和
  制品 SHA-256，不改写历史版本制品。流程与校验见 [`docs/release-sync.md`](docs/release-sync.md)。
- 部署与排障详述见 [`docs/node-deployment.md`](docs/node-deployment.md)。
- 提交、推送、打 tag 与更新中心升级清单由操作者决定；本仓库本地改动不等于已发布。
