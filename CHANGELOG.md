# 节点变更记录

## 签名组件 0.5.3 — 2026-12-31

- 修复清理未确认的浏览器会话把节点永久卡死：`cleanup_failed` 不再被 sweeper
  忽略，按 5/10/20/40/60 秒退避自动重试清理；创建新会话前也会先同步重试，
  确认清理干净后立即释放容量再创建。
- guard 退出（包括以清理失败码 121 退出）或超时被强制结束后，sidecar 直接按
  `JDN_SIGN_SESSION_ID` 清理会话残留进程并确认清空，不再只把会话永久留在
  `cleanup_failed`；仍无法确认时会继续重试并保持 fail-closed。
- `JDN_SIGN_SESSION_CLOSE_TIMEOUT` 默认从 8 秒提高到 15 秒，覆盖慢节点上
  guard 的优雅窗口、进程树清理和临时 profile 删除。
- 回归测试：guard 已死亡但残留进程仍在的 `cleanup_failed` 事务由 create/sweep
  自动恢复；持续清理失败时仍拒绝新会话并继续重试。
- 生产中心与 9 台在线节点已更新到 0.5.3；`node_415b60c2b1641f2c` 的清理失败
  会话在升级重启时清除，全部节点 healthz 恢复为 `browser_cleanup_failed=0`。

## 签名组件 0.5.2 — 2026-12-31

- 修复浏览器会话租约从构造时起算导致慢节点“创建即过期”：慢节点加载签名页
  可能超过一个租约周期，节点返回会话时租约已经到期，中心首个操作直接拿到
  `浏览器会话租约已过期`。租约改为在浏览器 ready 后开始计时。
- 增加“启动耗时超过租约时，create 返回的会话仍有效”的回归测试。

## 签名组件 0.5.1 — 2026-12-31

- 修复 `session_guard` 误用 `PR_SET_PDEATHSIG`：签名服务在 HTTP 请求线程中启动浏览器，
  请求线程返回后 guard 被当作父进程已死而触发清理，导致浏览器刚建好就退出，
  所有账号报“签名浏览器已退出”。父进程存活改为由 stdin 管道 EOF 判定，
  创建线程退出不再影响会话。
- 增加“创建线程退出后会话仍存活”的回归测试，保留侧车进程死亡时的整树清理测试。

## 签名组件 0.5.0 — 2026-12-30

- 浏览器会话改为单所有者生命周期：每个会话由独立 `session guard` 托管 Node /
  Chromium，Linux 使用 `PR_SET_CHILD_SUBREAPER` + 独立进程组；Chromium 不再
  `detached`。CDP 卡死、Node 崩溃或 sidecar 被强杀时由 guard 清理整棵会话树，
  不再依赖容器 PID1。
- 会话增加服务端租约：创建时可带 `X-JDN-Session-Lease` / `X-JDN-Lease-Seconds` /
  `X-JDN-Max-Lifetime`，中心 shim 定时调用会话租约接口续期；中心失联后 TTL 到期
  由节点自行回收。
- DELETE 只有 guard 确认会话进程树清理完成才返回成功；`closing` /
  `cleanup_failed` 仍占节点会话容量，存在清理失败会话时拒绝创建新会话。启动时
  清理上一代 guard 和 0.4.x 遗留的浏览器进程。
- 中心 shim 在 404/504/timeout 时仍会停止续租并尝试 DELETE，不再无条件 untrack；
  新 shim 默认要求节点具备租约能力，滚动升级顺序为先节点、后中心。
- 生产中心与 8 台在线节点已更新到 0.5.0；离线节点恢复后由中心自动补升。

## 签名组件 0.4.10 — 2026-12-28

- JA4 客户端补 TLS 1.2 的 ECDHE+AEAD 握手（含 0xC030、0xC02F、0xCCA8），
  实现 TLS 1.2 PRF、EMS、NewSessionTicket、ALPN 和 TLS 1.2 AEAD 记录层，
  修复会场页面因服务端选择 `0xC030` 而抛“服务器选了不支持的套件”。
