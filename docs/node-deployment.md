# JDN 节点使用说明（3.0.9 / 当前签名包 0.5.3）

本节点部署包自带 Linux 三架构可执行文件，**不需要安装 Go，也不需要编译**。下面按
「准备 → 部署 → 接入 → 日常维护 → 升级 → 排障」说明；更短的部署入口见仓库
[`README.md`](../README.md)。

## 1. 部署前准备

| 项目 | 要求 |
|---|---|
| 系统 | Linux（amd64、arm64 或 armv7；ARMv6 及以下不支持） |
| Docker | 已安装并能正常运行，部署时用 root 或 sudo |
| 网络 | 节点机器能访问外网，并和你的电脑/手机在同一内网 |
| 端口 | 节点使用 `8088`，供本机或内网浏览器打开配置页 |
| 内存 | **至少 2 GB**（Chromium + OpenVPN + worker 同时运行）；多节点容器建议至少 8 GB |

不需要额外准备数据库、账号或密钥，所有信息在部署后按页面提示填写。

支持的 CPU 架构：

| `uname -m` | 使用制品 |
|---|---|
| `x86_64` | `bin/jdn-linux-amd64` |
| `aarch64` | `bin/jdn-linux-arm64` |
| `armv7l` / `armv7hf` / `armv8l` / `arm` | `bin/jdn-linux-armv7`（GOARM=7） |
| `armv6l` / `armv5*` / `armv4*` | 不支持，启动前明确报错 |

32 位 ARM 机器可在部署前先执行 `./build.sh --print-arch`，输出 `armv7` 表示受支持。
Windows 程序见 [`README-WINDOWS.md`](../README-WINDOWS.md)；当前 3.0.9 发布只重建了
Linux 三架构 worker，Windows 旧包不是 3.0.9。

## 2. 部署方式

两种方式任选其一：compose 直接填（只需要一个 compose 文件），或拉取仓库后一键部署。

### 2.1 方式一：compose 直接填

把仓库根目录 `compose.yaml` 的内容整体粘进 Compose 项目的 YAML 输入框；在节点机器上
进入仓库目录后直接执行：

```bash
sudo docker compose up -d
```

`compose.yaml` 内联了 Dockerfile，构建时通过仓库链接（默认经 `ghproxy.q114.top`，可用
`JDN_REPO` 覆盖）下载 **v3.0.9 发布标签包**，取出 amd64/arm64/armv7 三套
`bin/jdn-linux-<arch>`、`bin/jdn-boot-linux-<arch>`、`arch-exec.sh` 和 `entrypoint.sh`
打进镜像。镜像同时含三套二进制，容器启动时由 `jdn-arch` 按 `uname -m` 自动选择，不依赖
`TARGETARCH`。

要求 Docker Compose v2.17+、能访问仓库链接，并且远端已有 `v3.0.9` 标签；本地只同步文件
但未提交/推送/打标签时，方式一仍会下载失败，应先完成正式发布。基础镜像默认走国内 IPv4
镜像 `docker.m.daocloud.io/library/alpine:3.20`（可用 `BASE=...` 换）；apk 包源默认华为云
`mirrors.huaweicloud.com`（可用 `APK_MIRROR=...` 换）。

如果节点机器上的构建目录里也有仓库的 `bin/`、`arch-exec.sh` 和 `entrypoint.sh`，构建会
直接使用本地文件，不再下载发布包；只粘贴 compose 文件时才会从仓库链接下载，下载带重试
并会回退 GitHub 直连。部署后打开 `http://<节点机器IP>:8088`。

### 2.2 方式二：拉取仓库后一键部署

在节点机器上直接执行（下载、进入目录、部署一条命令完成）：

命令中的 `https://ghproxy.q114.top/` 是 GitHub 代理前缀；能直连 GitHub 时去掉前缀，
或换成其他可用的 GitHub 加速前缀。

```bash
git clone --depth 1 https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy.git \
  && cd jdn-production-proxy \
  && sudo ./deploy.sh
```

不用 git，也可以直接下载 main 分支压缩包并部署：

```bash
curl -fsSL https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy/archive/refs/heads/main.tar.gz \
  | tar xz && cd jdn-production-proxy-main && sudo ./deploy.sh
```

