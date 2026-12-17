# JDN 节点（正式版 v2.1.0）

这是 JDN 的节点部署包，已经带好可执行文件，**不需要装 Go、不需要编译**。

只需要一台装了 Docker 的 Linux 机器（amd64 或 arm64）。下面两种方式任选其一：

- **方式一：compose 直接填** —— 只需要 `compose.single.yaml`，构建时通过仓库链接自动下载二进制。
- **方式二：拉取仓库后一键部署** —— 把整个仓库拉到节点机器，执行 `sudo ./deploy.sh`。

## 方式一：compose 直接填

把 [`compose.single.yaml`](compose.single.yaml) 的内容整体粘贴到 Compose 项目的 YAML 输入框；或先在节点机器上保存为文件：

```bash
curl -fsSL https://ghproxy.q114.top/https://raw.githubusercontent.com/1391959853/jdn-production-proxy/main/compose.single.yaml -o compose.single.yaml
sudo docker compose -f compose.single.yaml up -d
```

`compose.single.yaml` 内联了 Dockerfile，构建时经 `ghproxy.q114.top` 从仓库链接下载 `v2.1.0` 发布包，取出 `bin/jdn-linux-<arch>` 和 `entrypoint.sh` 打进镜像，不需要事先克隆仓库（仓库地址可用 `JDN_REPO` 覆盖）。

要求 Docker Compose v2.17+（支持 `dockerfile_inline`），构建期间能访问仓库链接与基础镜像（`BASE=...` 可换）；文件里已写 `pull_policy: build`，`up` 会直接构建镜像。部署后浏览器打开 `http://<节点机器IP>:8088`。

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
- 在仓库目录里用 `compose.yaml` 可直接 `sudo docker compose up -d --build`（本地构建镜像，需 BuildKit 自动注入 `TARGETARCH`）；本机已有其他基础镜像时用 `BASE=<镜像>` 指定（不会像 `build.sh` 那样自动探测）。不指定 `MV_IP` 时 mv0 只有 IPv6，配置页用宿主 IP 访问；要自动选空闲 IP 就用 `sudo ./deploy.sh`。

## 出问题先看这里

```bash
docker ps                 # 容器是否在运行
docker logs -f jdn-node   # 看日志（常见报错都在这里）
curl -fsS http://127.0.0.1:8088/healthz   # 本地健康检查
```

- 提示 `没装 docker` / `docker 不可用`：先装好 Docker，并确认命令前加了 `sudo`。
- 页面打不开：确认 `docker ps` 里 `jdn-node` 在运行，再试 `docker logs jdn-node`。
- 自动选 IP 失败（网段不是 /24 或地址都被占了）：加 `--ip <一个空闲地址>` 手动指定。
- 构建时报 `docker/dockerfile:1.7 ... 401 Unauthorized`：旧 Dockerfile 的 `# syntax` 指令要拉取前端镜像，用当前目录的 Dockerfile（已去掉该指令）重试。

更完整的使用说明见 [`docs/node-deployment.md`](docs/node-deployment.md)，普通部署只看本页也够。
