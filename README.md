# JDN 节点（正式版 v3.0.9）

节点部署包，自带可执行文件，无需安装 Go 或编译。默认部署是**单容器单网口**，部署后通过
`http://<节点IP>:8088` 接入中心。

3.0.9 起节点默认禁止生成 core dump（`RLIMIT_CORE=0`，可在 `.env` 用
`JDN_CORE_LIMIT_MB` 覆盖），
启动时清理历史 core 文件；新增 `GET /agent/storage`（节点 Agent 凭据）上报数据目录和
容器根文件系统容量/占用，便于核对 arm64 节点 eMMC 水位。

中心升级清单当前签名包为 0.5.3；3.0.9 worker 二进制内嵌签名组件 0.4.9，节点空闲时
会单独升级。0.5.3 修复清理未确认的浏览器会话导致节点永久拒绝新会话的问题：
清理失败按 5/10/20/40/60 秒退避自动重试，guard 超时或异常退出后由 sidecar 接管
清理残留进程，关闭超时默认提高到 15 秒。

## 环境要求

- Linux `amd64` / `arm64` / `armv7`，已安装 Docker；最低 2 GB 内存。
- Windows 版见 [`README-WINDOWS.md`](README-WINDOWS.md)。
- 签名 sidecar 源码已内嵌在二进制中；worker 3.0.5+ 在未设置 `JDN_SIGN_TOKEN` 时
  自动复用节点 Agent 凭据，启动并监听 `18089`。3.0.9 会在旧镜像缺
  `python3`/Node/Xvfb 时后台用 `apk` 补齐签名运行时。

## 辅助脚本红线（3.0.7 起）

签名、换票、CK/出口探测、浏览器签名等辅助脚本与 sidecar **只在节点运行**。
中心只执行调度与业务主脚本；节点缺失、配置缺失、版本不匹配或不可达时一律硬失败，
没有中心本地实现、旧路径、兼容开关或降级。

- worker 3.0.7+ 提供 `POST /agent/egress/probe`，由节点本机并发测公网 IPv4/IPv6；
  中心 API 只调用该接口，不再执行 `node_egress_probe.py`。
- 签名 sidecar 提供 `POST /v1/jskey/refresh`，CK 提交校验只在节点换票；当前中心
  签名包 0.5.3 提供会话 guard、租约生命周期与清理失败自动恢复。
- 中心自动把节点校到清单匹配版本：低于匹配版本自动升级，等待升级的 pending
  批次不算运行中；高版本不匹配或升级失败时任务失败。

## 默认部署：单容器单网口

### 方式一：Compose

把 [`compose.yaml`](compose.yaml) 的内容复制到 Compose 项目的 YAML 输入框，或保存后执行：

```bash
sudo docker compose up -d
```

要求 Docker Compose v2.17+，构建时能拉取基础镜像和 v3.0.9 发布包。镜像默认走国内源；
直接 compose 时签名 sidecar 也会由 worker 用节点 Agent 凭据自动启动；`JDN_SIGN_TOKEN`
仅用于显式固定令牌或多容器签名节点。

### 方式二：一键部署

```bash
git clone --depth 1 https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy.git \
  && cd jdn-production-proxy \
  && sudo ./deploy.sh
```

没有 git 时可用压缩包：

```bash
curl -fsSL https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy/archive/refs/heads/main.tar.gz \
  | tar xz && cd jdn-production-proxy-main && sudo ./deploy.sh
```

签名令牌不用手工填写：首次执行 `sudo ./deploy.sh` 时会自动生成 `JDN_SIGN_TOKEN` 并写入
`.env`。

常用参数：

```bash
sudo ./deploy.sh --iface eth0 --ip 192.168.1.200   # 指定网卡 / 出口 IP
sudo ./deploy.sh --down                            # 停止并移除容器，保留数据
```

## 可选：多网口多容器

一台机器要同时运行两个节点时用这个模式：**A、B 各是一个独立节点容器，分别从两张物理
网卡出网**，在平台里显示为两个节点。只需要一个节点时不用看这一节。

首次执行会自动生成签名令牌并写入 `.env`，无需手工填写；worker 3.0.5+ 即使留空也会
用节点 Agent 凭据启动。需要固定令牌时，可先复制
`.env.example` 为 `.env` 并填写：

```dotenv
JDN_SIGN_TOKEN=<签名 sidecar 的访问令牌；留空则首次运行自动生成>
```