已经手动把整个目录传到节点机器上时，进入目录后执行：

```bash
sudo ./deploy.sh
```

脚本会自动完成：检测网卡 → 选一个空闲 IP → 构建镜像 → 启动容器 → 打印配置页地址。
看到类似输出即部署成功：

```text
http://192.168.1.253:8088
```

### 2.3 常用参数（方式二）

```bash
sudo ./deploy.sh --iface eth0            # 指定网卡
sudo ./deploy.sh --ip 192.168.1.200      # 指定出口 IP
sudo ./deploy.sh --down                  # 停止并移除容器（数据保留）
sudo ./deploy.sh --multi                 # 多网口多容器（A/B 各一张物理网卡）
```

只想构建镜像、暂不启动时用：

```bash
sudo ./build.sh
```

### 2.4 可选部署模式

- **多网口多容器**：一台机器运行 A、B 两个节点容器，分别从两张物理网卡出网。执行
  `sudo ./deploy.sh --multi`；脚本会自动探测默认路由网卡和另一张已启用且有 IPv4 的
  物理网卡，`--iface-a`、`--iface-b`、`--ip-a`、`--ip-b` 可覆盖自动选择。停止用
  `sudo ./deploy.sh --multi --down`。默认宿主端口 A 为 `8088` / `18089`，B 为
  `8089` / `18090`。
- **单容器多网口**：`sudo docker compose -f compose.multi-nic.yaml up -d --build`。使用
  host 网络，自动探测宿主物理网卡供签名 sidecar 按账号选择出口。
- 多网口多容器与默认单容器使用同一组宿主端口，不要同时启动。

### 2.5 本地签名 sidecar

3.0.9 worker 二进制内嵌签名组件 **0.4.9**，启动时释放到 `/data/signing`；中心当前
升级清单的签名包为 **0.5.3**，节点空闲时由中心单独升级。接口使用 Bearer 鉴权。

- **0.5.3 会话生命周期**：在 0.5.0 的 session guard 与租约基础上，修复清理未确认
  的会话永久阻塞节点：清理失败按 5/10/20/40/60 秒退避自动重试，新建会话前也会
  同步重试清理；guard 超时或异常退出后由 sidecar 按会话标记接管清理残留进程。
  仍无法确认清理时保持 fail-closed 并继续重试。关闭超时默认提高到 15 秒。

- **普通节点**：3.0.5 起即使 `.env` 没填 `JDN_SIGN_TOKEN`，worker 也会复用已接入节点的
  Agent 凭据启动内嵌签名。用 `./deploy.sh` 或 `./deploy.sh --multi` 时，脚本仍可能首次
  自动生成并写入一个固定令牌；两种方式都可用。
- **A/B 测试节点**：中心 `JDN_SIGN_NODE_TEST_ENDPOINTS` 使用显式 URL、token 和物理网卡
  映射，签名与其他节点一样在本机执行。
- **旧镜像缺依赖**：3.0.6+ 检查 `python3`、Node、Xvfb、Chromium 和 Python 依赖，缺失时
  后台用 Alpine `apk` 补齐，不阻塞节点启动和心跳。可用 `JDN_SIGN_BOOTSTRAP_DEPS=0`
  关闭自动补齐。
- 签名相关接口包括 `/v1/status`、`/healthz`、`/v1/jskey/refresh`、`/v1/upgrade`；换票
  必须在节点本机完成，中心没有本地换票兜底。

直接 `docker compose` 部署时，也可以显式设置 `JDN_SIGN_TOKEN` 来固定 sidecar 令牌。

## 3. 启动后接入中心

1. 浏览器打开终端打印的地址（`http://<节点IP>:8088`），记下页面上的**设备码**和
   **设备公钥**。
2. 到 JDN 用户端提交节点申请，填上设备码和公钥，得到**密文配置**。
3. 把密文配置粘贴回节点配置页并保存。节点会自动连上中心，状态变为在线。
4. 管理员把 CK 绑定到这台节点后，任务就可以在这台节点上排队运行。

> `8088` 页面没有登录验证，只在本机或内网使用，**不要映射到公网**。

## 4. 日常维护

