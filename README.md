# JDN 节点（正式版 v3.0.2）

这是 JDN 的节点部署包，已经带好可执行文件，**不需要装 Go、不需要编译**。

只需要一台装了 Docker 的 Linux 机器（amd64、arm64 或 armv7）。下面两种方式任选其一：

> **最低资源要求：2 GB 内存**（Chromium + OpenVPN + worker 同时运行）。

> **支持架构**：`amd64`、`arm64`、`armv7`（32 位 ARM，`GOARCH=arm GOARM=7`；`armv7l` / `armv8l` 适用）。ARMv6 及以下没有对应制品，会在启动前明确报错退出。

- **方式一：compose 直接填** —— 只需要 `compose.yaml`，构建时通过仓库链接自动下载二进制。
- **方式二：拉取仓库后一键部署** —— 把整个仓库拉到节点机器，执行 `sudo ./deploy.sh`。

## 方式一：compose 直接填

把下面的 compose 代码整体粘贴到 Compose 项目的 YAML 输入框即可（与仓库里的 [`compose.yaml`](compose.yaml) 内容一致）：

```yaml
# jdn 节点 —— 方式一：compose 直接填（只需要本文件，无需克隆仓库）
#
#   把本文件内容整体粘贴到 Compose 项目的 YAML 输入框，或保存为 compose.yaml 后：
#     sudo docker compose up -d
#
# 构建阶段若当前目录有 bin/、arch-exec.sh 与 entrypoint.sh 会直接使用（无需下载）；
# 否则经环境变量 JDN_REPO 指定的仓库链接（默认走代理前缀 ghproxy.q114.top）下载 v3.0.2
# 发布包，从包里取出 amd64/arm64/armv7 三套 jdn/jdn-boot、arch-exec.sh 与 entrypoint.sh 打进镜像；
# 本机无需 Go。容器启动时由 jdn-arch 按 uname -m 自动选架构，不依赖 TARGETARCH。
# armv7 为 32 位 ARM（GOARM=7，armv7l / armv8l 适用），ARMv6 及以下不支持。
# 前提：Docker Compose v2.17+（支持 build.dockerfile_inline），构建时能访问仓库链接，
# 并能拉取基础镜像（默认 docker.m.daocloud.io/library/alpine:3.20，国内 IPv4；可用 BASE=... 覆盖）。
#
# 出口方式、控制面/业务面分工与方式二（Dockerfile 本地构建）一致；可选出口参数同样用环境变量
# PARENT_IFACE / MV_IP / MV_GATEWAY / MV_PREFIX 传入。
# 需要自动探测网卡与空闲 IP 时，用“方式二”：拉取仓库后执行 sudo ./deploy.sh。
# 资源要求：节点主机至少 2 GB 内存（Chromium + OpenVPN + worker 同时运行）。

services:
  jdn-node:
    build:
      context: .
      args:
        BASE: ${BASE:-docker.m.daocloud.io/library/alpine:3.20}
        APK_MIRROR: ${APK_MIRROR:-mirrors.huaweicloud.com}
        JDN_REPO: ${JDN_REPO:-https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy}
        JDN_VERSION: ${JDN_VERSION:-3.0.2}
      dockerfile_inline: |
        ARG BASE=docker.m.daocloud.io/library/alpine:3.20
        FROM $${BASE}

        ARG APK_MIRROR=mirrors.huaweicloud.com
        ARG JDN_REPO=https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy
        ARG JDN_VERSION=3.0.2

        LABEL org.opencontainers.image.title="jdn-node" \
              org.opencontainers.image.description="节点：转发 + 浏览器 + 心跳 + 看门狗（无 Runner/脚本库）" \
              org.opencontainers.image.version="$${JDN_VERSION}"

        # Alpine 包源切到华为云镜像（dl-cdn.alpinelinux.org 国内常拉不动；
        # 阿里云对 apk 的 HTTP/1.1 下载限速明显，chromium 包大，构建会长时间没有输出）。
        # 只填镜像域名，可用 APK_MIRROR=... 换成其他 Alpine 镜像。
        RUN if command -v apk >/dev/null 2>&1; then \
              sed -i "s#dl-cdn\.alpinelinux\.org#$${APK_MIRROR}#g" /etc/apk/repositories; \
              apk add --no-cache iproute2 ca-certificates tzdata curl chromium openvpn; \
            elif command -v apt-get >/dev/null 2>&1; then \
              apt-get update >/dev/null && apt-get install -y --no-install-recommends \
                iproute2 ca-certificates tzdata curl chromium openvpn >/dev/null \
                && rm -rf /var/lib/apt/lists/*; \
            else \
              echo "基础镜像既无 apk 也无 apt，请用 BASE=docker.m.daocloud.io/library/alpine:3.20"; exit 1; \
            fi \
         && command -v chromium >/dev/null 2>&1 \
         && command -v openvpn >/dev/null 2>&1

        # 镜像同时内置 amd64/arm64/armv7 三套程序；启动时由 jdn-arch 按 uname -m 选择，
        # 不依赖 BuildKit 的 TARGETARCH，避免旧 builder 在 arm64 上误装 amd64 二进制。
        # 优先使用构建上下文里的文件；只粘贴 compose 文件时才下载发布包，
        # 下载失败会重试并回退 GitHub 直连。
        RUN --mount=type=bind,target=/ctx \
            set -eux; \
            mkdir -p /opt/jdn/amd64 /opt/jdn/arm64 /opt/jdn/armv7 /usr/local/bin; \
            if [ -f /ctx/bin/jdn-linux-amd64 ] && [ -f /ctx/bin/jdn-linux-arm64 ] \
               && [ -f /ctx/bin/jdn-linux-armv7 ] \
               && [ -f /ctx/bin/jdn-boot-linux-amd64 ] && [ -f /ctx/bin/jdn-boot-linux-arm64 ] \
               && [ -f /ctx/bin/jdn-boot-linux-armv7 ] \
               && [ -f /ctx/arch-exec.sh ] && [ -f /ctx/entrypoint.sh ]; then \
              echo "使用构建上下文中的预编译二进制"; \
              src=/ctx; \
            else \
              echo "下载发布包 v$${JDN_VERSION} ..."; \
              rm -f /tmp/jdn-release.tar.gz; \
              if ! curl -fL --retry 3 --retry-delay 5 --retry-all-errors \
                   --connect-timeout 30 --max-time 600 \
                   -o /tmp/jdn-release.tar.gz \
                   "$${JDN_REPO}/archive/refs/tags/v$${JDN_VERSION}.tar.gz"; then \
                echo "主下载源失败，尝试 GitHub 直连 ..."; \
                curl -fL --retry 3 --retry-delay 5 --retry-all-errors \
                  --connect-timeout 30 --max-time 600 \
                  -o /tmp/jdn-release.tar.gz \
                  "https://github.com/1391959853/jdn-production-proxy/archive/refs/tags/v$${JDN_VERSION}.tar.gz"; \
              fi; \
              gzip -t /tmp/jdn-release.tar.gz; \
              tar xzf /tmp/jdn-release.tar.gz -C /tmp; \
              src="/tmp/jdn-production-proxy-$${JDN_VERSION}"; \
            fi; \
            cp "$${src}/bin/jdn-linux-amd64" /opt/jdn/amd64/jdn; \
            cp "$${src}/bin/jdn-boot-linux-amd64" /opt/jdn/amd64/jdn-boot; \
            cp "$${src}/bin/jdn-linux-arm64" /opt/jdn/arm64/jdn; \
            cp "$${src}/bin/jdn-boot-linux-arm64" /opt/jdn/arm64/jdn-boot; \
            cp "$${src}/bin/jdn-linux-armv7" /opt/jdn/armv7/jdn; \
            cp "$${src}/bin/jdn-boot-linux-armv7" /opt/jdn/armv7/jdn-boot; \
            cp "$${src}/arch-exec.sh" /usr/local/bin/jdn-arch; \
            cp "$${src}/entrypoint.sh" /usr/local/bin/entrypoint.sh; \
            chmod 0755 /opt/jdn/amd64/jdn /opt/jdn/amd64/jdn-boot \
              /opt/jdn/arm64/jdn /opt/jdn/arm64/jdn-boot \
              /opt/jdn/armv7/jdn /opt/jdn/armv7/jdn-boot \
              /usr/local/bin/jdn-arch /usr/local/bin/entrypoint.sh; \
            ln -sf jdn-arch /usr/local/bin/jdn; \
            ln -sf jdn-arch /usr/local/bin/jdn-boot; \
            rm -rf "/tmp/jdn-production-proxy-$${JDN_VERSION}" /tmp/jdn-release.tar.gz; \
            mkdir -p /data; \
            chmod 0700 /data

        ENV JDN_DATA=/data \
            JDN_ADDR=:8088 \
            TZ=Asia/Shanghai

        VOLUME ["/data"]
        EXPOSE 8088

        HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
          CMD curl -fsS http://127.0.0.1:8088/healthz >/dev/null || exit 1

        ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
    image: jdn-node:3.0.2
    container_name: jdn-node
    pull_policy: build
    restart: unless-stopped

    # host 网络 + privileged：可选建 macvlan 子接口并写 IPv6 sysctl
    network_mode: host
    privileged: true

    environment:
      JDN_DATA: /data
      JDN_ADDR: ":8088"
      JDN_IFACE: mv0
      TZ: Asia/Shanghai

      # 可选业务出口接口 mv0
      PARENT_IFACE: ${PARENT_IFACE:-}
      MV_IP: ${MV_IP:-}
      MV_GATEWAY: ${MV_GATEWAY:-}
      MV_PREFIX: ${MV_PREFIX:-24}

      # 组件可执行文件（留空则依次读配置/默认值）
      JDN_BROWSER_BIN: ${JDN_BROWSER_BIN:-chromium}
      JDN_OPENVPN_BIN: ${JDN_OPENVPN_BIN:-openvpn}

      # 可选转发目标白名单（逗号分隔 host:port；留空用节点默认白名单）
      JDN_FORWARD_ALLOWLIST: ${JDN_FORWARD_ALLOWLIST:-}

    volumes:
      - jdn-data:/data

    healthcheck:
      test: ["CMD-SHELL", "curl -fsS http://127.0.0.1:8088/healthz >/dev/null || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 30s

volumes:
  jdn-data:
```

