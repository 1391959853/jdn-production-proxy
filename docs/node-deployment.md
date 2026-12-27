# JDN 节点使用说明

本节点部署包已经带好可执行文件，**不需要安装 Go，也不需要编译**。下面按“准备 → 部署 → 接入 → 日常维护 → 排障”说明。

## 1. 部署前准备

| 项目 | 要求 |
|---|---|
| 系统 | Linux（amd64、arm64 或 armv7；ARMv6 及以下不支持） |
| Docker | 已安装并能正常运行，部署时用 root 或 sudo |
| 网络 | 节点机器能访问外网，并和你的电脑/手机在同一内网 |
| 端口 | 节点使用 `8088`，供本机或内网浏览器打开配置页 |
| 内存 | **至少 2 GB**（Chromium + OpenVPN + worker 同时运行） |

不需要额外准备数据库、账号或密钥，所有信息在部署后按页面提示填写。

支持的 CPU 架构：

| `uname -m` | 使用制品 |
|---|---|
| `x86_64` | `bin/jdn-linux-amd64` |
| `aarch64` | `bin/jdn-linux-arm64` |
| `armv7l` / `armv7hf` / `armv8l` / `arm` | `bin/jdn-linux-armv7`（GOARM=7） |
| `armv6l` / `armv5*` / `armv4*` | 不支持，启动前明确报错 |

32 位 ARM 机器可在部署前先执行 `./build.sh --print-arch`，输出 `armv7` 表示受支持。

## 2. 部署方式

两种方式任选其一：compose 直接填（只需一个 compose 文件），或拉取仓库后一键部署。

### 2.1 方式一：compose 直接填

把仓库根目录 `compose.yaml` 的内容整体粘进 Compose 项目的 YAML 输入框；在节点机器上进入仓库目录后直接执行：

```bash
sudo docker compose up -d
```

`compose.yaml` 内联了 Dockerfile，构建时通过仓库链接（默认经 `ghproxy.q114.top`，可用 `JDN_REPO` 覆盖）下载 `v3.0.3` 发布包，取出 amd64/arm64/armv7 三套 `bin/jdn-linux-<arch>`、`bin/jdn-boot-linux-<arch>`、`arch-exec.sh` 和 `entrypoint.sh` 打进镜像。镜像同时含三套二进制，容器启动时由 `jdn-arch` 按 `uname -m` 自动选择，不依赖 `TARGETARCH`。要求 Docker Compose v2.17+、能访问仓库链接；基础镜像默认走国内 IPv4 镜像 `docker.m.daocloud.io/library/alpine:3.20`（可用 `BASE=...` 换成本机已有或其他可用镜像）；apk 包源默认华为云 `mirrors.huaweicloud.com`（可用 `APK_MIRROR=...` 换其他 Alpine 镜像域名）。如果节点机器上的构建目录里也有仓库的 `bin/`、`arch-exec.sh` 和 `entrypoint.sh`，构建会直接使用本地文件，不再下载发布包；只粘贴 compose 文件时才会从仓库链接下载，下载带重试并会回退 GitHub 直连。部署后打开 `http://<节点机器IP>:8088`。

### 2.2 方式二：拉取仓库后一键部署

在节点机器上直接执行（下载、进入目录、部署一条命令完成）：

命令中的 `https://ghproxy.q114.top/` 是 GitHub 代理前缀；能直连 GitHub 时去掉前缀，或换成其他可用的 GitHub 加速前缀。

```bash
git clone --depth 1 https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy.git && cd jdn-production-proxy && sudo ./deploy.sh
```

不用 git，也可以直接下载 main 分支压缩包并部署：

```bash
curl -fsSL https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy/archive/refs/heads/main.tar.gz | tar xz && cd jdn-production-proxy-main && sudo ./deploy.sh
```

已经手动把整个目录传到节点机器上时，进入目录后执行：

```bash
sudo ./deploy.sh
```

脚本会自动完成：检测网卡 → 选一个空闲 IP → 构建镜像 → 启动容器 → 打印配置页地址。

看到类似输出即部署成功：

```
http://192.168.1.253:8088
```

### 2.3 常用参数（方式二）

```bash
sudo ./deploy.sh --iface eth0            # 指定网卡
sudo ./deploy.sh --ip 192.168.1.200      # 指定出口 IP
sudo ./deploy.sh --down                  # 停止并移除容器（数据保留）
```

只想构建镜像、暂不启动时用：