- 京融捕鱼 WebGL 启动参数补 `--disable-vulkan-surface`，避免 Xvfb 下
  SwANGLE/EGL 初始化失败导致 `Page.enable` CDP 超时。

## 3.0.9 — 2026-12-28

- 限制节点进程组生成 core dump：默认 `RLIMIT_CORE=0`，可用 `JDN_CORE_LIMIT_MB`
  调整；容器入口同时执行 `ulimit -c 0`，防止进程崩溃写出 GB 级 core 占满 eMMC。
- worker 启动时清理历史遗留的 `/core`、`/data/core` 及 `/data/signing`、`/app`、
  `/tmp`、`/root` 顶层 `core`/`core.<pid>` 普通文件；不跟随符号链接，不删除同名目录。
- 新增 `GET /agent/storage`（节点 Agent 凭据）：上报节点数据目录和容器根文件系统容量/
  占用，便于核对 arm64 节点 eMMC 水位。
- 三架构 worker 与 `jdn-boot` 同步到 3.0.9；签名组件仍为 0.4.9，生产 8/8 节点已升级
  并确认 arm64 根目录历史 `core` 已清除。

## 3.0.7 — 2026-12-27

- 新增节点本机出口探测接口 `POST /agent/egress/probe`（节点 Agent 凭据）：
  中心 API 的“节点出口检测”改为调用该接口，不再在中心执行
  `node_egress_probe.py`，也不再把心跳自报出口当作回退结果。
- 配合新红线：签名、换票、出口探测等辅助脚本/侧车只在节点运行；中心 Runner
  缺节点签名配置、签名 sidecar 版本不匹配或不可达时硬失败，不执行中心本地实现。
  中心自动校版把节点 worker 升到匹配版本；3.0.7 继续内嵌签名组件 0.4.9。

## 3.0.6 — 2026-12-27

- 旧镜像（如 3.0.0）只替换 worker 时缺少签名运行时；3.0.6 启动时会检查
  `python3`/`node`/`Xvfb`/`chromium` 与 Python 依赖，缺失则在后台用节点的 Alpine
  `apk` 自动补齐（`python3`、`py3-requests`、`py3-prettytable`、`nodejs`、`xvfb`、
  `font-freefont`、`font-noto`、`libssl3`、`chromium-swiftshader`）。签名看门狗在
  依赖就绪后自动启动，不阻塞节点启动和心跳。可用 `JDN_SIGN_BOOTSTRAP_DEPS=0` 关闭。
- 生产 8/8 节点已升级到 3.0.6 且在线 healthy，全部节点的签名 sidecar 均为 0.4.9；
  普通节点使用节点 Agent 凭据，A/B 测试节点继续使用显式签名 token 和物理网卡。

## 3.0.5 — 2026-12-27

- 普通节点不再要求手工在容器环境注入 `JDN_SIGN_TOKEN`：worker 在未配置 token 时
  自动复用已接入节点的 Agent 凭据启动内嵌签名 0.4.9，bind `0.0.0.0`；未显式配置
  签名网卡时使用节点的 `MV_IFACE`/`JDN_IFACE`（默认 `mv0`），供签名与换票走同一
  节点出口。
- 中心 Runner 对所有生产批次改为走绑定节点签名：普通 CK 用 claim 里的节点地址和
  Agent 凭据推导签名 sidecar 配置，测试 CK 继续走显式测试映射；签名网关缺失或不可用
  时整批失败关闭，不再回退中心签名。

## 3.0.4 — 2026-12-27

- Worker 内嵌签名组件升级到 0.4.9：修复 JDLite 把 32 位 `ept_pin` 放进
  `pt_pin` 字段导致的账号归属误判，`/v1/jskey/refresh` 对外返回请求里的账号
  `pt_pin`。