`compose.yaml` 内联了 Dockerfile。构建目录里有 `bin/`、`arch-exec.sh`、`entrypoint.sh` 时直接使用本地文件；只有单独粘贴 compose 代码时才经 `ghproxy.q114.top` 下载 `v3.0.2` 发布包，取出 amd64/arm64/armv7 三套 `bin/jdn-linux-<arch>`、`bin/jdn-boot-linux-<arch>`、`arch-exec.sh` 和 `entrypoint.sh` 打进镜像（仓库地址可用 `JDN_REPO` 覆盖，下载带重试并会回退 GitHub 直连）。镜像启动时由 `jdn-arch` 按 `uname -m` 自动选择架构，不依赖 `TARGETARCH`，arm64 / armv7 机器不会误装 amd64 二进制。

转发代理默认只允许换票和出口探针使用的 7 个 HTTPS 目标（`api.m.jd.com:443`、`un.m.jd.com:443`、`plogin.m.jd.com:443`、`ipv4.icanhazip.com:443`、`ipv6.icanhazip.com:443`、`api.ipify.org:443`、`api6.ipify.org:443`），其他目标返回 403；确需其他目标时用环境变量 `JDN_FORWARD_ALLOWLIST`（逗号分隔 `host:port`）覆盖。

要求 Docker Compose v2.17+（支持 `dockerfile_inline`），构建期间能访问仓库链接；基础镜像默认走国内 IPv4 镜像 `docker.m.daocloud.io/library/alpine:3.20`（可用 `BASE=...` 换成本机已有或其他可用镜像）；镜像内 Alpine 的 apk 包源默认切到华为云 `mirrors.huaweicloud.com`（可用 `APK_MIRROR=...` 覆盖）。文件里已写 `pull_policy: build`，`up` 会直接构建镜像。部署后浏览器打开 `http://<节点机器IP>:8088`。