```bash
sudo ./build.sh
```

### 2.4 可选部署模式

- **多网口多容器**：一台机器运行 A、B 两个节点容器，分别从两张物理网卡出网。执行 `sudo ./deploy.sh --multi`；缺少 `JDN_SIGN_TOKEN` 时会自动生成并写入 `.env`，脚本会自动探测默认路由网卡和另一张已启用且有 IPv4 的物理网卡。`--iface-a`、`--iface-b`、`--ip-a`、`--ip-b` 可覆盖自动选择。停止用 `sudo ./deploy.sh --multi --down`。
- **单容器多网口**：`sudo docker compose -f compose.multi-nic.yaml up -d --build`。使用 host 网络，自动探测宿主物理网卡供签名 sidecar 按账号选择出口。
- 多网口多容器与默认单容器使用同一组宿主端口，不要同时启动。

### 2.5 本地签名 sidecar

3.0.3 起签名源码内嵌在 `jdn` 二进制中。设置 `JDN_SIGN_TOKEN` 后，worker 会把签名源码释放到 `/data/signing` 并在 `18089` 启动，接口使用 Bearer 鉴权；不设置 token 时普通节点功能不受影响，sidecar 会跳过启动。用 `./deploy.sh` 或 `./deploy.sh --multi` 时，若 `.env` 中没有 token 会自动生成并写回 `.env`（不打印明文）；直接 `docker compose` 部署需自行设置。

## 3. 启动后接入中心

1. 浏览器打开终端打印的地址（`http://<节点IP>:8088`），记下页面上的**设备码**和**设备公钥**。
2. 到 JDN 用户端提交节点申请，填上设备码和公钥，得到**密文配置**。
3. 把密文配置粘贴回节点配置页并保存。节点会自动连上中心，状态变为在线。
4. 管理员把 CK 绑定到这台节点后，任务就可以在这台节点上排队运行。

> `8088` 页面没有登录验证，只在本机或内网使用，**不要映射到公网**。

## 4. 日常维护

```bash
docker ps                       # 查看容器是否在运行
docker logs -f jdn-node         # 查看日志（Ctrl+C 退出）
curl -fsS http://127.0.0.1:8088/healthz   # 健康检查，返回 ok 即正常
docker exec jdn-node /usr/local/bin/jdn status   # 查看节点内部状态
```

- **重启**：`docker restart jdn-node`；机器重启后容器会自动启动。
- **停止**：`sudo ./deploy.sh --down`（数据保留，重新部署后不需要重新接入）。
- **更新**：替换为新目录后重新执行 `sudo ./deploy.sh`，`jdn-data` 卷里的数据会保留。
- **数据**：节点数据保存在 Docker 卷 `jdn-data`（容器内 `/data`），删除容器不影响数据。
- **换出口 IPv6（2.1.5+）**：节点需以 `mv0`（macvlan）为业务出口并拿到 IPv6。脚本命中 403/火爆时，中心 Runner 会调用节点的 `POST /agent/egress/rotate`，节点切换 `mv0` 的 MAC 让路由器重新下发 IPv6，等待新地址（最长 20 秒）并立即重测出口；失败会自动回滚旧 MAC。接口用节点 Agent 凭据鉴权，进程内 30 秒冷却。查看 `/api/local/status` 的 `node.rotate`（`ready`/`iface`/`mac`/`last_error`）；`ready=false` 或返回 503 表示节点没走 `mv0` 出口，脚本会退回原节点重试。

## 4.1 节点 3.0 基座

- 容器 PID1 是稳定启动器 `jdn-boot`，不参与一键升级；实际业务进程是 `/data/bin/current/jdn serve`。
- 首次部署 3.0 仍需手动执行一次 `sudo ./deploy.sh`（或 compose 重建）；之后升级只替换 worker，不重建镜像与容器，`/data` 身份、配置与浏览器登录态保留。
- 版本目录 `/data/bin/versions/<version>-<sha12>/`，`current` / `previous` 原子切换；新版本连续 2 次启动失败自动回滚，运行期健康检查失败只重启当前版本。
- `POST /agent/upgrade` 使用节点 Agent 凭据，只接受中心 `api_base_url` 同源的 `/api/node-upgrade/artifact/<version>/<arch>`；暂存后 worker 以退出码 `75` 退出，由 `jdn-boot` 切换并重启。3.0 基座暂未启用 Ed25519 清单签名。
- 平台仍可按原约定分别升级 worker 与签名组件；签名组件保持 0.4.5 版本。