- 该修复随 worker 3.0.4 下发到所有节点；原本未启用签名 sidecar 的节点仍需
  `JDN_SIGN_TOKEN` 才会实际启动签名服务。
- 2026-12-27 14:16 CST 生产 8/8 节点已升级到 3.0.4 且在线 healthy；A/B
  外部签名 sidecar 为 0.4.9。升级走中心清单/缓存，未改 GitHub 发布分支。

## 签名组件 0.4.9 — 2026-12-27

- 节点换票接口对外返回请求里的账号 `pt_pin`，不再把 JDLite 响应 `pt_pin`
  字段里的 32 位 `ept_pin` 透传给调用方，避免 API/调用方把 `ept_pin` 当成另一个
  账号再判一次不一致。`ept_pin` 仍通过独立字段返回。

## 签名组件 0.4.8 — 2026-12-27

- JDLite `ptLogin` 会把 32 位 `ept_pin` 放在 `pt_pin` 字段里返回；节点不再把这个
  值当成账号 `pt_pin` 做归属判断，改为由同一出口的 `islogin` 复核最终确认。
  这样 `jd_vWLjBHuFeyMR` 这类 32 位 `ept_pin` 账号不会被误报“票属于别的账号”。
- 真正的其它账号 pin（例如 `jd_other`）仍会在 `islogin` 前被直接拒绝。

## 签名组件 0.4.7 — 2026-12-27

- 换票返回的 `pt_pin` 与当前 CK 不一致时，错误信息带上京东实际返回的 `pt_pin`
  和当前 CK 的期望 `pin`，方便判断是否把另一个京东号的 `wskey/pin_hash` 贴到了
  当前 CK；仍不返回 `pt_key`。换票逻辑不变。

## 签名组件 0.4.6 — 2026-12-27

- **换票整条链下沉到节点**：新增 `POST /v1/jskey/refresh`（`signers.jskey_refresh`）。节点在本机经 `egress_iface` 对应网卡代理执行 `wmHome → newUserInfo → ptLogin`，可选 `islogin` 复核后只把换出的 `pt_key` 返回给调用方；节点未启用网卡代理时直接失败，没有直连兜底。
- 测试签名批次（Runner 注入 `JDN_SIGN_NODE_URL/TOKEN/IFACE`）的自动换票改走该接口；中心的 `ck_renew.py` 在测试模式只发一次本地签名网关请求，不再生成换票请求或做中心侧 `islogin`。
- 测试签名节点的 CK 提交校验（API `runCKProbe`）在配置了 `JDN_SIGN_NODE_TEST_ENDPOINTS` 时直接调用该接口，不再启动中心 `ck_pair_probe.py` 子进程；没有该映射的普通节点保留原路径。
- 签名组件版本 0.4.6；worker 版本仍为 3.0.3。

## 3.0.3 — 2026-12-26

