# JDN 节点（正式版 v3.0.3）

节点部署包，自带可执行文件，无需安装 Go 或编译。默认部署是**单容器单网口**，部署后通过
`http://<节点IP>:8088` 接入中心。

## 环境要求

- Linux `amd64` / `arm64` / `armv7`，已安装 Docker；最低 2 GB 内存。
- Windows 版见 [`README-WINDOWS.md`](README-WINDOWS.md)。
- 签名 sidecar 源码已内嵌在二进制中；用一键脚本首次运行时会自动生成 `JDN_SIGN_TOKEN`
  并写入 `.env`，随后启动并监听 `18089`。

## 默认部署：单容器单网口

### 方式一：Compose

把 [`compose.yaml`](compose.yaml) 的内容复制到 Compose 项目的 YAML 输入框，或保存后执行：

```bash
sudo docker compose up -d
```

要求 Docker Compose v2.17+，构建时能拉取基础镜像和 v3.0.3 发布包。镜像默认走国内源；
需要签名 sidecar 时，在 Compose 环境变量中设置 `JDN_SIGN_TOKEN`（直接 compose 不会自动生成）。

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

首次执行会自动生成签名令牌并写入 `.env`，无需手工填写。需要固定令牌时，可先复制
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
- 签名 sidecar 由 worker 托管，升级后保持 0.4.5 能力，接口使用 Bearer 鉴权。

## 常用排查

```bash
docker ps
docker logs -f jdn-node
curl -fsS http://127.0.0.1:8088/healthz
```

- 页面打不开：确认容器在运行，查看日志。
- 自动选 IP 失败：加 `--ip <空闲地址>`。
- 构建慢或下载失败：用 `BASE=<镜像>`、`APK_MIRROR=<Alpine源>`、`JDN_REPO=<仓库地址>` 覆盖。
- 签名 sidecar 没启动：用一键脚本部署时查看 `.env` 中的 `JDN_SIGN_TOKEN`（首次运行会自动生成）；直接 compose 时检查环境变量。
- 执行 `./deploy.sh` 报 `Permission denied`，或 `sh deploy.sh --multi` 提示缺少 `build-multi.sh`：文件执行位丢失。执行 `chmod +x *.sh bin/jdn-linux-* bin/jdn-boot-linux-*`，或直接用 `sudo sh ./deploy.sh --multi`。
- 重建/重拉容器后浏览器反复报 `profile appears to be in use ... on another computer`：旧 Chromium 单实例锁残留；新版 `entrypoint.sh` 启动时会自动清理 `browser-profile/Singleton*`，旧镜像可手动执行 `docker exec <容器> rm -f /data/browser-profile/Singleton*` 后重启。
- 旧测试节点用过 3.0.3 bridge、重部署后签名 `18089` 不启动：数据卷里的 bridge worker 与正式 3.0.3 同版本；新版 `entrypoint.sh` 会按二进制哈希改用镜像内 worker，旧镜像可删除 `/data/bin/current` 后重启。
- 32 位 ARM：先执行 `./build.sh --print-arch`，应输出 `armv7`。