## 5. 出问题怎么办

| 现象 | 处理 |
|---|---|
| 提示 `没装 docker` 或 `docker 不可用` | 安装并启动 Docker，命令前加 `sudo` |
| 自动选 IP 失败 | 加 `--ip <一个空闲地址>` 手动指定 |
| 提示找不到网卡 | 加 `--iface <网卡名>`，网卡名用 `ip link` 查看 |
| 32 位 ARM 机器提示架构不支持 | 先执行 `./build.sh --print-arch`；只有 `armv7` 可用，`armv6l` 及以下需换 ARMv7+ 设备或 64 位系统 |
| 页面打不开 | 先看 `docker ps` 里 `jdn-node` 是否在运行，再看 `docker logs jdn-node` |
| 节点显示离线 | 检查节点机器能否访问外网、配置页里粘贴的密文是否正确 |
| 容器启动后马上退出 | 看 `docker logs jdn-node` 里的报错信息 |
| 构建时报 `docker/dockerfile:1.7 ... 401 Unauthorized` | 旧 Dockerfile 的 `# syntax` 指令会拉取前端镜像；使用当前目录的 Dockerfile（已移除该指令）重试 |
| 拉取基础镜像失败（`401 Unauthorized`、IPv6 `connection reset` 等） | 默认基础镜像为国内 IPv4 镜像 `docker.m.daocloud.io/library/alpine:3.20`；仍失败时用 `BASE=<可用镜像>` 指定本机已有或可访问的镜像 |
| 构建时 apk 拉包很慢、超时或失败 | 默认已切到 `mirrors.huaweicloud.com`（chromium 包约 113 MB，需要下载一会儿）；仍慢或失败时用 `APK_MIRROR=<Alpine 镜像域名>` 换源，或检查节点到该镜像源的网络（可换 `BASE` 用其他基础镜像） |
| 构建停在第 7 步或提示下载发布包失败 | 构建目录有 `bin/` 和 `entrypoint.sh` 时会直接用本地文件；只粘贴 compose 时需要能访问 `JDN_REPO`，可用 `JDN_REPO=<可用的 GitHub 代理前缀>` 换源。下载已带重试、完整性校验和 GitHub 直连回退 |
| 签名 sidecar 没启动 | 一键脚本部署检查 `.env` 中的 `JDN_SIGN_TOKEN`（首次运行会自动生成）；直接 compose 检查环境变量 |
| `./deploy.sh` 报 `Permission denied`，或 `sh deploy.sh --multi` 提示缺少 `build-multi.sh` | git/zip 解包丢失执行位：`chmod +x *.sh bin/jdn-linux-* bin/jdn-boot-linux-*`，或直接 `sudo sh ./deploy.sh --multi`；脚本也会在启动时自动补执行位 |
| 容器重建后浏览器反复报 `profile appears to be in use ... on another computer`，健康检查失败 | 旧容器的 Chromium 单实例锁留在数据卷：新版 `entrypoint.sh` 启动时会自动清理 `/data/browser-profile/Singleton*`；旧镜像可 `docker exec <容器> sh -c 'rm -f /data/browser-profile/Singleton*'` 后重试 |
| 曾用 3.0.3 bridge 引导的测试节点重部署 3.0.3 后 18089 起不来 | 数据卷里的 bridge worker 也报 3.0.3，`jdn-boot` 不会替换同版本；新版 `entrypoint.sh` 会发现“版本相同、二进制不同”并移除 `/data/bin/current`，让 `jdn-boot` 重新导入镜像内正式 worker |

如果日志里没有线索，把 `docker logs jdn-node` 的输出发给管理员排查。

## 6. 注意事项

- 节点容器需要 `--network host` 和 `--privileged`，这是节点正常工作的前提。
- 节点只负责网络转发和浏览器，不保存你的京东账号 Cookie；Cookie 由中心管理。
- 节点转发代理默认只允许换票与出口探针的 7 个 HTTPS 目标，其他目标返回 403；确需其他目标时可用环境变量 `JDN_FORWARD_ALLOWLIST`（逗号分隔 `host:port`）覆盖。
- 节点数据卷 `jdn-data` 里保存的是本机设备身份和节点配置，请不要随意删除或外传。
- 更多部署方式（如方式二一键部署）见项目根目录的 `README.md`。