- **签名组件源码内嵌进 `jdn` 二进制**：`signing/node_service`、`signing/jdoook`、`signing/tools` 与 `VERSION` 通过 `go:embed` 编入 worker；启动时释放到数据目录（旧镜像复用并逐文件覆盖 `/app/signing`），由 worker 看门狗托管 Python 签名服务。镜像不再单独 `COPY signing/`。
- **平台 API 一键升级契约保持不变**：登记/心跳仍上报 `upgrade_supported/upgrade_reason/upgrade_state`；`POST /agent/upgrade` 仍按 202 受理、下载校验、退出码 75 让位；中心 `GET /api/nodes/{id}/upgrade` 仍能探测签名 `/healthz` 并调用 `/v1/upgrade`。
- **旧测试节点迁移**：worker 升级到 3.0.3 即自动把内嵌 0.4.5 覆盖到旧 `/app/signing` 并让原入口脚本重启签名进程，不再依赖 `bootstrap/bridge/` 的 3.0.3 桥接 worker（保留仅作历史兼容）。
- 签名组件版本仍为 0.4.5，签名算法未改；`go test ./...`、`go vet ./...`、三架构交叉编译、Windows（Go 1.20）交叉编译通过。
- **Windows 构建补齐**：`make windows-check` / `make dist-windows` 同时构建 `amd64` 与 `386`；`jdn.exe` 使用 `-H=windowsgui`，`jdn-cli.exe` 为控制台程序；产出 `dist/jdn-node-3.0.3-windows-{amd64,386}.zip` 与 `README-WINDOWS.md`。Windows 仍不参与页面一键升级，仅支持手动替换。
- **部署模式**：默认 `compose.yaml` / `sudo ./deploy.sh` 保持单容器单网口；多网口多容器的一键入口为 `sudo ./deploy.sh --multi`（使用 `compose.multi-container.yaml` 与 `build-multi.sh`，自动探测默认路由网卡与另一张物理网卡）；单容器多网口继续使用 `compose.multi-nic.yaml`。`build.sh` 会读取 `.env`，设置 `JDN_SIGN_TOKEN` 时启用内嵌签名 sidecar。
- **修复 `--multi` 发布目录报错**：签名为 3.0.3 内嵌后，`build-multi.sh` 不再检查本地 `signing/` 源码目录；正式发布仓直接运行 `sudo ./deploy.sh --multi` 不会再报“构建上下文缺少本地签名/加密组件”。
- **签名令牌自动生成**：`build.sh` / `build-multi.sh`（即 `./deploy.sh`、`./deploy.sh --multi`）在 `JDN_SIGN_TOKEN` 为空时自动生成 64 个十六进制字符（32 字节）的令牌并写入 `.env`（不打印明文）；`.env` 不可写时退回本次临时令牌。直接 `docker compose` 部署仍需自行设置。
- **修复执行权限**：发布仓库中的 `.sh` 与 `bin/jdn-*` 之前以 `100644` 保存，`git pull` / zip 解压后会丢失执行位；现已在 Git 中改为 `100755`。`deploy.sh` 也会在启动时自动补执行位，并改用 `sh` 调用 `build.sh` / `build-multi.sh`，不再因执行位丢失误报“缺少 build-multi.sh”。
- **修复容器重建后的 Chromium 锁残留**：容器重建会改变默认 hostname，数据卷里的 `browser-profile/SingletonLock` 会让 Chromium 报“profile appears to be in use ... on another computer”，浏览器看门狗 30 秒循环重启；`entrypoint.sh` 启动时自动清理 `SingletonLock/SingletonCookie/SingletonSocket`，只删锁不动 profile 数据。
- **修复 3.0.3 bridge 同版本卡死**：bridge 临时 worker 的版本号被改成 3.0.3，`jdn-boot` 在数据卷里看到同版本就会一直保留它，导致新镜像不再提供 `/app/signing` 后 18089 永远起不来。`entrypoint.sh` 现在比较当前 worker 与镜像内 worker：版本相同但二进制哈希不同就移除 `bin/current`，让 `jdn-boot` 重新导入镜像里的正式 worker。
- `entrypoint.sh` 新增 `JDN_SIGN_EMBEDDED`（默认 1）：新镜像不再由入口脚本重复拉起签名服务，仅在显式设为 0 时保留旧守护逻辑。

## 3.0.2-sign-test.2 — 2026-12-26

