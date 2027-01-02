#!/bin/sh
# =============================================================================
# JDN 节点一键部署（唯一部署入口）
#
#   sudo sh install.sh \
#     --center https://center.example --repo https://github.com/org/jdn-production-proxy \
#     --tag v3.1.0 --enroll-token <一次性凭据> \
#     [--name jdn-1] [--node-name <显示名>] [--data-dir /var/lib/jdn] \
#     [--iface enp2s0] [--ip 192.168.1.240] [--arch amd64|arm64|armv7]
#
# 规则：
#   - 一张物理网口 = 一个节点容器；容器内出口网卡统一为 jdn。
#   - 不接 host 网络、不接管理 bridge、不发布宿主机端口；节点无 WebUI。
#   - 自动探测网卡名、网段、网关、局域网空闲 IP、架构。
#   - 基础镜像源按候选顺序试拉（不测速）；Alpine APK 源测速选最快。
#   - 容器启动后由节点读取 /data/enroll.json（0600）向中心取加密配置。
# =============================================================================
set -eu

if [ "$(id -u)" != "0" ]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E sh "$0" "$@"
  fi
  echo "需要 root 权限：请用 sudo 执行" >&2
  exit 1
fi

CENTER=${CENTER_API_BASE:-}
REPO=${NODE_REPO:-}
TAG=${NODE_TAG:-}
ENROLL_TOKEN=${ENROLL_TOKEN:-}
NODE_NAME=${NODE_NAME:-}
DATA_ROOT=${JDN_DATA_DIR:-/var/lib/jdn}
HOST_IFACE=${HOST_IFACE:-}
WANT_IP=${JDN_NODE_IP:-}
WANT_GATEWAY=${JDN_NODE_GATEWAY:-}
WANT_ARCH=${JDN_ARCH:-}
BASE=${BASE:-}
APK_MIRROR=${APK_MIRROR:-}
CONTAINER_NAME=""
TMP_DIR=""
SRC=""
SUBNET=""
PREFIX=""
GATEWAY=""
ARCH=""
APK_ARCH=""
DOCKER_SUBNET=""
DOCKER_GATEWAY=""
DOCKER_IP=""
NETWORK=""
IMAGE=""
VERSION=""
DATA_DIR=""
CREATED_CONTAINER=0
CREATED_NETWORK=0
CREATED_DATA_DIR=0

