# 发布仓同步说明：上游节点 → jdn-production-proxy

本文说明本仓库如何从节点上游同步，以及**每次同步上游后必须手工修改的地方**。本仓库只
保存节点运行时发布物，不保存 Go 源码、签名 Python 源码或中心代码。

- 上游节点源码与构建产物：`../节点/`
- 本发布仓：当前仓库 `jdn-production-proxy/`
- `VERSION`、`manifest.json`、三架构二进制与签名包必须来自同一个上游版本，不能混用。

## 1. 同步文件清单

### 1.1 应复制的文件

| 上游文件 | 发布仓位置 | 说明 |
|---|---|---|
| `.env.example`、`.dockerignore`、`.gitignore` | 同名 | 部署模板与忽略规则 |
| `CHANGELOG.md` | 同名 | 追加发布记录后覆盖进来 |
| `Dockerfile` | 同名 | 镜像内包含三架构 worker 与签名内嵌运行时 |
| `README.md` | 同名 | 面向部署用户的当前版本说明 |
| `README-WINDOWS.md` | 同名 | Windows 差异与构建状态 |
| `VERSION` | 同名 | 只写节点版本，如 `3.0.9` |
| `manifest.json` | 同名 | 中心升级清单，含二进制和签名包哈希 |
| `arch-exec.sh`、`entrypoint.sh`、`entrypoint-multi-nic.sh` | 同名 | 容器入口 |
| `build.sh`、`build-multi.sh`、`deploy.sh` | 同名 | 构建/部署脚本 |
| `compose.yaml`、`compose.multi-container.yaml`、`compose.multi-nic.yaml` | 同名 | 三种部署形态 |
| `bin/jdn-linux-<arch>` | `bin/` | amd64 / arm64 / armv7 worker |
| `bin/jdn-boot-linux-<arch>` | `bin/` | 同三架构启动器 |
| `bin/SHA256SUMS.txt` | `bin/` | 六个二进制的校验值 |
| `signing-bundle-<signing_version>.tar.gz` 及其 `.sha256` | 仓库根 | 当前签名包；同时保留旧包用于历史升级 |

### 1.2 不得复制进发布仓的文件

- `cmd/`、`internal/`、`go.mod`、`go.windows.mod`、`Makefile`：Go 源码与构建入口。
- `signing/`、`bootstrap/`：签名源码与旧桥接源码；发布仓只放二进制和签名包。
- `README-TEST.md`：测试节点 A/B 的内部地址、端口、令牌/网卡映射，不属于公开部署包。
- `dist/`：Linux 大包与历史 Windows 包由发布时单独生成/核对；不要把整个目录盲目覆盖。
- `重建说明-*.md`、`agents.md`：内部重建/操作说明，由发布仓自己的 `agents.md` 维护。
- `docs/node-deployment.md`、`docs/release-sync.md`：发布仓自有文档，不从上游复制覆盖。

发布仓根目录的 `agents.md` 是发布仓自己的操作约束，不与上游 `agents.md` 混用。

## 2. 同步上游后必须手工修改的地方

这是每次同步的核心检查表。**不能只复制 `bin/` 或只改 `VERSION`。**

### 2.1 版本号与构建元数据

| 文件 | 必须检查/修改的位置 |
|---|---|
| `VERSION` | 节点版本，例如 `3.0.9` |
| `Dockerfile` | 顶部注释的版本、`org.opencontainers.image.description` 的版本、`org.opencontainers.image.version` |
| `compose.yaml` | 顶部下载说明里的 `vX.Y.Z`、`JDN_VERSION` 构建参数默认值（环境默认和 Dockerfile `ARG` 默认两处）、`image: jdn-node:X.Y.Z` |
| `compose.multi-container.yaml` | 顶部注释的版本、两个服务的 `TAG:-X.Y.Z` 默认值 |
| `compose.multi-nic.yaml` | 镜像 `TAG:-X.Y.Z` 默认值 |
| `build.sh` | 版本兜底值（二进制不可执行时使用的 fallback）与版本注释 |
| `build-multi.sh` | 顶部注释版本、版本兜底值 |
| `README.md` | 标题 `正式版 vX.Y.Z`、Compose 下载版本、数据/升级段落的签名版本，以及新增能力/红线 |
| `README-WINDOWS.md` | 标题版本、是否随本轮重建 Windows 的说明 |
| `docs/node-deployment.md` | 标题版本、Compose 下载版本、健康检查版本、签名版本、升级/排障说明 |
| `CHANGELOG.md` | 在上游记录基础上追加本次发布条目；不得删除历史版本条目 |

