#!/bin/sh
# =============================================================================
# jdn 节点一键部署（默认：单容器单网口；仓库内已带预编译二进制，本机不需要 Go）
#
#   sudo ./build.sh              只构建镜像
#   sudo ./build.sh --run        构建并起容器（会打印访问地址）
#   sudo ./build.sh --down       停掉并移除容器（保留 /data 卷）
#   sudo ./build.sh --ip 192.168.1.253   指定容器 IP（跳过自动挑选）
#   sudo ./build.sh --iface eth0         指定桥接的物理网卡
#   ./build.sh --print-arch              只打印本机对应的制品架构（armv7 上机前的自检）
#
# 多网口多容器（A/B 两个容器，各走一张物理网卡）用：
#   sudo ./deploy.sh --multi
#
# 为什么要 sudo：容器用 host 网络 + privileged，需要在容器内建 macvlan 子接口。
#
# 脚本做完这些事：
#   1. 找默认网卡 → 网段 → 网关
#   2. 从 .254 往下 ARP 探测，找第一个没人用的地址
#   3. 挑一个本机已有的基础镜像，离线构建
#   4. 起容器（host 网络 + privileged），容器内可选自建 macvlan 子接口 mv0
#   5. 打印本地配置页地址（展示设备码/公钥并粘贴密文配置）
#
# 签名组件：JDN_SIGN_TOKEN 留空时首次 --run 会自动生成并写入 .env（不打印明文），
# worker 会把内嵌的签名源码释放到 /data/signing 并启动本地 sidecar（默认 18089）。
# =============================================================================
set -eu
cd "$(dirname "$0")"

# git 克隆或 zip 解压可能丢失执行位；这里补回，避免 Permission denied。
chmod +x ./build.sh ./build-multi.sh ./deploy.sh ./entrypoint.sh ./entrypoint-multi-nic.sh ./arch-exec.sh 2>/dev/null || true
chmod +x ./bin/jdn-linux-* ./bin/jdn-boot-linux-* 2>/dev/null || true

# 读取 .env（如存在）；签名 token 等运行参数会通过 --env-file 传给容器，不打印。
if [ -f .env ]; then
  set -a
  . ./.env
  set +a
fi

IMAGE=${IMAGE:-jdn-node}
# 镜像同时包含 amd64/arm64/armv7 三套二进制，运行期由 jdn-arch 自动选择；
# 这里按本机架构取版本号，并核对三套制品的 ELF 类别与 e_machine。
ARCHS="amd64 arm64 armv7"
NET=${NET:-jdnnet}
NAME=${NAME:-jdn-node}
VOLUME=${VOLUME:-jdn-data}
BASE=${BASE:-}
APK_MIRROR=${APK_MIRROR:-mirrors.huaweicloud.com}
DO_RUN=0
DO_DOWN=0
IP=""
IFACE=""
JDN_SIGN_ENABLED=${JDN_SIGN_ENABLED:-1}
JDN_SIGN_TOKEN=${JDN_SIGN_TOKEN:-}
JDN_SIGN_TOKEN_FILE=${JDN_SIGN_TOKEN_FILE:-}