log()  { printf '\033[36m→\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

# 失败回滚：只清理本次部署创建的容器、macvlan 网络和数据目录；镜像与已有节点不动。
# 数据目录删除会同时删掉本次写入的 enroll.json；若凭据已被容器消费，需要重新申请。
cleanup() {
  rc=$?
  set +e
  trap - EXIT INT TERM
  if [ "$rc" -ne 0 ]; then
    rolled=0
    if [ "$CREATED_CONTAINER" = "1" ] && [ -n "$CONTAINER_NAME" ]; then
      if docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1; then
        rolled=1
      elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
        printf '[回滚] 容器清理失败：%s\n' "$CONTAINER_NAME" >&2
      fi
    fi
    if [ "$CREATED_NETWORK" = "1" ] && [ -n "$NETWORK" ]; then
      if docker network rm "$NETWORK" >/dev/null 2>&1; then
        rolled=1
      elif docker network inspect "$NETWORK" >/dev/null 2>&1; then
        printf '[回滚] 网络清理失败：%s\n' "$NETWORK" >&2
      fi
    fi
    if [ "$CREATED_DATA_DIR" = "1" ] && [ -n "$DATA_DIR" ]; then
      if rm -rf "$DATA_DIR" 2>/dev/null; then
        rolled=1
      else
        printf '[回滚] 数据目录清理失败：%s\n' "$DATA_DIR" >&2
      fi
    fi
    if [ "$rolled" = "1" ]; then
      printf '[回滚] 安装失败，已清理本次创建的节点资源（镜像保留）；一次性 enroll 凭据若已被消费，请向中心重新申请安装命令。\n' >&2
    fi
  fi
  if [ -n "${TMP_DIR:-}" ]; then
    rm -rf "$TMP_DIR"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --center)          shift; CENTER=${1:?--center 需要参数} ;;
    --center=*)        CENTER=${1#*=} ;;
    --repo)            shift; REPO=${1:?--repo 需要参数} ;;
    --repo=*)          REPO=${1#*=} ;;
    --tag)             shift; TAG=${1:?--tag 需要参数} ;;
    --tag=*)           TAG=${1#*=} ;;
    --enroll-token)    shift; ENROLL_TOKEN=${1:?--enroll-token 需要参数} ;;
    --enroll-token=*)  ENROLL_TOKEN=${1#*=} ;;
    --name)            shift; CONTAINER_NAME=${1:?--name 需要参数} ;;
    --name=*)          CONTAINER_NAME=${1#*=} ;;
    --node-name)       shift; NODE_NAME=${1:?--node-name 需要参数} ;;
    --node-name=*)     NODE_NAME=${1#*=} ;;
    --arch)            shift; WANT_ARCH=${1:?--arch 需要参数} ;;
    --arch=*)          WANT_ARCH=${1#*=} ;;
    --data-dir)        shift; DATA_ROOT=${1:?--data-dir 需要参数} ;;
    --data-dir=*)      DATA_ROOT=${1#*=} ;;
    --iface)           shift; HOST_IFACE=${1:?--iface 需要参数} ;;
    --iface=*)         HOST_IFACE=${1#*=} ;;
    --ip)              shift; WANT_IP=${1:?--ip 需要参数} ;;
    --ip=*)            WANT_IP=${1#*=} ;;
    --gateway)         shift; WANT_GATEWAY=${1:?--gateway 需要参数} ;;
    --gateway=*)       WANT_GATEWAY=${1#*=} ;;
    --base)            shift; BASE=${1:?--base 需要参数} ;;
    --base=*)          BASE=${1#*=} ;;
    --apk-mirror)      shift; APK_MIRROR=${1:?--apk-mirror 需要参数} ;;
    --apk-mirror=*)    APK_MIRROR=${1#*=} ;;
    -h|--help)         usage; exit 0 ;;
    *)                 die "未知参数：$1（看 --help）" ;;
  esac
  shift
done

for cmd in docker curl tar awk sed sha256sum ip uname; do
  command -v "$cmd" >/dev/null 2>&1 || die "缺少命令：$cmd"
done
docker info >/dev/null 2>&1 || die "Docker 服务不可用"