`README.md` 若由上游覆盖，发布仓特有的「发布维护」链接和 `docs/` 说明会被冲掉，需要补回。
版本号的权威源是 `VERSION`、`./bin/jdn-linux-<arch> version` 的输出与 `manifest.json`，
三处必须一致。

### 2.2 二进制、清单与签名包

- 复制 `bin/jdn-linux-{amd64,arm64,armv7}` 与 `bin/jdn-boot-linux-{amd64,arm64,armv7}`，
  同时复制 `bin/SHA256SUMS.txt`。
- 用当前签名组件版本复制 `signing-bundle-<ver>.tar.gz` 及 `.sha256`。当前发布为
  `0.5.3`；不要使用旧版本的签名包名或旧哈希。
- `manifest.json` 必改：
  - `version` 为节点版本；
  - `notes` 写本轮新增能力与红线，不要保留上一版说明；
  - `binaries.linux.{amd64,arm64,armv7}.sha256` 与 `.size` 从当前 `bin/` 重新计算；
  - `signing.version`、`signing.url`、`signing.sha256`、`signing.size` 指向当前签名包；
  - `binaries.*.url` 为空时，表示中心从升级缓存取制品，不直接回源。
- `signing-bundle-<ver>.tar.gz.sha256` 内的文件名必须与包名完全一致；`manifest` 里的
  sha256 必须与该 `.sha256` 文件一致。
- 不覆盖或改名历史版本制品；历史签名包可以保留，但当前清单只能指向当前版本。

### 2.3 发布标签与 Compose 下载

`compose.yaml` 的方式一会下载 `.../archive/refs/tags/v<version>.tar.gz`，`manifest.json`
的签名 URL 指向 `main` 分支的签名包。因此仅在本机同步文件还不够：

1. 本仓库提交、推送后，还要创建并推送对应 tag（例如 `v3.0.9`）。
2. 确认 tag 包内含当前三架构 `bin/`、`arch-exec.sh`、`entrypoint.sh`。
3. 确认 `manifest.json` 的签名 URL 可从 GitHub 直接访问；否则节点签名自升级会失败。
4. 未提交、未推送、未打 tag 时，文档必须写明「尚未发布」，不能宣称 Compose 方式已可用。

这些是发布动作，不属于本地同步；需要操作者授权后执行。

### 2.4 Windows 产物

- 当前上游 3.0.9 只重建了 Linux 三架构 worker，`README-WINDOWS.md` 明确写着 Windows
  二进制未随本轮构建。
- 发布仓 `dist/` 里旧的 `jdn-node-3.0.3-windows-{amd64,386}.zip` 是历史产物，**不能只改
  文件名冒充 3.0.9**。未重建 Windows 时，应保留旧文件名并在文档中明确版本。
- 如果本轮重建了 Windows：更新两个 zip 的版本名、`README-WINDOWS.md`、文件哈希；Windows
  不进入 Linux `/api/node-upgrade` 清单，只供手动安装。

### 2.5 发布仓文档必须补回/重写

同步完成后检查：

- `README.md` 是否重新加入本仓库维护说明和 `docs/` 链接；
- `README-WINDOWS.md` 是否准确说明 Windows 是否重建（不能让 3.0.9 标题配 3.0.3 旧包
  而没有任何说明）；
- `docs/node-deployment.md` 是否反映当前 worker/签名版本、`/agent/egress/probe`、
  `/agent/storage`、core 文件限制与清理、节点签名和自动升级行为；
- `docs/release-sync.md`（本文）是否列出新增版本号落点和新文件；
- `CHANGELOG.md` 是否已增加条目，且历史条目未丢。

## 3. 推荐同步流程