- 测试节点版本：在正式节点 3.0.2 基础上加入本地签名组件 sidecar（0.4.5）。
- 签名组件自升级：`POST /v1/upgrade` 下载中心同源签名包，校验 sha256/size/包内版本并做语法预检；逐文件 copy-up 覆盖（overlayfs 下层目录不能 rename），旧代码备份 `.backup-*`，然后由入口脚本重启。
- 中心升级清单新增 `signing` 段；测试节点「一键升级」可按需升级 worker 和/或签名组件，保持节点离线/任务/升级锁门禁。
- **WebGL 修复**：签名包携带 Alpine Chromium 缺少的 SwiftShader Vulkan ICD（`libvk_swiftshader.so` + `vk_swiftshader_icd.json`），WebGL 会话启动前自动安装到 `/usr/lib/chromium/`；Dockerfile 补 `chromium-swiftshader`；WebGL 启动参数加 `--disable-vulkan-surface`。
- 0.3.0 旧节点首次用 `bootstrap/bridge/` 的 3.0.3 桥接 worker 引导一次；新增 `signing-bundle-0.4.5.tar.gz` 与 `manifest.json`。
- 新增单容器多网口入口 `entrypoint-multi-nic.sh` 与 `compose.multi-nic.yaml`：host 网络下
  自动探测/校验多张物理网卡，设置 `JDN_SIGN_IFACES` 交给签名 sidecar 按 `egress_iface`
  选出口；compose 的 `command` 只需写不同 `*.sh` 脚本名即可切换入口。
- 新增 `tests/test_upgrade.py`、中心 Go 签名升级单测。

## 3.0.2 — 2026-12-21

