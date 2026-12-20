#!/bin/sh
# =============================================================================
# jdn 节点一键部署（正式版仓库：仓库内已带预编译二进制，本机不需要 Go）
#
#   sudo ./build.sh              只构建镜像
#   sudo ./build.sh --run        构建并起容器（会打印访问地址）
#   sudo ./build.sh --down       停掉并移除容器（保留 /data 卷）
#   sudo ./build.sh --ip 192.168.1.253   指定容器 IP（跳过自动挑选）
#   sudo ./build.sh --iface eth0         指定桥接的物理网卡
#   ARCH=linux-arm64 sudo -E ./build.sh  手工指定二进制架构（默认按 uname -m 自动挑）
#
# 为什么要 sudo：容器用 host 网络 + privileged，需要在容器内建 macvlan 子接口。
#
# 脚本做完这些事：
#   1. 找默认网卡 → 网段 → 网关
#   2. 从 .254 往下 ARP 探测，找第一个没人用的地址
#   3. 挑一个本机已有的基础镜像，离线构建
#   4. 起容器（host 网络 + privileged），容器内可选自建 macvlan 子接口 mv0
#   5. 打印本地配置页地址（展示设备码/公钥并粘贴密文配置）
# =============================================================================
set -eu
cd "$(dirname "$0")"

IMAGE=${IMAGE:-jdn-node}
# 架构：默认按本机 uname -m 选择仓库内的预编译二进制，可用 ARCH=linux-arm64 覆盖。
ARCH=${ARCH:-}
if [ -z "$ARCH" ]; then
  case "$(uname -m)" in
    x86_64|amd64)  ARCH=linux-amd64 ;;
    aarch64|arm64) ARCH=linux-arm64 ;;
    *) printf '\033[31m✗\033[0m 未知 CPU 架构 %s；请用 ARCH=linux-amd64 或 ARCH=linux-arm64 指定\n' "$(uname -m)" >&2; exit 1 ;;
  esac
fi
NODE_BIN="bin/jdn-$ARCH"
BOOT_BIN="bin/jdn-boot-$ARCH"
ARCH_NAME=${ARCH#linux-}
# 版本号跟着包里的二进制走，避免「包是 3.0.0、镜像却打了 1.0.0」的漂移。
TAG=${TAG:-$("$NODE_BIN" version 2>/dev/null || echo 3.0.0)}
NET=${NET:-jdnnet}
NAME=${NAME:-jdn-node}
VOLUME=${VOLUME:-jdn-data}
BASE=${BASE:-}
APK_MIRROR=${APK_MIRROR:-mirrors.huaweicloud.com}
DO_RUN=0
DO_DOWN=0
IP=""
IFACE=""

log()  { printf '\033[36m→\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --run)    DO_RUN=1 ;;
    --down)   DO_DOWN=1 ;;
    --ip)     shift; IP=${1:?--ip 需要参数} ;;
    --iface)  shift; IFACE=${1:?--iface 需要参数} ;;
    --base)   shift; BASE=${1:?--base 需要参数} ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
  shift
done

# ---------------------------------------------------------------- 前置检查
command -v docker >/dev/null 2>&1 || die "没装 docker"
docker info >/dev/null 2>&1 || die "docker 不可用（当前用户没权限？加 sudo）"
[ -f "$NODE_BIN" ] || die "缺少 $NODE_BIN（仓库应包含 bin/jdn-linux-amd64 与 bin/jdn-linux-arm64）"
[ -f "$BOOT_BIN" ] || die "缺少 $BOOT_BIN（3.0 仓库应包含 bin/jdn-boot-linux-amd64 与 bin/jdn-boot-linux-arm64）"
[ -f entrypoint.sh ] && [ -f Dockerfile ] || die "构建上下文缺少 entrypoint.sh 或 Dockerfile"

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
log "构建镜像 $IMAGE:$TAG（二进制 $NODE_BIN + $BOOT_BIN，不联网、不编译源码）"
docker build \
  --build-arg BASE="$BASE" \
  --build-arg APK_MIRROR="$APK_MIRROR" \
  --build-arg TARGETARCH="$ARCH_NAME" \
  -t "$IMAGE:$TAG" \
  --label "jdn.version=$TAG" \
  --label "jdn.arch=$ARCH_NAME" \
  . || die "构建失败"
ok "镜像已构建"

[ "$DO_RUN" = "1" ] || { echo; ok "构建完成。起容器：sudo $0 --run --ip $IP"; exit 0; }

# ---------------------------------------------------------------- 起容器
if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
  warn "容器 $NAME 已存在，先移除（/data 卷不动）"
  docker rm -f "$NAME" >/dev/null
fi

log "启动容器 $NAME（host 网络，出口 mv0 = $IP）"
docker run -d \
  --name "$NAME" \
  --network host \
  --privileged \
  -e PARENT_IFACE="$IFACE" \
  -e MV_IP="$IP" \
  -e MV_GATEWAY="$GATEWAY" \
  -e MV_PREFIX="$PREFIX" \
  -e JDN_IFACE=mv0 \
  -e JDN_DATA=/data \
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