log()  { printf '\033[36m→\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }

# ensure_sign_token [require]：没有 JDN_SIGN_TOKEN 时自动生成并写入 .env，
# 只提示已生成，不打印明文。require 表示即使设置 JDN_SIGN_TOKEN_FILE 也必须
# 提供 JDN_SIGN_TOKEN（多容器 compose 只读取 token 变量）。
ensure_sign_token() {
  if [ -n "${JDN_SIGN_TOKEN:-}" ]; then
    export JDN_SIGN_TOKEN
    return 0
  fi
  if [ "${1:-}" != "require" ] && [ -n "${JDN_SIGN_TOKEN_FILE:-}" ]; then
    return 0
  fi

  if command -v openssl >/dev/null 2>&1; then
    token=$(openssl rand -hex 32)
  else
    token=$(od -An -N32 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  fi
  [ -n "$token" ] || die "无法生成 JDN_SIGN_TOKEN（请安装 openssl 或提供 /dev/urandom）"

  written=0
  if [ -e .env ]; then
    if [ -w .env ]; then written=1; fi
  else
    if [ -w . ]; then written=1; fi
  fi

  if [ "$written" = "1" ]; then
    if [ ! -f .env ]; then
      (umask 077; : > .env) || die "无法创建 .env"
    fi
    if grep -q '^JDN_SIGN_TOKEN=' .env 2>/dev/null; then
      tmp_env=$(mktemp "${TMPDIR:-/tmp}/jdn-env.XXXXXX") || die "无法创建临时文件"
      if JDN_NEW_TOKEN="$token" awk '
        BEGIN { t=ENVIRON["JDN_NEW_TOKEN"] }
        /^JDN_SIGN_TOKEN=/ { if (!done) { print "JDN_SIGN_TOKEN=" t; done=1 } next }
        { print }
      ' .env > "$tmp_env"; then
        cat "$tmp_env" > .env
        rm -f "$tmp_env"
      else
        rm -f "$tmp_env"
        die "写入 .env 失败"
      fi
    else
      printf '\nJDN_SIGN_TOKEN=%s\n' "$token" >> .env || die "写入 .env 失败"
    fi
  fi

  JDN_SIGN_TOKEN=$token
  export JDN_SIGN_TOKEN
  if [ "$written" = "1" ]; then
    ok "已自动生成 JDN_SIGN_TOKEN 并写入 .env（不显示明文）"
  else
    warn "已临时生成 JDN_SIGN_TOKEN，但 .env 不可写，重启后会重新生成"
  fi
}

# host_arch <uname -m> → 规范架构 id；返回 2 表示低于 ARMv7，1 表示未知架构。
host_arch() {
  case "$1" in
    x86_64|amd64|x64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    armv7l|armv7|armv7hf|armv8l|arm32v7|arm) echo armv7 ;;
    armv6l|armv6|armv5*|armv4*) return 2 ;;
    *) return 1 ;;
  esac
}

# elf_expect <规范架构> → "ELF 类别 e_machine"（od 读到的两位小端十六进制）
elf_expect() {
  case "$1" in
    amd64) echo "02 3e00" ;;   # ELF64 + EM_X86_64(0x3e)
    arm64) echo "02 b700" ;;   # ELF64 + EM_AARCH64(0xb7)
    armv7) echo "01 2800" ;;   # ELF32 + EM_ARM(0x28)，GOARCH=arm GOARM=7
    *) return 1 ;;
  esac
}

# 架构自检优先于 docker 检查：没有 docker 的 armv7 板子也能先确认支持。
MACHINE=${JDN_UNAME:-$(uname -m)}
if [ "${1:-}" = "--print-arch" ]; then
  a=""; rc=0
  a=$(host_arch "$MACHINE") || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 2 ]; then die "不支持的宿主机架构：$MACHINE（32 位 ARM 需要 ARMv7 及以上）"; fi
    die "不支持的宿主机架构：$MACHINE（只支持 amd64/arm64/armv7）"
  fi
  echo "$a"
  exit 0
fi

while [ $# -gt 0 ]; do
  case "$1" in
    --run)    DO_RUN=1 ;;
    --down)   DO_DOWN=1 ;;
    --ip)     shift; IP=${1:?--ip 需要参数} ;;
    --iface)  shift; IFACE=${1:?--iface 需要参数} ;;
    --base)   shift; BASE=${1:?--base 需要参数} ;;
    -h|--help) awk 'NR>2{ if ($0 ~ /^# ={5,}/) exit; if ($0 ~ /^#/) print }' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
  shift
done

# ---------------------------------------------------------------- 前置检查
command -v docker >/dev/null 2>&1 || die "没装 docker"
docker info >/dev/null 2>&1 || die "docker 不可用（当前用户没权限？加 sudo）"
for arch in $ARCHS; do
  for name in jdn-linux-$arch jdn-boot-linux-$arch; do
    [ -x "bin/$name" ] || die "缺少或不可执行 bin/$name（仓库应同时包含 amd64、arm64、armv7 三套二进制）"
  done
done
[ -f arch-exec.sh ] && [ -f entrypoint.sh ] && [ -f entrypoint-multi-nic.sh ] && [ -f Dockerfile ] \
  || die "构建上下文缺少 arch-exec.sh、entrypoint.sh、entrypoint-multi-nic.sh 或 Dockerfile"

# ---------------------------------------------------------------- 架构
# 镜像同时带三套程序，启动时自动选择；这里只校验三套文件的 ELF 类别与 e_machine，
# 并取本机架构的程序版本作为镜像 tag。
HOST_ARCH=""; rc=0
HOST_ARCH=$(host_arch "$MACHINE") || rc=$?
if [ "$rc" -ne 0 ]; then
  if [ "$rc" -eq 2 ]; then die "不支持的宿主机架构：$MACHINE（32 位 ARM 需要 ARMv7 及以上）"; fi
  die "不支持的宿主机架构：$MACHINE（只支持 amd64/arm64/armv7）"