case "$DATA_ROOT" in
  /*) ;;
  *) die "--data-dir 必须是绝对路径（当前 $DATA_ROOT）" ;;
esac
[ -n "$CENTER" ] || die "缺少 --center（中心 API 地址）"
case "$CENTER" in
  http://*|https://*) ;;
  *) die "--center 必须以 http:// 或 https:// 开头" ;;
esac
[ -n "$REPO" ] || die "缺少 --repo（节点仓库地址或本地目录）"
[ -n "$TAG" ] || die "缺少 --tag（固定发布标签）"
[ "$TAG" != "latest" ] || die "禁止使用 latest，必须固定 tag"
[ -n "$ENROLL_TOKEN" ] || die "缺少 --enroll-token"

# enroll.json 的 token 会作为 HTTP 头（X-JDN-Enroll-Token）发送；地址和节点名
# 也要避免控制字符。失败信息不回显取值，防止凭据进入日志。
case "$CENTER" in
  *[[:space:][:cntrl:]]*) die "中心 API 地址不能包含空白或控制字符" ;;
esac
case "$ENROLL_TOKEN" in
  *[[:space:][:cntrl:]]*) die "enroll token 不能包含空白或控制字符" ;;
esac
if [ -n "$NODE_NAME" ]; then
  case "$NODE_NAME" in
    *[[:cntrl:]]*) die "node-name 不能包含控制字符" ;;
  esac
fi

# ---------------------------------------------------------------- 架构
if [ -n "$WANT_ARCH" ]; then
  case "$WANT_ARCH" in
    amd64|x86_64) ARCH=amd64; APK_ARCH=x86_64 ;;
    arm64|aarch64) ARCH=arm64; APK_ARCH=aarch64 ;;
    armv7|armv7l|armhf) ARCH=armv7; APK_ARCH=armv7 ;;
    *) die "不支持的 --arch/JDN_ARCH：$WANT_ARCH（只支持 amd64/arm64/armv7）" ;;
  esac
  log "指定架构：$WANT_ARCH → $ARCH"
else
  MACHINE=${JDN_UNAME:-$(uname -m)}
  case "$MACHINE" in
    x86_64|amd64|x64)
      ARCH=amd64; APK_ARCH=x86_64 ;;
    aarch64|arm64)
      ARCH=arm64; APK_ARCH=aarch64 ;;
    armv7l|armv7|armv7hf|armv8l|arm32v7|arm)
      ARCH=armv7; APK_ARCH=armv7 ;;
    armv6l|armv6|armv5*|armv4*)
      die "不支持的宿主机架构：$MACHINE（32 位 ARM 需要 ARMv7 及以上）" ;;
    *)
      die "不支持的宿主机架构：$MACHINE（只支持 amd64/arm64/armv7）" ;;
  esac
  log "宿主机架构：$MACHINE → $ARCH"
fi

# ---------------------------------------------------------------- 拉取仓库
TAG_IS_COMMIT=0
case "$TAG" in
  *[!0-9a-f]*|'') ;;
  *) [ "${#TAG}" -eq 40 ] && TAG_IS_COMMIT=1 ;;
esac
case "$REPO" in
  http://*|https://*)
    REPO_URL=${REPO%.git}
    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/jdn-install.XXXXXX")
    if [ "$TAG_IS_COMMIT" = "1" ]; then
      URL="$REPO_URL/archive/$TAG.tar.gz"
    else
      URL="$REPO_URL/archive/refs/tags/$TAG.tar.gz"
    fi
    log "下载节点仓库：$TAG"
    curl -fsSL --retry 3 --connect-timeout 10 -o "$TMP_DIR/repo.tar.gz" "$URL" \
      || die "下载仓库失败：$URL"
    tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR" || die "解压仓库失败"
    SRC=$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | sed -n '1p')
    ;;
  *)
    [ -d "$REPO" ] || die "本地仓库目录不存在：$REPO"
    SRC=$(cd "$REPO" && pwd)
    ;;
esac
[ -n "$SRC" ] || die "找不到解压后的仓库目录"
[ -f "$SRC/VERSION" ] || die "仓库缺少 VERSION 文件"
VERSION=$(tr -d ' \r\n' < "$SRC/VERSION")
if [ "$TAG_IS_COMMIT" != "1" ]; then
  case "$TAG" in
    v[0-9]*|[0-9]*) [ "${TAG#v}" = "$VERSION" ] || die "仓库 VERSION=$VERSION 与 --tag=$TAG 不一致" ;;
  esac
fi
for f in Dockerfile entrypoint.sh arch-exec.sh bin/SHA256SUMS.txt \
  "bin/jdn-linux-$ARCH" "bin/jdn-boot-linux-$ARCH"; do
  [ -f "$SRC/$f" ] || die "仓库缺少文件：$f"
done
log "校验节点制品 SHA-256"
( cd "$SRC/bin" && sha256sum -c SHA256SUMS.txt >/dev/null ) || die "bin/SHA256SUMS.txt 校验失败"
ok "仓库 $TAG（$VERSION）已校验"

# ---------------------------------------------------------------- 基础镜像（只要求可拉取）
choose_base_image() {
  if [ -n "$BASE" ]; then
    if docker image inspect "$BASE" >/dev/null 2>&1; then return 0; fi
    log "拉取基础镜像：$BASE"
    docker pull "$BASE" >/dev/null || die "基础镜像无法拉取：$BASE"
    return 0
  fi
  for cand in docker.m.daocloud.io/library/alpine:3.20 docker.io/library/alpine:3.20 mirror.ccs.tencentyun.com/library/alpine:3.20; do
    if docker image inspect "$cand" >/dev/null 2>&1; then
      BASE=$cand
      return 0
    fi
  done
  for cand in docker.m.daocloud.io/library/alpine:3.20 docker.io/library/alpine:3.20 mirror.ccs.tencentyun.com/library/alpine:3.20; do
    log "尝试拉取基础镜像：$cand"
    if docker pull "$cand" >/dev/null 2>&1; then
      BASE=$cand
      return 0
    fi
  done
  die "所有候选基础镜像均无法拉取；可用 --base 指定可达的基础镜像"
}

# ---------------------------------------------------------------- Alpine APK 源测速
choose_apk_mirror() {
  if [ -n "$APK_MIRROR" ]; then return 0; fi
  best=""
  best_speed=0
  for mirror in mirrors.huaweicloud.com mirrors.aliyun.com mirrors.tuna.tsinghua.edu.cn mirrors.ustc.edu.cn dl-cdn.alpinelinux.org; do
    url="https://$mirror/alpine/v3.20/main/$APK_ARCH/APKINDEX.tar.gz"
    speed=$(curl -fsSL --connect-timeout 3 --max-time 10 -o /dev/null \
      -w '%{speed_download}' "$url" 2>/dev/null || true)
    case "$speed" in ''|*[!0-9.]*) speed=0 ;; esac
    if awk -v s="$speed" -v b="$best_speed" 'BEGIN { exit !(s > b) }'; then
      best_speed=$speed
      best=$mirror
    fi
  done
  [ -n "$best" ] || die "所有 Alpine APK 源都不可达；请用 --apk-mirror 手动指定"
  APK_MIRROR=$best
  log "Alpine APK 源测速选择：$APK_MIRROR（$(awk -v s="$best_speed" 'BEGIN{printf "%.0f", s/1024}') KB/s）"
}

# ---------------------------------------------------------------- 网卡/网段/网关
iface_subnet() {
  subnet=$(ip -4 route show dev "$1" scope link 2>/dev/null | awk '/proto kernel/ {print $1; exit}')
  if [ -n "$subnet" ]; then
    printf '%s\n' "$subnet"
    return 0
  fi
  addr=$(ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4; exit}')
  [ -n "$addr" ] || return 0
  awk -v cidr="$addr" 'BEGIN {
    split(cidr, p, "/"); split(p[1], o, ".");
    pref = p[2] + 0;
    num = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4];
    size = 2 ^ (32 - pref);
    block = int(num / size) * size;
    printf "%d.%d.%d.%d/%d\n", int(block/16777216)%256, int(block/65536)%256, int(block/256)%256, block%256, pref
  }'
}

iface_gateway() {
  gw=$(ip -4 route show default dev "$1" 2>/dev/null | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  if [ -z "$gw" ]; then
    gw=$(ip -4 route show table all dev "$1" 2>/dev/null | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  fi
  if [ -z "$gw" ] && command -v nmcli >/dev/null 2>&1; then
    gw=$(nmcli -g IP4.GATEWAY device show "$1" 2>/dev/null | sed -n '1p')
  fi
  printf '%s\n' "$gw"
}

list_physical_ifaces() {
  for d in /sys/class/net/*; do
    n=${d##*/}
    case "$n" in
      lo|docker*|br-*|veth*|tun*|wg*|virbr*|cni*|flannel*|cali*|podman*) continue ;;
    esac
    [ -e "$d/device" ] || continue
    ip link show dev "$n" 2>/dev/null | grep -q 'state UP' || continue
    [ -n "$(iface_subnet "$n")" ] || continue
    printf '%s\n' "$n"
  done
}