- 新增 armv7（32 位 ARM，`GOARCH=arm GOARM=7`）支持：发布仓新增 `bin/jdn-linux-armv7`、`bin/jdn-boot-linux-armv7`；镜像同时内置 amd64/arm64/armv7 三套 `jdn` 与 `jdn-boot`，容器入口按 `uname -m` 自动选择。
- `arch-exec.sh` 支持 `armv7l` / `armv7hf` / `armv8l` / `arm32v7` / `arm` 选择 armv7，`armv6l` 及更低架构明确报错退出；`build.sh` 新增 `host_arch` / `elf_expect` 与 `--print-arch` 自检，并核对三套制品的 ELF 类别与 `e_machine`。
- `Dockerfile`、`compose.yaml` 与文档同步三架构；`build.sh` 与镜像构建均可在无 Go 环境完成。armv7 仅支持 ARMv7 及以上，ARMv6/ARMv5 不提供制品。
- armv7 制品已经过交叉编译、ELF 校验与 qemu-arm 用户态验证，但尚未在真实 armv7 设备上运行；真机部署前可先用 `./build.sh --print-arch` 自检。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64`、`bin/jdn-linux-armv7`、`bin/jdn-boot-linux-amd64`、`bin/jdn-boot-linux-arm64`、`bin/jdn-boot-linux-armv7` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `3.0.2`。

## 3.0.1 — 2026-12-20

- 节点部署包支持 amd64/arm64 自动识别：镜像同时携带两种架构的 `jdn` 与 `jdn-boot`，容器入口 `jdn-arch` 按 `uname -m` 选择，不再依赖 BuildKit 注入的 `TARGETARCH`；compose 仍只需粘贴运行。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64`、`bin/jdn-boot-linux-amd64`、`bin/jdn-boot-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `3.0.1`。

## 3.0.0 — 2026-12-20

- 节点 3.0 基座：新增稳定启动器 `jdn-boot`（容器 PID1，不参与一键升级）与可替换 worker `jdn`；镜像内含 `bin/jdn-linux-<arch>` 与 `bin/jdn-boot-linux-<arch>`。
- 版本目录 `/data/bin/versions/<version>-<sha12>/`，`current` / `previous` 符号链接原子切换；启动健康只认 `/healthz` 的 `version` + `boot_id` + `ready=true`。新版本连续 2 次启动失败自动回滚并恢复 `/data` 身份与接入配置快照；运行期健康连续失败只重启当前版本。
- worker 新增 `POST /agent/upgrade`（Agent Bearer）：只接受中心 `api_base_url` 同源的 `/api/node-upgrade/artifact/<version>/<arch>`，后台下载并校验 sha256、size 与 `jdn version`，写 `requests/<upgrade_id>.json` 后以退出码 `75` 退出，由 `jdn-boot` 切换并重启。
- 心跳/登记新增 `arch`、`upgrade_supported`、`upgrade_reason`、`upgrade_state`；`/healthz` 增加 `version`/`boot_id`/`ready`；`/agent/status`、`/api/local/status` 增加版本与升级状态。
- **最低内存要求：2 GB**（Chromium + OpenVPN + worker 同时运行）。
- 首次部署 3.0 仍需手动重建容器一次；Ed25519 清单签名、中心 `node_upgrade_jobs`/drain/制品缓存尚未实现，节点侧字段已预留。

## 2.1.5 — 2026-12-19

- 新增节点出口换 IP 能力：`POST /agent/egress/rotate`（节点 Agent Bearer 鉴权），切换 macvlan `mv0` 的 MAC（本地管理地址）触发 SLAAC 重新下发 IPv6；等待新的全局 IPv6 与 RA 默认网关（最长 20 秒），补 `metric 50` 默认路由并立即重测出口；失败自动回滚旧 MAC；进程内互斥与 30 秒冷却（409 busy / 429 cooldown / 503 unsupported）。只改 macvlan 子接口，不触碰宿主物理网卡。
- `entrypoint.sh`：`MV_IFACE` 未设置时读取 `JDN_IFACE`，默认仍为 `mv0`；节点状态新增 `rotate{ready,iface,mac,last_at,last_error}`。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `2.1.5`。

## 2.1.4 — 2026-12-19

- 转发代理加固（API-060 BUG-08/22/23/24）：白名单命中后先解析目标域名并校验全部解析结果，拒绝回环、私有、链路本地（含 169.254.0.0/16 云元数据）、未指定与组播地址；拨号固定使用校验通过的 IP，CONNECT 与明文 HTTP 两条路径共用同一套校验，防止 DNS rebinding/SSRF。白名单按配置内容缓存，非法条目与裸域名（默认 443）在日志中告警；隧道转发记录读写错误，并新增单连接 2 GiB 流量与 1 小时时长上限（保留半关闭语义）。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `2.1.4`。

## 2.1.3 — 2026-12-19

- 转发目标白名单支持域名后缀通配（`*.example.com:port` 匹配根域及其子域），默认白名单补齐京东业务域（`.jd.com`、`.jd.hk`、`.jdpay.com`、`.360buyimg.com`、`.360buy.com`、`.isvjcloud.com`、`.jdl.com`、`.3.cn` 的 80/443）与 `ip.3322.net:80`；原有换票/出口探测目标保留。Scripts 的登录校验、自动续期换票、直接 requests/JA4 与活动页请求均可经节点转发，不再需要从 Runner 直连。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `2.1.3`。

## 2.1.2 — 2026-12-18

- Agent 请求签名升级：新增 `X-JDN-Nonce`，签名覆盖请求方法、路径、RawQuery、时间戳、nonce 与 body 哈希，服务端按规范化设备码与 nonce 防重放；中心 API 灰度期通过 `JDN_NODE_SIGNATURE_LEGACY=1` 兼容旧节点。
- 转发代理新增目标白名单，默认仅允许换票与出口探针使用的 7 个 HTTPS 目标，其他目标返回 403；可用 `forward_allowlist` 或环境变量 `JDN_FORWARD_ALLOWLIST` 覆盖。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION`、镜像标签与二进制 `version` 均为 `2.1.2`。

## 2.1.1 — 2026-12-17