```bash
cd jdn-production-proxy
git rev-parse --short HEAD        # 记录同步前基线
git status --short
cat VERSION
SRC=../节点
DST=.

# 1) 先确认上游版本、签名版本和制品哈希
cat "$SRC/VERSION"
cat "$SRC/signing/VERSION"
(cd "$SRC/bin" && sha256sum -c SHA256SUMS.txt)

# 2) 复制发布文件（只复制清单中的文件）
for f in .env.example .dockerignore .gitignore CHANGELOG.md Dockerfile \
  README-WINDOWS.md README.md VERSION arch-exec.sh build-multi.sh build.sh \
  compose.multi-container.yaml compose.multi-nic.yaml compose.yaml deploy.sh \
  entrypoint-multi-nic.sh entrypoint.sh manifest.json; do
  cp -p "$SRC/$f" "$DST/$f"
done
cp -p "$SRC/bin/SHA256SUMS.txt" "$DST/bin/SHA256SUMS.txt"
cp -p "$SRC"/bin/jdn-linux-* "$SRC"/bin/jdn-boot-linux-* "$DST/bin/"
SIGN_VER=$(tr -d ' \r\n' < "$SRC/signing/VERSION")
cp -p "$SRC/signing-bundle-$SIGN_VER.tar.gz" "$DST/"
cp -p "$SRC/signing-bundle-$SIGN_VER.tar.gz.sha256" "$DST/"
```

3) 按第 2 节逐项更新版本号、清单、哈希和文档。
4) 跑第 4 节验证。
5) 交由操作者决定提交、推送和打 tag；不要自动执行。

## 4. 验证清单

```bash
cd jdn-production-proxy

# 二进制校验（必须在 bin 目录内，清单里是裸文件名）
(cd bin && sha256sum -c SHA256SUMS.txt)

# 签名包校验
sha256sum -c "signing-bundle-$(tr -d ' \r\n' < ../节点/signing/VERSION).tar.gz.sha256"

# 清单与文件长度/哈希
python3 - <<'PY'
import hashlib, json, os
m = json.load(open('manifest.json'))
for arch, info in m['binaries'].items():
    p = 'bin/jdn-linux-' + arch.split('/')[1]
    got = hashlib.sha256(open(p, 'rb').read()).hexdigest()
    assert got == info['sha256'], p
    assert os.path.getsize(p) == info['size'], p
s = m['signing']
p = 'signing-bundle-' + s['version'] + '.tar.gz'
assert hashlib.sha256(open(p, 'rb').read()).hexdigest() == s['sha256']
assert os.path.getsize(p) == s['size']
print('manifest OK')
PY

# 版本与脚本语法
cat VERSION
./bin/jdn-linux-amd64 version
for f in deploy.sh build.sh build-multi.sh entrypoint.sh entrypoint-multi-nic.sh arch-exec.sh; do
  sh -n "$f" || exit 1
done
git diff --check
```

- `./bin/jdn-linux-arm64` / `armv7` 不能在 x86_64 主机上执行，不要以 `Exec format error`
  判定制品损坏，用哈希和清单校验。
- 有 Docker 时再跑 `docker compose config`；没有 Docker 时明确记录未验证，不伪造结果。
- 搜索残留版本时要把历史 `CHANGELOG.md`、历史注释（例如入口脚本里解释 3.0.3 bridge 的
  段落）和 `signing-bundle-0.4.5` 历史包从误报中排除，只核对当前可执行路径和当前文档。
- 同步后必须核对：`VERSION`、`manifest.json`、三架构 `bin/`、签名包、README/docs、同一条
  版本记录。任何一处不一致都不能进入发布。

## 5. 发布到中心（发布仓之外）

本仓库同步完成不等于中心已升级。发布到中心还需要：

1. 把当前 `manifest.json` 写入中心的升级清单位置；
2. 把三架构当前 worker 放入中心 `node-upgrade` 缓存对应版本目录，并核对 sha256/size；
3. 更新中心 `JDN_NODE_REQUIRED_VERSION` 为当前节点版本；
4. 确认签名组件清单版本为当前签名版本；
5. 让中心自动校版在节点空闲时升级，观察节点 `/healthz`、签名 `/healthz`、
   `/agent/egress/probe` 与 Runner 签名网关日志。

中心路径、生产发布候选、备份和回滚步骤见项目内部的 API/节点交接文档；本仓库只负责
生成与校验发布物，不直接修改生产。