if [ -n "$HOST_IFACE" ]; then
  [ -e "/sys/class/net/$HOST_IFACE" ] || die "网卡不存在：$HOST_IFACE"
else
  candidates=$(list_physical_ifaces || true)
  count=$(printf '%s\n' "$candidates" | sed '/^$/d' | wc -l | tr -d ' ')
  [ "$count" -ge 1 ] || die "未找到已 UP 且有 IPv4 的物理网卡；请用 --iface 指定"
  if [ "$count" -gt 1 ]; then
    printf '检测到多张可用物理网卡：\n' >&2
    printf '%s\n' "$candidates" | sed 's/^/  - /' >&2
    die "请用 --iface 指定其中一张；每次命令只部署一张网口、一个容器"
  fi
  HOST_IFACE=$(printf '%s\n' "$candidates" | sed -n '1p')
fi
SUBNET=$(iface_subnet "$HOST_IFACE")
[ -n "$SUBNET" ] || die "网卡 $HOST_IFACE 没有 IPv4 网段"
PREFIX=${SUBNET#*/}
case "$PREFIX" in ''|*[!0-9]*) die "无法解析网段的前缀：$SUBNET" ;; esac
[ "$PREFIX" -ge 1 ] && [ "$PREFIX" -le 30 ] || die "网段 $SUBNET 前缀 /$PREFIX 不支持自动选 IP；请手工指定 --ip"
if [ -n "$WANT_GATEWAY" ]; then
  GATEWAY=$WANT_GATEWAY