fi
for arch in $ARCHS; do
  spec=$(elf_expect "$arch") || die "内部错误：未知架构 $arch"
  want_class=${spec%% *}; want_em=${spec##* }
  for name in jdn-linux-$arch jdn-boot-linux-$arch; do
    file="bin/$name"
    got_class=$(od -An -tx1 -j4 -N1 "$file" 2>/dev/null | tr -d ' \n')
    got_em=$(od -An -tx1 -j18 -N2 "$file" 2>/dev/null | tr -d ' \n')
    { [ -n "$got_class" ] && [ "$got_class" = "$want_class" ] && [ "$got_em" = "$want_em" ]; } \
      || die "$file 不是 $arch ELF（class=$got_class e_machine=$got_em，期望 $want_class/$want_em），发布包或解压出错"
  done
done
log "本机架构：$HOST_ARCH（镜像同时包含 $ARCHS，运行期自动选择）"
# 版本号跟着包里的二进制走，避免「包是 3.0.3、镜像却打了 1.0.0」的漂移。
TAG=${TAG:-$(./bin/jdn-linux-$HOST_ARCH version 2>/dev/null || echo 3.0.3)}

# 节点 3.0 最低内存要求：2 GB（Chromium + OpenVPN + worker）。
if [ -r /proc/meminfo ]; then
  MEM_KB=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo)
  if [ -n "$MEM_KB" ] && [ "$MEM_KB" -lt 2097152 ]; then
    warn "检测到主机内存约 $((MEM_KB / 1024)) MB，低于节点 3.0 最低要求 2048 MB；运行可能不稳定"
  fi
fi

# ---------------------------------------------------------------- 停
if [ "$DO_DOWN" = "1" ]; then
  log "停止并移除容器 $NAME（/data 卷 $VOLUME 保留）"
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  ok "已停止。数据还在 $VOLUME 里，重新 --run 仍需按本地页流程接入。"
  exit 0
fi