- 心跳上报连接延迟：节点测量每次心跳请求的往返耗时，随下一次心跳以 `latency_ms` 上报；用户端节点卡片由「最后心跳」改为显示「连接延迟」，节点详情仍保留最后心跳。
- 接入配置解密保存后立即清除旧的「接入配置不完整」心跳错误提示，避免节点本地页在首次心跳成功前显示过期错误。
- 重新构建 `bin/jdn-linux-amd64`、`bin/jdn-linux-arm64` 并更新 `SHA256SUMS.txt`；`VERSION` 与二进制 `version` 均为 `2.1.1`。
- 方式一统一使用仓库根目录 `compose.yaml`（删除 `compose.single.yaml`），与 fnOS/通用 Compose 默认文件名一致；`README.md` 内嵌的 compose 代码同步更新。
- 修复构建长时间停在 `apk add ... chromium`：Alpine apk 源由 `mirrors.aliyun.com` 改为 `mirrors.huaweicloud.com`（阿里云对 apk 的 HTTP/1.1 下载约 0.5–0.6 MB/s，chromium 包约 113 MB，且 apk 输出被重定向到 `/dev/null`，看起来像卡死）；apk 输出不再重定向，并新增 `APK_MIRROR` 构建参数（`Dockerfile`、`compose.yaml`、`build.sh` 同步）。
- 修复方式一第 7 步下载发布包失败：构建目录有 `bin/` 与 `entrypoint.sh` 时直接拷贝本地文件；否则 `curl` 增加重试、超时、gzip 完整性校验与 GitHub 直连回退，并显示下载进度。

## 2.1.0 — 2026-12-17

正式版节点仓库（只保留节点相关文件，源码替换为二进制）：

- 仓库内容收敛为节点部署文件 + 预编译二进制：`bin/jdn-linux-amd64`、`bin/jdn-linux-arm64`、`Dockerfile`、`build.sh`、`entrypoint.sh`、`compose.yaml`、`.dockerignore`、`docs/node-deployment.md`。
- 不包含中心 API、WebUI、脚本库、Runner、节点 Go 源码、真实账号或任何凭据。
- `Dockerfile` 改为直接 `COPY bin/jdn-linux-${TARGETARCH}`；`build.sh` 按 `uname -m` 自动选择架构并传入 `TARGETARCH`，无需本机 Go（`ARCH=linux-arm64` 可覆盖）。
- `bin/SHA256SUMS.txt` 提供两个架构二进制的 SHA-256；`VERSION` 与二进制 `version` 输出均为 `2.1.0`。
- `README.md` 精简为面向普通用户的说明，适配两种部署方式：compose 直接填（`compose.single.yaml`）与拉取仓库后一键部署（克隆/压缩包 + `deploy.sh`）；下载命令带 GitHub 代理前缀，技术细节移到 `docs/node-deployment.md`。
- 新增 `deploy.sh`：一键构建并部署（自动检查 Docker、非 root 自动 `sudo` 重新执行），参数原样转发给 `build.sh`。
- `docs/node-deployment.md` 改写为面向普通用户的使用说明（准备 → 部署 → 接入 → 日常维护 → 排障 → 注意事项）。
- `Dockerfile` 移除 `# syntax=docker/dockerfile:1.7`（fnOS 等镜像源拉取 `docker/dockerfile` 前端镜像会 401），`TARGETARCH` 增加 `amd64` 默认兜底（BuildKit 仍自动注入目标架构）。
- 镜像内 Alpine apk 包源切换为 `https://mirrors.aliyun.com/alpine`（`Dockerfile` 与 `compose.single.yaml` 内联 Dockerfile 同步），避免 `dl-cdn.alpinelinux.org` 国内拉包失败。
- 基础镜像默认改为国内 IPv4 镜像 `docker.m.daocloud.io/library/alpine:3.20`（`Dockerfile`、`build.sh`、`compose.yaml`、`compose.single.yaml` 同步），避开 Docker Hub 直连与 IPv6 拉取失败；`compose.yaml` 增加 `pull_policy: build`。
- 新增 `compose.single.yaml`：单文件 compose（`build.dockerfile_inline` + 构建时经 `JDN_REPO` 仓库链接下载 v2.1.0 发布包，默认前缀 `ghproxy.q114.top`），只需这一个文件即可 `docker compose up` 构建部署。

## 2.1.0（节点组件）— 历史基线

- 节点组件此前版本（含同端口转发、Chromium CDP 中继、心跳/登记、OpenVPN 控制面、看门狗、本地配置页与出口检测）已作为 2.1.0 部署验证；本轮仅调整发布形态，节点运行逻辑未改。