else
  GATEWAY=$(iface_gateway "$HOST_IFACE")
fi
[ -n "$GATEWAY" ] || die "无法识别 $HOST_IFACE 的 IPv4 网关；请用 --gateway 指定"
log "网卡：$HOST_IFACE  网段：$SUBNET  网关：$GATEWAY"

ip_in_subnet() {
  awk -v ip="$1" -v cidr="$2" 'BEGIN {
    split(cidr, p, "/"); split(p[1], o, ".");
    pref = p[2] + 0;
    num = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4];
    size = 2 ^ (32 - pref);
    block = int(num / size) * size;
    split(ip, q, ".");
    v = ((q[1] * 256 + q[2]) * 256 + q[3]) * 256 + q[4];
    exit !(v >= block && v < block + size)
  }'
}

probe_free() {
  if command -v arping >/dev/null 2>&1; then
    arping -c1 -w1 -I "$1" "$2" >/dev/null 2>&1 && return 1
    return 0
  fi
  if command -v ping >/dev/null 2>&1; then
    ping -c1 -W1 -I "$1" "$2" >/dev/null 2>&1 && return 1
    return 0
  fi
  return 2
}

choose_free_ip() {
  candidates=$(awk -v cidr="$SUBNET" -v gw="$GATEWAY" 'BEGIN {
    split(cidr, p, "/"); split(p[1], o, ".");
    pref = p[2] + 0;
    num = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4];
    size = 2 ^ (32 - pref);
    block = int(num / size) * size;
    first = block + 1;
    last = block + size - 2;
    n = 0;
    for (c = last; c >= first && n < 64; c--) {
      ip = sprintf("%d.%d.%d.%d", int(c/16777216)%256, int(c/65536)%256, int(c/256)%256, c%256);
      if (ip == gw) continue;
      print ip;
      n++;
    }
  }')
  if ! command -v arping >/dev/null 2>&1 && ! command -v ping >/dev/null 2>&1; then
    die "未安装 arping/ping，无法探测空闲 IP；请用 --ip 手工指定"
  fi
  host_ips=$(ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | sort -u)
  for cand in $candidates; do
    if printf '%s\n' "$host_ips" | grep -qx "$cand"; then continue; fi
    if probe_free "$HOST_IFACE" "$cand"; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