然后运行：

```bash
sudo ./deploy.sh --multi
sudo ./deploy.sh --multi --down   # 停止并移除，保留数据
```

脚本会自动查找两张已启用且带 IPv4 地址的物理网卡：A 用默认路由网卡，B 用另一张，并打印
实际选中的网卡名。只有自动选择不合适时，才需要设置 `NODE_A_IFACE` / `NODE_B_IFACE`，或
加 `--iface-a` / `--iface-b`。机器上只有一张网卡时不能开这个模式，用默认单容器部署即可。

默认宿主端口 A 为 `8088` / `18089`，B 为 `8089` / `18090`。建议至少 8 GB 内存；不要与
默认单容器部署同时启动。

## 可选：单容器多网口

```bash
sudo docker compose -f compose.multi-nic.yaml up -d --build
```

使用 host 网络，自动探测宿主机物理网卡供签名 sidecar 按账号选择出口。可用
`JDN_MULTI_IFACES` 指定网卡、`JDN_MULTI_EXCLUDE_IFACES` 排除网卡。非默认网卡若没有
默认网关，还需在宿主机配置策略路由。

## 接入中心

部署完成后打开 `http://<节点IP>:8088`：

1. 复制页面显示的设备码和设备公钥。
2. 到 JDN 用户端提交节点申请，取得密文配置。
3. 把密文粘贴回节点页面保存，状态变为在线后即可绑定 CK。

`8088` 只供本机或内网使用，不要暴露到公网。

## 数据与升级

- 默认单容器数据在 Docker 卷 `jdn-data`（容器内 `/data`），`--down` 不删除数据。
- 容器自动重启；升级只替换 worker，不重建镜像，保留 `/data` 中的身份和配置。
- 升级失败自动回滚；状态和版本目录都在 `/data` 下。
- 签名 sidecar 由 worker 托管，接口使用 Bearer 鉴权；3.0.9 二进制内嵌 0.4.9，
  中心当前签名包为 0.5.3，节点空闲时会单独升级；
  普通节点使用节点 Agent 凭据，A/B 测试节点仍按 `JDN_SIGN_NODE_TEST_ENDPOINTS` 使用
  显式签名 token 和物理网卡。
- 3.0.9 起默认不写 core dump，并在 worker 启动时清理历史 core；`GET /agent/storage`
  返回 `/data` 与容器根文件系统的容量/占用，供中心核对磁盘水位。

## 常用排查

```bash
docker ps
docker logs -f jdn-node
curl -fsS http://127.0.0.1:8088/healthz
```

- 页面打不开：确认容器在运行，查看日志。
- 自动选 IP 失败：加 `--ip <空闲地址>`。
- 构建慢或下载失败：用 `BASE=<镜像>`、`APK_MIRROR=<Alpine源>`、`JDN_REPO=<仓库地址>` 覆盖。
- 签名 sidecar 没启动：3.0.5+ 未设置 token 时看节点 `/agent/status` 的 `signing`；
  3.0.9 运行在旧镜像上时会自动用 `apk` 补 `python3`/Node/Xvfb。显式 token 部署时再检查 `.env`。
- 执行 `./deploy.sh` 报 `Permission denied`，或 `sh deploy.sh --multi` 提示缺少 `build-multi.sh`：文件执行位丢失。执行 `chmod +x *.sh bin/jdn-linux-* bin/jdn-boot-linux-*`，或直接用 `sudo sh ./deploy.sh --multi`。
- 重建/重拉容器后浏览器反复报 `profile appears to be in use ... on another computer`：旧 Chromium 单实例锁残留；新版 `entrypoint.sh` 启动时会自动清理 `browser-profile/Singleton*`，旧镜像可手动执行 `docker exec <容器> rm -f /data/browser-profile/Singleton*` 后重启。
- 使用过旧 bridge 测试版本的节点、重部署后签名 `18089` 不启动：新版 `entrypoint.sh` 会按二进制哈希改用镜像内 worker；旧镜像也可删除 `/data/bin/current` 后重启。
- 32 位 ARM：先执行 `./build.sh --print-arch`，应输出 `armv7`。

## 发布仓维护

本目录是节点正式发布仓库。上游节点源码更新后，需要按
[`docs/release-sync.md`](docs/release-sync.md) 同步三架构制品、清单、签名包与版本号，
并执行其中的发布前验证。只改 `VERSION` 或只替换 `bin/` 都不算完成同步。