```bash
docker ps                                                   # 容器是否运行
docker logs -f jdn-node                                     # 实时日志
curl -fsS http://127.0.0.1:8088/healthz                     # worker 健康与版本
curl -fsS http://127.0.0.1:18089/healthz                    # 签名 sidecar 健康与版本
docker exec jdn-node /usr/local/bin/jdn status              # 节点内部状态
```

- **重启**：`docker restart jdn-node`；机器重启后容器会自动启动。
- **停止**：`sudo ./deploy.sh --down`（数据保留，重新部署后不需要重新接入）。
- **数据**：节点数据保存在 Docker 卷 `jdn-data`（容器内 `/data`），删除容器不影响数据。
- **升级**：中心可自动校版；首次部署 3.0 基座仍需手动重建一次镜像。后续只替换 worker，
  不必重建容器，`/data` 身份、配置与浏览器登录态保留。
- **检查版本**：`curl -fsS http://127.0.0.1:8088/healthz` 的 `version` 应为 `3.0.9`；
  `curl -fsS http://127.0.0.1:18089/healthz` 的 `version` 在中心完成自动升级后应为 `0.5.3`。

### 4.1 节点 3.0 基座

- 容器 PID1 是稳定启动器 `jdn-boot`，不参与一键升级；实际业务进程是
  `/data/bin/current/jdn serve`。
- 版本目录 `/data/bin/versions/<version>-<sha12>/`，`current` / `previous` 原子切换；
  新版本连续 2 次启动失败自动回滚，运行期健康检查失败只重启当前版本。
- `POST /agent/upgrade` 使用节点 Agent 凭据，只接受中心 `api_base_url` 同源的
  `/api/node-upgrade/artifact/<version>/<arch>`；暂存后 worker 以退出码 `75` 退出，由
  `jdn-boot` 切换并重启。
- 中心升级清单同时包含 worker 与签名组件；3.0.9 只接受匹配版本，较高版本不会降级，
  升级失败或版本不可用会使需要该节点的任务失败。
- 签名组件可单独通过 `/v1/upgrade` 更新；3.0.9 二进制内嵌 0.4.9，当前中心签名包
  为 0.5.3，实际版本以 `/healthz` 为准。

### 4.2 出口检测与换 IP

- 3.0.7 新增 `POST /agent/egress/probe`（节点 Agent 凭据）并由节点本机并发实测
  IPv4/IPv6 公网出口；中心只调用此接口，不再在中心执行出口探测脚本，也不用心跳历史
  出口冒充结果。
- 换出口 IPv6（2.1.5+）：节点需以 `mv0`（macvlan）为业务出口并拿到 IPv6。脚本命中
  403/火爆时，中心 Runner 调用节点 `POST /agent/egress/rotate`，节点切换 `mv0` 的 MAC
  让路由器重新下发 IPv6，等待新地址（最长 20 秒）并立即重测出口；失败自动回滚旧 MAC。
  接口使用节点 Agent 凭据，进程内 30 秒冷却；`/api/local/status` 的
  `node.rotate` 显示状态。

### 4.3 core 文件与磁盘水位（3.0.9）

- worker 与 `jdn-boot` 默认把本进程及其子进程的 `RLIMIT_CORE` 设为 0，避免崩溃时写出
  GB 级 core 文件；可在 `.env` 用 `JDN_CORE_LIMIT_MB` 覆盖（compose 会透传到容器）。
  容器入口也会先执行 `ulimit -c 0`，worker 启动后再按 `JDN_CORE_LIMIT_MB` 设置自身
  限制，默认值仍为 0。
- 启动时清理历史 core：worker 会删除 `/`、`/data`、`/data/signing`、`/app`、`/tmp`、
  `/root` 顶层名为 `core` 或 `core.<pid>` 的普通文件；只处理普通文件，不跟随符号链接，
  不删除同名目录。
- `GET /agent/storage`（节点 Agent 凭据）返回节点数据目录与容器根文件系统的容量和
  占用，中心可据此核对 arm64 节点的 eMMC 水位。

## 5. 辅助脚本只在节点运行（3.0.7 起红线）

签名、换票、CK/出口探测、浏览器签名等辅助脚本与 sidecar **只在节点运行**。中心只执行
调度与业务主脚本；节点缺失、配置缺失、版本不匹配或不可达时一律硬失败，没有中心本地
实现、旧路径、兼容开关或降级。