if [ -n "$WANT_IP" ]; then
  NODE_IP=$WANT_IP
  ip_in_subnet "$NODE_IP" "$SUBNET" || die "指定 IP $NODE_IP 不在网段 $SUBNET 内"
  [ "$NODE_IP" != "$GATEWAY" ] || die "指定 IP 与网关相同：$NODE_IP"
  if ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -qx "$NODE_IP"; then
    die "指定 IP 已是宿主机地址：$NODE_IP"
  fi
  if command -v arping >/dev/null 2>&1 || command -v ping >/dev/null 2>&1; then
    if ! probe_free "$HOST_IFACE" "$NODE_IP"; then
      die "指定 IP $NODE_IP 在局域网内已有响应；请换一个地址"
    fi
  fi
else
  NODE_IP=$(choose_free_ip) || die "网段 $SUBNET 尾部 64 个地址均被占用；请用 --ip 指定"
fi
log "局域网空闲 IP：$NODE_IP"

# ---------------------------------------------------------------- Docker 占位 IPAM
# 真实 LAN 地址/网关在容器内由 entrypoint 配置；Docker 网络只用一个不与现有网络
# 重叠的私有 /24 占位，避免两张网卡同网段时 Docker 报 Pool overlaps。
collect_used_cidrs() {
  {
    docker network ls -q 2>/dev/null | while read -r id; do
      docker network inspect --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' "$id" 2>/dev/null || true
    done
    ip -4 route show table all 2>/dev/null | awk '{print $1}'
    printf '%s\n' "$SUBNET"
  } | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' \
    | grep -v '^0\.0\.0\.0/0$' | sort -u || true
}

cidr_overlaps() {
  cand=$1; list=$2
  printf '%s\n' "$list" | awk -v cand="$cand" '
    function ipnum(s, a) { split(s, a, "."); return ((a[1]*256+a[2])*256+a[3])*256+a[4]; }
    function bounds(c, a, n, p, size, st) {
      split(c, a, "/"); n = ipnum(a[1]); p = a[2] + 0; size = 2 ^ (32 - p);
      st = int(n / size) * size; return st " " (st + size - 1);
    }
    BEGIN { split(bounds(cand), cb, " "); cs = cb[1]; ce = cb[2]; }
    /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ {
      split(bounds($0), eb, " ");
      if (cs <= eb[2] && eb[1] <= ce) bad = 1;
    }
    END { exit bad ? 0 : 1 }
  '
}

pick_docker_subnet() {
  used=$1
  for base in 10.250 10.251 10.252 10.253 10.254 10.255; do
    i=1
    while [ "$i" -le 254 ]; do
      cand="$base.$i.0/24"
      if ! cidr_overlaps "$cand" "$used"; then
        printf '%s\n' "$cand"
        return 0
      fi
      i=$((i + 1))
    done
  done
  return 1
}

USED_CIDRS=$(collect_used_cidrs)
DOCKER_SUBNET=$(pick_docker_subnet "$USED_CIDRS") || die "找不到未占用的 Docker 私有 /24，请检查现有网络/路由"
DOCKER_GATEWAY=${DOCKER_SUBNET%.0/24}.1
DOCKER_IP=${DOCKER_SUBNET%.0/24}.2
log "Docker 占位网段：$DOCKER_SUBNET（容器占位 IP $DOCKER_IP）"

# ---------------------------------------------------------------- 容器名/数据目录
if [ -n "$CONTAINER_NAME" ]; then
  printf '%s\n' "$CONTAINER_NAME" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$' \
    || die "--name 只能是字母数字开头，最长 63 字符（字母数字 _ . -）"
  if docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    die "容器已存在：$CONTAINER_NAME；不覆盖已有节点，请用 --name 指定新名字"
  fi
  if [ -e "$DATA_ROOT/$CONTAINER_NAME" ]; then
    die "数据目录已存在：$DATA_ROOT/$CONTAINER_NAME；不覆盖已有身份/配置"
  fi
else
  i=1
  while [ "$i" -le 999 ]; do
    cand="jdn-$i"
    if docker ps -a --format '{{.Names}}' | grep -qx "$cand"; then
      i=$((i + 1)); continue
    fi
    if [ -e "$DATA_ROOT/$cand" ]; then
      i=$((i + 1)); continue
    fi
    CONTAINER_NAME=$cand
    break
  done
  [ -n "$CONTAINER_NAME" ] || die "找不到空闲容器名（jdn-1..jdn-999）"