# ---------------------------------------------------------------- 找网卡
if [ -z "$IFACE" ]; then
  IFACE=$(ip route show default 2>/dev/null | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
fi
[ -n "$IFACE" ] || die "找不到默认路由网卡，用 --iface 指定（ip link 看）"
ip link show "$IFACE" >/dev/null 2>&1 || die "网卡 $IFACE 不存在"
ok "网卡：$IFACE"

# ---------------------------------------------------------------- 找网段
LINK=$(ip -4 route show dev "$IFACE" scope link 2>/dev/null | awk '/proto kernel/ {print $1; exit}')
[ -n "$LINK" ] || die "网卡 $IFACE 上没有 IPv4 网段，无法建 macvlan"
SUBNET=$LINK
PREFIX=${LINK#*/}

GATEWAY=$(ip route show default 2>/dev/null | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
[ -n "$GATEWAY" ] || die "找不到网关"

case "$PREFIX" in
  24) IPRANGE="${SUBNET%.*/*}.240/28" ;;   # 192.168.1.0/24 → 192.168.1.240/28
  *)  IPRANGE="" ;;
esac
ok "网段：$SUBNET  网关：$GATEWAY"
if [ -z "$IPRANGE" ]; then
  warn "网段不是 /24（是 /$PREFIX），自动选 IP 不可靠。建议手动 --ip 指定一个空闲地址"
fi

# ---------------------------------------------------------------- 找空闲 IP
probe_free() {
  # 返回 0 = 空闲，1 = 被占
  if command -v arping >/dev/null 2>&1; then
    arping -c1 -w1 -I "$IFACE" "$1" >/dev/null 2>&1 && return 1
  else
    ping -c1 -W1 -I "$IFACE" "$1" >/dev/null 2>&1 && return 1
  fi
  return 0
}

if [ -z "$IP" ] && [ -n "$IPRANGE" ]; then
  BASE3=$(echo "$SUBNET" | cut -d/ -f1 | cut -d. -f1-3)
  log "从 .254 往下探测空闲地址…"
  for n in 254 253 252 251 250 249 248 247 246 245; do
    cand="$BASE3.$n"
    if probe_free "$cand"; then
      IP=$cand
      ok "选中：$IP（已确认无响应）"
      break
    fi
    warn "$cand 有响应，跳过"
  done
  [ -n "$IP" ] || die "尾部 10 个地址都被占了，用 --ip 手动指定"
fi
[ -n "$IP" ] || die "无法自动选 IP，用 --ip 指定"

# 容器出口方式：host 网络 + 容器内自建 macvlan 子接口。
# 不用 docker 的 macvlan 网络，原因见 entrypoint.sh 顶部注释（IPv6 sysctl 被锁）。

# ---------------------------------------------------------------- 基础镜像
if [ -z "$BASE" ]; then
  for cand in docker.m.daocloud.io/library/alpine:3.20 alpine:3.20 alpine:3.19 alpine:latest debian:12-slim debian:bookworm-slim ubuntu:24.04 ubuntu:22.04; do
    if docker image inspect "$cand" >/dev/null 2>&1; then BASE=$cand; break; fi
  done
fi
if [ -z "$BASE" ]; then
  warn "本机没有现成的基础镜像，将尝试拉取 docker.m.daocloud.io/library/alpine:3.20（国内 IPv4 镜像，需要能联网）"
  BASE=docker.m.daocloud.io/library/alpine:3.20
fi
ok "基础镜像：$BASE"

# ---------------------------------------------------------------- 构建
log "构建镜像 $IMAGE:$TAG（镜像内含 amd64/arm64/armv7 三套二进制，不联网、不编译源码）"
docker build \
  --build-arg BASE="$BASE" \
  --build-arg APK_MIRROR="$APK_MIRROR" \
  -t "$IMAGE:$TAG" \
  --label "jdn.version=$TAG" \
  --label "jdn.arch=multi" \
  . || die "构建失败"
ok "镜像已构建"

[ "$DO_RUN" = "1" ] || { echo; ok "构建完成。起容器：sudo $0 --run --ip $IP"; exit 0; }

# ---------------------------------------------------------------- 起容器
if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
  warn "容器 $NAME 已存在，先移除（/data 卷不动）"
  docker rm -f "$NAME" >/dev/null
fi

if [ "$JDN_SIGN_ENABLED" != "0" ]; then
  ensure_sign_token
fi

# .env 里的运行参数（含签名 token）通过 --env-file 传入，不打印；命令行只放固定项。
ENV_FILE_ARGS=""
if [ -f .env ]; then
  ENV_FILE_ARGS="--env-file .env"
fi
SIGN_ENV_ARGS=""
if [ -n "$JDN_SIGN_TOKEN" ]; then
  export JDN_SIGN_TOKEN
  SIGN_ENV_ARGS="$SIGN_ENV_ARGS -e JDN_SIGN_TOKEN"
fi
if [ -n "$JDN_SIGN_TOKEN_FILE" ]; then
  export JDN_SIGN_TOKEN_FILE
  SIGN_ENV_ARGS="$SIGN_ENV_ARGS -e JDN_SIGN_TOKEN_FILE"
fi

log "启动容器 $NAME（host 网络，出口 mv0 = $IP）"
docker run -d \
  --name "$NAME" \
  --network host \
  --privileged \
  $ENV_FILE_ARGS \
  -e PARENT_IFACE="$IFACE" \
  -e MV_IP="$IP" \
  -e MV_GATEWAY="$GATEWAY" \
  -e MV_PREFIX="$PREFIX" \
  -e JDN_IFACE=mv0 \
  -e JDN_DATA=/data \
  -e JDN_SIGN_ENABLED="$JDN_SIGN_ENABLED" \
  $SIGN_ENV_ARGS \
  -v "$VOLUME:/data" \
  --restart unless-stopped \
  "$IMAGE:$TAG" >/dev/null

sleep 2
if docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
  ok "容器运行中"
  echo
  echo "════════════════════════════════════════════════════"
  echo "  在这台机器（或同网段任一设备）的浏览器打开："
  echo
  echo "      http://$IP:8088"
  echo
  echo "  本地页会展示设备码与公钥；把用户端申请的密文配置粘贴进来，"
  echo "  节点用本机设备私钥解密接入。"
  echo
  echo "  这个地址是容器出口接口 mv0 的 IP，和宿主机同网段。"
  echo "  宿主机的 IP 也能打开（host 网络），两个都行。"
  echo "════════════════════════════════════════════════════"
else
  die "容器起来又挂了，看日志：docker logs $NAME"
fi