## 方式二：拉取仓库后一键部署

在节点机器上直接执行（下载、进入目录、部署一条命令完成）：

命令中的 `https://ghproxy.q114.top/` 是 GitHub 代理前缀；能直连 GitHub 时去掉前缀，或换成其他可用的 GitHub 加速前缀。

```bash
git clone --depth 1 https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy.git && cd jdn-production-proxy && sudo ./deploy.sh
```

不用 git，也可以直接下载 main 分支压缩包并部署：

```bash
curl -fsSL https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy/archive/refs/heads/main.tar.gz | tar xz && cd jdn-production-proxy-main && sudo ./deploy.sh
```

需要指定网卡或出口 IP 时，在 `sudo ./deploy.sh` 后加参数，例如：

```bash
git clone --depth 1 https://ghproxy.q114.top/https://github.com/1391959853/jdn-production-proxy.git && cd jdn-production-proxy && sudo ./deploy.sh --iface eth0 --ip 192.168.1.200
```

（已经手动把整个目录拷到节点机器上时，进目录执行 `sudo ./deploy.sh` 即可。）

脚本会自动检测网卡、挑一个空闲 IP、构建镜像并启动容器。成功后终端会打印类似：

```
http://192.168.1.253:8088
```

## 接入中心

两种方式部署完成后操作相同。浏览器打开节点地址（如上面打印的地址），按页面提示操作：