fi
DATA_DIR="$DATA_ROOT/$CONTAINER_NAME"
NETWORK="jdn-net-$CONTAINER_NAME"
log "容器名：$CONTAINER_NAME  数据目录：$DATA_DIR"

# ---------------------------------------------------------------- APK 源 / 基础镜像 / 构建
choose_apk_mirror
choose_base_image
log "基础镜像：$BASE  APK 源：$APK_MIRROR"

IMAGE="jdn-node:$VERSION"
log "构建节点镜像 $IMAGE"
docker build \
  --build-arg BASE="$BASE" \
  --build-arg APK_MIRROR="$APK_MIRROR" \
  -t "$IMAGE" \
  --label "jdn.version=$VERSION" \
  "$SRC" || die "镜像构建失败"

# ---------------------------------------------------------------- 写入 enroll.json（0600，不打印 token）
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}
CREATED_DATA_DIR=1
mkdir -p "$DATA_ROOT" "$DATA_DIR"
chmod 700 "$DATA_ROOT" "$DATA_DIR"
(
  umask 077
  {
    printf '{\n'
    printf '  "center_api_base": "%s",\n' "$(json_escape "$CENTER")"
    printf '  "enroll_token": "%s"' "$(json_escape "$ENROLL_TOKEN")"
    if [ -n "$NODE_NAME" ]; then
      printf ',\n  "node_name": "%s"' "$(json_escape "$NODE_NAME")"
    fi
    printf ',\n  "protocol": 1\n}\n'
  } > "$DATA_DIR/enroll.json"
)
chmod 600 "$DATA_DIR/enroll.json"
ok "已写入 enroll.json（0600，token 不显示）"

# ---------------------------------------------------------------- 创建 macvlan 网络并启动容器
if docker network inspect "$NETWORK" >/dev/null 2>&1; then
  docker network rm "$NETWORK" >/dev/null 2>&1 || die "Docker 网络已存在且无法清理：$NETWORK"
fi
CREATED_NETWORK=1
docker network create \
  -d macvlan \
  --subnet "$DOCKER_SUBNET" \
  --gateway "$DOCKER_GATEWAY" \
  -o parent="$HOST_IFACE" \
  "$NETWORK" >/dev/null || die "创建 macvlan 网络失败"

log "启动容器（一张网口一个容器，无 host 网络/管理 bridge/宿主端口）"
CREATED_CONTAINER=1
docker run -d \
  --name "$CONTAINER_NAME" \
  --hostname "$CONTAINER_NAME" \
  --restart unless-stopped \
  --privileged \
  --label jdn.node=true \
  --network "$NETWORK" \
  --ip "$DOCKER_IP" \
  -v "$DATA_DIR:/data" \
  -e JDN_DATA=/data \
  -e JDN_ADDR=:8088 \
  -e TZ=Asia/Shanghai \
  -e JDN_BROWSER_BIN=chromium \
  -e JDN_OPENVPN_BIN=openvpn \
  -e JDN_EGRESS_IFACE=jdn \
  -e JDN_IFACE=jdn \
  -e MV_IFACE=jdn \
  -e JDN_EGRESS_IP="$NODE_IP" \
  -e JDN_EGRESS_PREFIX="$PREFIX" \
  -e JDN_EGRESS_GATEWAY="$GATEWAY" \
  -e JDN_DOCKER_EGRESS_IP="$DOCKER_IP" \
  -e JDN_DOCKER_SUBNET="$DOCKER_SUBNET" \
  -e JDN_SIGN_ENABLED=1 \
  -e JDN_SIGN_EMBEDDED=1 \
  -e JDN_SIGN_IFACES=jdn \
  -e JDN_SIGN_DEFAULT_IFACE=jdn \
  "$IMAGE" >/dev/null || die "容器启动失败"

