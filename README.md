# JDN 节点（正式版 v2.1.0）

这是 JDN 的节点部署包，已经带好可执行文件，**不需要装 Go、不需要编译**。

只需要一台装了 Docker 的 Linux 机器（amd64 或 arm64），用 root 或 sudo 跑一条命令就行。

## 一键部署

把整个目录传到节点机器上，进目录执行：

```bash
sudo ./deploy.sh
```

脚本会自动检测网卡、挑一个空闲 IP、构建镜像并启动容器。成功后终端会打印类似：

```
http://192.168.1.253:8088
```

在浏览器打开这个地址，按页面提示操作：

1. 页面会显示**设备码**和**设备公钥**，复制它们。
2. 到 JDN 用户端提交节点申请，拿到**密文配置**。
3. 把密文粘贴回节点页面保存，节点会自动连上中心，状态变为在线。

之后管理员把 CK 绑定到这台节点，就可以正常排队用了。

> 这个 `8088` 页面只给本机/内网用，**不要暴露到公网**。

## 常用命令

```bash
sudo ./deploy.sh                      # 一键：构建并启动（最常用）
sudo ./deploy.sh --iface eth0         # 指定网卡
sudo ./deploy.sh --ip 192.168.1.200   # 指定出口 IP
sudo ./deploy.sh --down               # 停止并移除容器（数据保留）
sudo ./build.sh                       # 只构建镜像，不启动
```

## 数据与重启

- 节点数据保存在 Docker 卷 `jdn-data`（容器内 `/data`），`--down` 或重建镜像都不会丢。
- 机器重启后容器会自动启动（`--restart unless-stopped`）。
- 如果用了 `compose.yaml`：先 `sudo ./build.sh` 构建镜像，再 `docker compose up -d`。

## 出问题先看这里

```bash
docker ps                 # 容器是否在运行
docker logs -f jdn-node   # 看日志（常见报错都在这里）
curl -fsS http://127.0.0.1:8088/healthz   # 本地健康检查
```

- 提示 `没装 docker` / `docker 不可用`：先装好 Docker，并确认命令前加了 `sudo`。
- 页面打不开：确认 `docker ps` 里 `jdn-node` 在运行，再试 `docker logs jdn-node`。
- 自动选 IP 失败（网段不是 /24 或地址都被占了）：加 `--ip <一个空闲地址>` 手动指定。

更完整的使用说明见 [`docs/node-deployment.md`](docs/node-deployment.md)，普通部署只看本页也够。