- `POST /agent/egress/probe` 负责出口实测。
- 签名 sidecar 的 `POST /v1/jskey/refresh` 负责节点换票，CK 提交校验只在节点换票。
- 中心 Runner 对普通批次和测试批次都只走绑定节点签名网关；缺配置时不安装签名 shim，
  不启动任务。

## 6. 出问题怎么办

| 现象 | 处理 |
|---|---|
| 提示 `没装 docker` 或 `docker 不可用` | 安装并启动 Docker，命令前加 `sudo` |
| 自动选 IP 失败 | 加 `--ip <一个空闲地址>` 手动指定 |
| 提示找不到网卡 | 加 `--iface <网卡名>`，网卡名用 `ip link` 查看 |
| 32 位 ARM 机器提示架构不支持 | 先执行 `./build.sh --print-arch`；只有 `armv7` 可用，`armv6l` 及以下需换设备或 64 位系统 |
| 页面打不开 | 先看 `docker ps` 里 `jdn-node` 是否在运行，再看 `docker logs jdn-node` |
| 节点显示离线 | 检查节点机器能否访问外网、配置页里粘贴的密文是否正确 |
| 容器启动后马上退出 | 看 `docker logs jdn-node` 里的报错信息 |
| 构建时报 `docker/dockerfile:1.7 ... 401 Unauthorized` | 使用当前目录的 Dockerfile（已移除该指令）重试 |
| 拉取基础镜像失败 | 默认基础镜像为国内源；仍失败时用 `BASE=<可用镜像>` 指定 |
| 构建时 apk 拉包慢或失败 | 用 `APK_MIRROR=<Alpine 镜像域名>` 换源，或检查到镜像源的网络 |
| 构建停在第 7 步或提示下载发布包失败 | 构建目录有本地 `bin/` 与 `entrypoint.sh` 时不会下载；只粘贴 compose 时需能访问 `JDN_REPO` 且 `v3.0.9` 标签存在 |
| 签名 sidecar 没启动 | 普通节点看 `/agent/status` 的 `signing`；3.0.9 会后台补 Python/Node/Xvfb 依赖；显式 token 部署时检查 `.env` 与 `JDN_SIGN_ENABLED` |
| `./deploy.sh` 报 `Permission denied` | `chmod +x *.sh bin/jdn-linux-* bin/jdn-boot-linux-*`，或 `sudo sh ./deploy.sh --multi` |
| 容器重建后浏览器报 `profile appears to be in use ... on another computer` | 新版 `entrypoint.sh` 会清理 `Singleton*`；旧镜像可执行 `docker exec <容器> rm -f /data/browser-profile/Singleton*` 后重启 |
| 使用过旧 bridge 测试版本的节点重部署后签名 `18089` 不启动 | 新版 `entrypoint.sh` 比较同版本二进制哈希并移除旧 `/data/bin/current`；旧镜像可先删除该目录再重启 |
| 中心说节点版本过低/过高 | 低版本等中心自动校版；高版本不会降级，升级失败或版本不可用会使任务失败。核对中心清单、三架构缓存与节点 `/healthz` |

如果日志里没有线索，把 `docker logs jdn-node` 的输出发给管理员排查。

## 7. 注意事项

- 节点容器需要 `--network host` 和 `--privileged`，这是节点正常工作的前提。
- 节点只负责网络转发、浏览器和签名能力，不保存京东账号 Cookie；Cookie 由中心管理。
- 节点转发代理默认只允许换票、出口探测和京东业务域目标，其他目标返回 403；确需其他
  目标时可用环境变量 `JDN_FORWARD_ALLOWLIST`（逗号分隔 `host:port`）覆盖。
- 节点数据卷 `jdn-data` 里保存的是本机设备身份和节点配置，请不要随意删除或外传。
- 3.0.9 发布仓的 Windows 旧包是历史 3.0.3，不随本次 Linux worker 一起升级；需要
  Windows 新版时按 [`README-WINDOWS.md`](../README-WINDOWS.md) 的约束重新构建，不得
  把旧包改名为 3.0.9。
- 更多发布仓维护说明见 [`release-sync.md`](release-sync.md)。