wait_ready() {
  i=0
  while [ "$i" -lt 60 ]; do
    if docker exec "$CONTAINER_NAME" sh -c 'curl -fsS --max-time 3 http://127.0.0.1:8088/healthz >/dev/null 2>&1'; then
      return 0
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" != "true" ]; then
      return 1
    fi
    i=$((i + 1))
    sleep 2
  done
  return 1
}
if ! wait_ready; then
  docker logs --tail 80 "$CONTAINER_NAME" 2>&1 || true
  die "容器启动后健康检查未通过"
fi

# ---------------------------------------------------------------- 宿主机侧看护（可选 systemd）
install_host_watchdog() {
  command -v systemctl >/dev/null 2>&1 || { warn "未找到 systemctl，跳过宿主机看护安装"; return 0; }
  [ -d /run/systemd/system ] || { warn "systemd 未运行，跳过宿主机看护安装"; return 0; }
  mkdir -p /usr/local/sbin /etc/systemd/system
  cat > /usr/local/sbin/jdn-host-watchdog.sh <<'EOS'
#!/bin/sh
# 宿主侧看护：容器退出则拉起；IPv4 默认路由丢失则修复；健康检查连续失败 3 次则重启。
set -eu
for name in $(docker ps -a --filter label=jdn.node=true --format '{{.Names}}' 2>/dev/null); do
  state=$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || echo false)
  if [ "$state" != "true" ]; then
    docker start "$name" >/dev/null 2>&1 || true
    continue
  fi
  iface=$(docker exec "$name" printenv JDN_EGRESS_IFACE 2>/dev/null || true)
  gw=$(docker exec "$name" printenv JDN_EGRESS_GATEWAY 2>/dev/null || true)
  if [ -n "$iface" ] && [ -n "$gw" ]; then
    if ! docker exec "$name" ip -4 route show default 2>/dev/null | grep -q "dev $iface"; then
      docker exec "$name" ip -4 route replace default via "$gw" dev "$iface" metric 100 >/dev/null 2>&1 || true
    fi
  fi
  fail=/run/jdn-watchdog-$name.fail
  if docker exec "$name" sh -c 'curl -fsS --max-time 5 http://127.0.0.1:8088/healthz >/dev/null 2>&1'; then
    rm -f "$fail"
  else
    n=0
    [ -f "$fail" ] && n=$(cat "$fail" 2>/dev/null || echo 0)
    n=$((n + 1))
    echo "$n" > "$fail"
    if [ "$n" -ge 3 ]; then
      docker restart "$name" >/dev/null 2>&1 || true
      rm -f "$fail"
    fi
  fi
done
EOS
  chmod 0755 /usr/local/sbin/jdn-host-watchdog.sh
  cat > /etc/systemd/system/jdn-host-watchdog.service <<'EOS'
[Unit]
Description=JDN node host watchdog
After=docker.service
Wants=docker.service

[Service]
Type=oneshot
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/bin/sh /usr/local/sbin/jdn-host-watchdog.sh
EOS
  cat > /etc/systemd/system/jdn-host-watchdog.timer <<'EOS'
[Unit]
Description=Run JDN node host watchdog every minute

[Timer]
OnBootSec=60s
OnUnitActiveSec=60s
Persistent=true

[Install]
WantedBy=timers.target
EOS
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now jdn-host-watchdog.timer >/dev/null 2>&1 || warn "宿主机看护 timer 启用失败"
}
install_host_watchdog

echo
echo "════════════════════════════════════════════════════"
echo "  节点容器已启动：$CONTAINER_NAME"
echo "    物理网口：$HOST_IFACE → 容器内 jdn"
echo "    局域网 IP：$NODE_IP  网关：$GATEWAY  前缀：/$PREFIX"
echo "    数据目录：$DATA_DIR"
echo "    无 WebUI、无宿主端口；中心经 OpenVPN 访问节点 8088/18089"
echo "    等待中心配置/登记；查看日志：docker logs -f $CONTAINER_NAME"
echo "════════════════════════════════════════════════════"
