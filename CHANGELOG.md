# 节点变更记录

## 2.1.0 — 2026-12-17

正式版节点仓库（只保留节点相关文件，源码替换为二进制）：

- 仓库内容收敛为节点部署文件 + 预编译二进制：`bin/jdn-linux-amd64`、`bin/jdn-linux-arm64`、`Dockerfile`、`build.sh`、`entrypoint.sh`、`compose.yaml`、`.dockerignore`、`docs/node-deployment.md`。
- 不包含中心 API、WebUI、脚本库、Runner、节点 Go 源码、真实账号或任何凭据。
- `Dockerfile` 改为直接 `COPY bin/jdn-linux-${TARGETARCH}`；`build.sh` 按 `uname -m` 自动选择架构并传入 `TARGETARCH`，无需本机 Go（`ARCH=linux-arm64` 可覆盖）。
- `bin/SHA256SUMS.txt` 提供两个架构二进制的 SHA-256；`VERSION` 与二进制 `version` 输出均为 `2.1.0`。
- `README.md` 精简为面向普通用户的一键部署说明（只保留部署步骤、常用命令与排障），技术细节移到 `docs/node-deployment.md`。
- 新增 `deploy.sh`：一键构建并部署（自动检查 Docker、非 root 自动 `sudo` 重新执行），参数原样转发给 `build.sh`。
- `docs/node-deployment.md` 改写为面向普通用户的使用说明（准备 → 部署 → 接入 → 日常维护 → 排障 → 注意事项）。

## 2.1.0（节点组件）— 历史基线

- 节点组件此前版本（含同端口转发、Chromium CDP 中继、心跳/登记、OpenVPN 控制面、看门狗、本地配置页与出口检测）已作为 2.1.0 部署验证；本轮仅调整发布形态，节点运行逻辑未改。