1. 页面会显示**设备码**和**设备公钥**，复制它们。
2. 到 JDN 用户端提交节点申请，拿到**密文配置**。
3. 把密文粘贴回节点页面保存，节点会自动连上中心，状态变为在线。

之后管理员把 CK 绑定到这台节点，就可以正常排队用了。

> 这个 `8088` 页面只给本机/内网用，**不要暴露到公网**。

## 数据与重启

- 节点数据保存在 Docker 卷 `jdn-data`（容器内 `/data`），`--down` 或重建镜像都不会丢。
- 机器重启后容器会自动启动（`--restart unless-stopped`）。
- 方式一在仓库目录执行 `sudo docker compose up -d` 即可（`compose.yaml` 已写 `pull_policy: build`）；方式二用 `sudo ./deploy.sh` 自动探测网卡和空闲 IP。不指定 `MV_IP` 时 mv0 只有 IPv6，配置页用宿主 IP 访问。

## 节点 3.0 基座

- 容器 PID1 是稳定启动器 `jdn-boot`，不参与一键升级；实际业务进程是从 `/data/bin/current/jdn` 启动的 worker。
- 首次部署 3.0 仍需手动构建/重建容器一次；之后升级只替换 worker，不重建镜像、不重建容器、不丢 `/data` 身份与配置。
- 版本目录 `/data/bin/versions/<version>-<sha12>/`，`current` / `previous` 符号链接原子切换；新版本连续 2 次启动失败自动回滚，运行期健康失败只重启当前版本。
- 升级状态在 `/data/upgrade/state.json`；worker 的 `POST /agent/upgrade` 校验中心同源下载地址、sha256、size 与版本后暂存，并以退出码 `75` 交给 `jdn-boot` 切换。
- 节点只从中心 `api_base_url` 同源的 `/api/node-upgrade/artifact/<version>/<arch>` 下载；3.0 基座暂未启用 Ed25519 清单签名（字段已预留）。
- 心跳/登记新增 `arch`、`upgrade_supported`、`upgrade_reason`、`upgrade_state`；`/healthz` 增加 `version` / `boot_id` / `ready`。

## 出问题先看这里

```bash
docker ps                 # 容器是否在运行
docker logs -f jdn-node   # 看日志（常见报错都在这里）
curl -fsS http://127.0.0.1:8088/healthz   # 本地健康检查
```

- 提示 `没装 docker` / `docker 不可用`：先装好 Docker，并确认命令前加了 `sudo`。
- 页面打不开：确认 `docker ps` 里 `jdn-node` 在运行，再试 `docker logs jdn-node`。
- 自动选 IP 失败（网段不是 /24 或地址都被占了）：加 `--ip <一个空闲地址>` 手动指定。
- 32 位 ARM 机器：先执行 `./build.sh --print-arch`，输出 `armv7` 才支持；`armv6l` 或更低架构会明确报错（需要 ARMv7 及以上或 arm64）。
- 构建时报 `docker/dockerfile:1.7 ... 401 Unauthorized`：旧 Dockerfile 的 `# syntax` 指令要拉取前端镜像，用当前目录的 Dockerfile（已去掉该指令）重试。
- 拉取基础镜像报 `401 Unauthorized`、IPv6 `connection reset by peer`：默认基础镜像已改为国内 IPv4 镜像 `docker.m.daocloud.io/library/alpine:3.20`；仍失败时用 `BASE=<可用镜像>` 指定本机已有或可访问的镜像。
- 构建长时间停在 `apk add ... chromium`：chromium 包很大，已默认切到华为云镜像并保留 apk 输出；仍慢时用 `APK_MIRROR=<Alpine 镜像域名>` 换源（方式一在 Compose 项目环境变量里加，方式二执行 `APK_MIRROR=... sudo -E ./deploy.sh`）。
- 构建停在第 7 步或提示下载发布包失败：构建目录里有 `bin/`、`arch-exec.sh` 和 `entrypoint.sh` 时会直接用本地文件；只粘贴 compose 时需要能访问 `JDN_REPO`。可设置 `JDN_REPO=<可用的 GitHub 代理前缀>` 换源，下载已带重试和 GitHub 直连回退。

更完整的使用说明见 [`docs/node-deployment.md`](docs/node-deployment.md)，普通部署只看本页也够。
