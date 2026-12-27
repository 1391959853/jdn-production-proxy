#!/bin/sh
# =============================================================================
# jdn 节点多网口多容器一键部署（正式节点 3.0.3 + 本地签名组件）
#
#   sudo ./build-multi.sh              只构建镜像
#   sudo ./build-multi.sh --run        构建并起两个容器（出口网卡自动探测）
#   sudo ./build-multi.sh --down       停掉并移除两个容器（数据卷保留）
#   sudo ./build-multi.sh --iface-a enp2s0 --iface-b enp3s0
#   sudo ./build-multi.sh --ip-a 192.168.1.253 --ip-b 192.168.2.253
#   ./build-multi.sh --print-arch      只打印本机对应的制品架构（上机前自检）
#
# 日常一键入口是 sudo ./deploy.sh --multi；本脚本也可直接使用。
#
# 两个容器各自使用：
#   - 一个 Docker macvlan 网络，直接接到指定物理网卡（容器内业务出口）；
#   - 一个管理 bridge 网络，只用于宿主机访问/发布本地页与签名 API；
#   - 独立数据卷、独立网络命名空间、独立 OpenVPN tun/端口。
# 容器内服务端口仍为节点 8088、签名 18089；宿主机发布端口默认：
#   A：8088 / 18089，B：8089 / 18090。
#
# 自动探测（.env 留空时）：
#   A 优先使用默认路由网卡，B 自动选另一张已启用且有 IPv4 的物理网卡；
#   网卡 IPv4 网段 → 网关 → 尾部 /24 地址池中第一个 ARP/ping 无响应地址。
# 签名令牌 JDN_SIGN_TOKEN 留空时首次 --run 自动生成并写入 .env（不打印明文）。
# 如网卡不是 /24、没有 IPv4 网关或无法自动选择，请在 .env 显式设置：
#   NODE_A_SUBNET / NODE_A_GATEWAY / NODE_A_IP（B 同理）。
#
# 为什么用 Docker macvlan：两个节点容器不能都 host 网络，否则会共享 tun0、
# 端口和路由；macvlan 让每个容器有独立网络命名空间，同时从指定物理网卡出网。
# =============================================================================
set -eu
cd "$(dirname "$0")"

# git 克隆或 zip 解压可能丢失执行位；这里补回，避免 Permission denied。
chmod +x ./build.sh ./build-multi.sh ./deploy.sh ./entrypoint.sh ./entrypoint-multi-nic.sh ./arch-exec.sh 2>/dev/null || true
chmod +x ./bin/jdn-linux-* ./bin/jdn-boot-linux-* 2>/dev/null || true

# 先读取 .env，再用默认值兜底（token 不打印）。
if [ -f .env ]; then
  set -a
  . ./.env
  set +a
fi

IMAGE=${IMAGE:-jdn-node-sign-test}
ARCHS="amd64 arm64 armv7"
BASE=${BASE:-}
APK_MIRROR=${APK_MIRROR:-mirrors.huaweicloud.com}

# 两个容器的固定名称/网络/卷名；compose.multi-container.yaml 必须保持一致。
NODE_A_NAME=jdn-node-sign-test-a
NODE_B_NAME=jdn-node-sign-test-b
NODE_A_NETWORK=jdn-node-sign-test-net-a
NODE_B_NETWORK=jdn-node-sign-test-net-b
MGMT_NETWORK=jdn-node-sign-test-mgmt
NODE_A_VOLUME=jdn-data-sign-test-a
NODE_B_VOLUME=jdn-data-sign-test-b

# A/B 出口网卡留空时自动探测（优先 A 走默认路由网卡，B 选另一张物理网卡）。
NODE_A_IFACE=${NODE_A_IFACE:-}
NODE_B_IFACE=${NODE_B_IFACE:-}
NODE_A_SUBNET=${NODE_A_SUBNET:-}
NODE_A_GATEWAY=${NODE_A_GATEWAY:-}
NODE_A_IP=${NODE_A_IP:-}
NODE_B_SUBNET=${NODE_B_SUBNET:-}
NODE_B_GATEWAY=${NODE_B_GATEWAY:-}
NODE_B_IP=${NODE_B_IP:-}

# Docker IPAM 用的私有子网（与真实 LAN 解耦；两张网卡同网段时也不会重叠）。
DOCKER_A_SUBNET=${DOCKER_A_SUBNET:-}
DOCKER_A_GATEWAY=${DOCKER_A_GATEWAY:-}
DOCKER_A_IP=${DOCKER_A_IP:-}
DOCKER_B_SUBNET=${DOCKER_B_SUBNET:-}
DOCKER_B_GATEWAY=${DOCKER_B_GATEWAY:-}
DOCKER_B_IP=${DOCKER_B_IP:-}
DOCKER_MGMT_SUBNET=${DOCKER_MGMT_SUBNET:-}

NODE_A_HTTP_PORT=${NODE_A_HTTP_PORT:-8088}
NODE_A_SIGN_PORT=${NODE_A_SIGN_PORT:-18089}
NODE_B_HTTP_PORT=${NODE_B_HTTP_PORT:-8089}
NODE_B_SIGN_PORT=${NODE_B_SIGN_PORT:-18090}

JDN_SIGN_TOKEN=${JDN_SIGN_TOKEN:-}

DO_RUN=0
DO_DOWN=0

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

# port_in_use <port>：启动前避免与宿主机现有服务抢占同一端口。
port_in_use() {
  port=$1
  if command -v ss >/dev/null 2>&1; then
    ss -ltn 2>/dev/null | awk -v p=":$port" '$4 ~ p"$" {found=1} END {exit !found}'
  elif command -v netstat >/dev/null 2>&1; then
    netstat -ltn 2>/dev/null | awk -v p=":$port" '$4 ~ p"$" {found=1} END {exit !found}'
  else
    return 1
  fi
}

# iface_subnet <iface> → 该网卡的 IPv4 直连网段（如 192.168.1.0/24）。
iface_subnet() {
  ip -4 route show dev "$1" scope link 2>/dev/null \
    | awk '/proto kernel/ {print $1; exit}'
}

# list_physical_ipv4_ifaces：列出可用于容器出口的物理网卡（已 UP 且有 IPv4）。
list_physical_ipv4_ifaces() {
  for d in /sys/class/net/*; do
    n=${d##*/}
    [ "$n" = "lo" ] && continue
    [ -e "$d/device" ] || continue
    ip link show dev "$n" 2>/dev/null | grep -q 'state UP' || continue
    [ -n "$(iface_subnet "$n")" ] || continue
    printf '%s\n' "$n"
  done
}

# default_route_iface：宿主机默认路由使用的网卡。
default_route_iface() {
  ip -4 route show default 2>/dev/null \
    | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}'
}

# pick_other_iface <exclude>：从候选网卡里挑第一张不等于 exclude 的。
pick_other_iface() {
  exclude=$1
  for n in $(list_physical_ipv4_ifaces); do
    if [ "$n" != "$exclude" ]; then
      echo "$n"
      return 0
    fi
  done
  return 1
}

# auto_pick_ifaces：NODE_A_IFACE / NODE_B_IFACE 留空时自动选择。
auto_pick_ifaces() {
  DEFAULT_IFACE=$(default_route_iface)
  if [ -z "$NODE_A_IFACE" ]; then
    for n in $(list_physical_ipv4_ifaces); do
      if [ "$n" = "$DEFAULT_IFACE" ] && [ "$n" != "$NODE_B_IFACE" ]; then
        NODE_A_IFACE=$n
        break
      fi
    done
    if [ -z "$NODE_A_IFACE" ]; then
      NODE_A_IFACE=$(pick_other_iface "$NODE_B_IFACE") || true
    fi
    [ -n "$NODE_A_IFACE" ] || die "未找到可用于 A 节点的物理网卡（需要已 UP 且有 IPv4 地址）"
  fi

  if [ -z "$NODE_B_IFACE" ]; then
    NODE_B_IFACE=$(pick_other_iface "$NODE_A_IFACE") || true
    [ -n "$NODE_B_IFACE" ] || die "只找到一张可用物理网卡 ${NODE_A_IFACE}；多网口多容器需要两张，请使用默认单容器部署，或再接入一张网卡 / 用 --iface-b 指定"
  fi

  [ "$NODE_A_IFACE" != "$NODE_B_IFACE" ] || die "两个容器必须使用不同出口网卡（当前都是 $NODE_A_IFACE）"
  log "自动选择出口网卡：A=$NODE_A_IFACE  B=$NODE_B_IFACE"
}

# iface_gateway <iface>：优先取该网卡自己的默认网关，其次所有路由表，
# 最后才看邻居表中的 router 标记。避免误用另一张网卡的默认出口。
iface_gateway() {
  gw=$(ip -4 route show default dev "$1" 2>/dev/null \
    | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  if [ -z "$gw" ]; then
    gw=$(ip -4 route show table all dev "$1" 2>/dev/null \
      | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  fi
  if [ -z "$gw" ]; then
    # 没有默认路由但该网卡上有其他 via 路由时，取第一个 on-link 下一跳作为网关。
    gw=$(ip -4 route show dev "$1" 2>/dev/null \
      | awk '/ via / {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  fi
  if [ -z "$gw" ] && command -v nmcli >/dev/null 2>&1; then
    gw=$(nmcli -g IP4.GATEWAY device show "$1" 2>/dev/null | head -n 1)
  fi
  if [ -z "$gw" ]; then
    gw=$(ip -4 neigh show dev "$1" 2>/dev/null \
      | awk '/ router( |$)/ {print $1; exit}')
  fi
  echo "$gw"
}

# probe_free <iface> <ip>：返回 0 表示没响应（空闲），1 表示有响应。
probe_free() {
  if command -v arping >/dev/null 2>&1; then
    arping -c1 -w1 -I "$1" "$2" >/dev/null 2>&1 && return 1
    return 0
  fi
  if command -v ping >/dev/null 2>&1; then
    ping -c1 -W1 -I "$1" "$2" >/dev/null 2>&1 && return 1
    return 0
  fi
  warn "没有 arping/ping，无法探测 $2 是否被占用；继续使用"
  return 0
}

# choose_ip <iface> <subnet> <gateway> <explicit-ip> [skip-ip,...]
choose_ip() {
  iface=$1; subnet=$2; gateway=$3; explicit=$4; skip=${5:-}
  if [ -n "$explicit" ]; then
    echo "$explicit"
    return 0
  fi
  case "$subnet" in
    */24) ;;
    *) return 1 ;;
  esac
  base3=$(echo "$subnet" | cut -d/ -f1 | cut -d. -f1-3)
  for n in 254 253 252 251 250 249 248 247 246 245 244 243 242 241; do
    cand="$base3.$n"
    [ "$cand" = "$gateway" ] && continue
    case ",$skip," in *",$cand,"*) continue ;; esac
    if ip -4 addr show 2>/dev/null | grep -q "inet $cand/"; then
      continue
    fi
    if probe_free "$iface" "$cand"; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------- Docker IPAM
# 真实 LAN 网段/网关由物理网卡决定；Docker 网络只分配一个不冲突的私有 /24，
# 容器启动后由 entrypoint 换成真实 LAN 地址。这样：
#   * 两张网卡在同一个 LAN（同一网段）时不会触发 Pool overlaps；
#   * 主机已有 Docker 网络占用 LAN 网段时也不会冲突；
#   * 容器业务仍然从指定物理网卡、用真实 LAN 地址/网关出网。

collect_used_cidrs() {
  {
    docker network ls -q 2>/dev/null | while read -r id; do
      docker network inspect --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' "$id" 2>/dev/null
    done
    ip -4 route show table all 2>/dev/null | awk '{print $1}'
    printf '%s\n' "$NODE_A_SUBNET" "$NODE_B_SUBNET"
  } | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' \
    | grep -v '^0\.0\.0\.0/0$' | sort -u
}

# cidr_overlaps <candidate> <newline-list>：有重叠返回 0，没有返回 1。
cidr_overlaps() {
  cand=$1; list=$2
  printf '%s\n' "$list" | awk -v cand="$cand" '
    function ipnum(s, a) {
      split(s, a, ".");
      return ((a[1] * 256 + a[2]) * 256 + a[3]) * 256 + a[4];
    }
    function bounds(c, a, n, p, size, st) {
      split(c, a, "/");
      n = ipnum(a[1]);
      p = a[2] + 0;
      size = 2 ^ (32 - p);
      st = int(n / size) * size;
      return st " " (st + size - 1);
    }
    BEGIN {
      split(bounds(cand), cb, " ");
      cs = cb[1]; ce = cb[2];
    }
    /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ {
      split(bounds($0), eb, " ");
      if (cs <= eb[2] && eb[1] <= ce) bad = 1;
    }
    END { exit bad ? 0 : 1 }
  '
}

# pick_docker_subnet <used-list>：挑一个未被占用的私有 /24。
pick_docker_subnet() {
  used=$1
  for base in 10.250 10.251 10.252 10.253 10.254 10.255; do
    i=1
    while [ "$i" -le 254 ]; do
      cand="$base.$i.0/24"
      if ! cidr_overlaps "$cand" "$used"; then
        echo "$cand"
        return 0
      fi
      i=$((i + 1))
    done
  done
  return 1
}

# docker_subnet_ok <label> <cidr>：必须是 /24，且不与现有网络/另一张网卡的真实 LAN 重叠。
docker_subnet_ok() {
  label=$1; cidr=$2
  case "$cidr" in
    */24) ;;
    *) die "$label 必须是 /24（当前 $cidr）" ;;
  esac
  if cidr_overlaps "$cidr" "$USED_CIDRS"; then
    die "$label=$cidr 与现有 Docker 网络或真实 LAN 网段重叠；换一个地址或留空让脚本自动选择"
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
    --run)     DO_RUN=1 ;;
    --down)    DO_DOWN=1 ;;
    --ip)      shift; NODE_A_IP=${1:?--ip 需要参数} ;;
    --iface)   shift; NODE_A_IFACE=${1:?--iface 需要参数} ;;
    --ip-a)    shift; NODE_A_IP=${1:?--ip-a 需要参数} ;;
    --iface-a) shift; NODE_A_IFACE=${1:?--iface-a 需要参数} ;;
    --ip-b)    shift; NODE_B_IP=${1:?--ip-b 需要参数} ;;
    --iface-b) shift; NODE_B_IFACE=${1:?--iface-b 需要参数} ;;
    --base)    shift; BASE=${1:?--base 需要参数} ;;
    -h|--help) awk 'NR>2{ if ($0 ~ /^# ={5,}/) exit; if ($0 ~ /^#/) print }' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
  shift
done

command -v docker >/dev/null 2>&1 || die "没装 docker"
docker info >/dev/null 2>&1 || die "docker 不可用（当前用户没权限？加 sudo）"

# 停止路径不依赖镜像/架构/网络探测，尽量可靠。
if [ "$DO_DOWN" = "1" ]; then
  log "停止并移除两个节点容器（数据卷保留）"
  docker rm -f "$NODE_A_NAME" "$NODE_B_NAME" >/dev/null 2>&1 || true
  for net in "$NODE_A_NETWORK" "$NODE_B_NETWORK" "$MGMT_NETWORK"; do
    docker network rm "$net" >/dev/null 2>&1 || true
  done
  ok "已停止。数据还在 $NODE_A_VOLUME、$NODE_B_VOLUME 里，重新部署仍需按本地页流程接入。"
  exit 0
fi

docker compose version >/dev/null 2>&1 || die "需要 Docker Compose v2（docker compose version 失败）"

for arch in $ARCHS; do
  for name in jdn-linux-$arch jdn-boot-linux-$arch; do
    [ -x "bin/$name" ] || die "缺少或不可执行 bin/$name（仓库应同时包含 amd64、arm64、armv7 三套二进制）"
  done
done
[ -f arch-exec.sh ] && [ -f entrypoint.sh ] && [ -f entrypoint-multi-nic.sh ] && [ -f Dockerfile ] \
  && [ -f compose.multi-container.yaml ] \
  || die "构建上下文缺少 arch-exec.sh、entrypoint.sh、entrypoint-multi-nic.sh、Dockerfile 或 compose.multi-container.yaml"
# 3.0.3 起签名/加密组件通过 go:embed 内嵌在 bin/jdn-linux-* 里，运行时释放，
# 构建上下文不再需要 signing/ 目录；这里的 signing-bundle-*.tar.gz 仅作独立升级包。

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
TAG=${TAG:-$(./bin/jdn-linux-$HOST_ARCH version 2>/dev/null || echo 3.0.3)}

# 两个节点各自带 Chromium + Xvfb + 签名服务，建议至少 8 GB。
if [ -r /proc/meminfo ]; then
  MEM_KB=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo)
  if [ -n "$MEM_KB" ] && [ "$MEM_KB" -lt 8388608 ]; then
    warn "检测到主机内存约 $((MEM_KB / 1024)) MB；两个节点各含 Chromium 签名服务，建议至少 8192 MB"
  fi
fi

if [ "$DO_RUN" = "1" ]; then
  ensure_sign_token require
  auto_pick_ifaces
  for spec in "A:$NODE_A_IFACE" "B:$NODE_B_IFACE"; do
    label=${spec%%:*}; iface=${spec#*:}
    ip link show dev "$iface" >/dev/null 2>&1 \
      || die "$label 出口网卡 $iface 不存在；检查 ip -br link 或修改 .env / --iface-a --iface-b"
  done

  [ -n "$NODE_A_SUBNET" ] || NODE_A_SUBNET=$(iface_subnet "$NODE_A_IFACE")
  [ -n "$NODE_B_SUBNET" ] || NODE_B_SUBNET=$(iface_subnet "$NODE_B_IFACE")
  [ -n "$NODE_A_SUBNET" ] || die "无法识别 $NODE_A_IFACE 的 IPv4 网段；在 .env 设置 NODE_A_SUBNET"
  [ -n "$NODE_B_SUBNET" ] || die "无法识别 $NODE_B_IFACE 的 IPv4 网段；在 .env 设置 NODE_B_SUBNET"

  [ -n "$NODE_A_GATEWAY" ] || NODE_A_GATEWAY=$(iface_gateway "$NODE_A_IFACE")
  [ -n "$NODE_B_GATEWAY" ] || NODE_B_GATEWAY=$(iface_gateway "$NODE_B_IFACE")
  # 第二网卡没有自己的默认路由时，如果两张网卡在同一网段，可共用同一网关。
  if [ -z "$NODE_A_GATEWAY" ] && [ -n "$NODE_B_GATEWAY" ] \
     && [ "$NODE_A_SUBNET" = "$NODE_B_SUBNET" ]; then
    NODE_A_GATEWAY=$NODE_B_GATEWAY
  fi
  if [ -z "$NODE_B_GATEWAY" ] && [ -n "$NODE_A_GATEWAY" ] \
     && [ "$NODE_A_SUBNET" = "$NODE_B_SUBNET" ]; then
    NODE_B_GATEWAY=$NODE_A_GATEWAY
  fi
  [ -n "$NODE_A_GATEWAY" ] || die "无法识别 $NODE_A_IFACE 的 IPv4 网关；在 .env 设置 NODE_A_GATEWAY"
  [ -n "$NODE_B_GATEWAY" ] || die "无法识别 $NODE_B_IFACE 的 IPv4 网关；在 .env 设置 NODE_B_GATEWAY（默认出口为 $NODE_A_IFACE，B 仍需自己的网关）"

  NODE_A_PREFIX=${NODE_A_PREFIX:-${NODE_A_SUBNET#*/}}
  NODE_B_PREFIX=${NODE_B_PREFIX:-${NODE_B_SUBNET#*/}}
  case "$NODE_A_PREFIX" in ''|*[!0-9]*) die "NODE_A_SUBNET 必须是 CIDR（如 192.168.1.0/24），当前 $NODE_A_SUBNET" ;; esac
  case "$NODE_B_PREFIX" in ''|*[!0-9]*) die "NODE_B_SUBNET 必须是 CIDR（如 192.168.1.0/24），当前 $NODE_B_SUBNET" ;; esac

  USED_CIDRS=$(collect_used_cidrs)
  if [ -n "$DOCKER_A_SUBNET" ]; then
    docker_subnet_ok DOCKER_A_SUBNET "$DOCKER_A_SUBNET"
  else
    DOCKER_A_SUBNET=$(pick_docker_subnet "$USED_CIDRS") \
      || die "找不到未占用的 Docker 私有 /24，请设置 DOCKER_A_SUBNET 等变量"
  fi
  USED_CIDRS="$USED_CIDRS
$DOCKER_A_SUBNET"
  if [ -n "$DOCKER_B_SUBNET" ]; then
    docker_subnet_ok DOCKER_B_SUBNET "$DOCKER_B_SUBNET"
  else
    DOCKER_B_SUBNET=$(pick_docker_subnet "$USED_CIDRS") \
      || die "找不到未占用的 Docker 私有 /24，请设置 DOCKER_B_SUBNET 等变量"
  fi
  USED_CIDRS="$USED_CIDRS
$DOCKER_B_SUBNET"
  if [ -n "$DOCKER_MGMT_SUBNET" ]; then
    docker_subnet_ok DOCKER_MGMT_SUBNET "$DOCKER_MGMT_SUBNET"
  else
    DOCKER_MGMT_SUBNET=$(pick_docker_subnet "$USED_CIDRS") \
      || die "找不到未占用的 Docker 私有 /24，请设置 DOCKER_MGMT_SUBNET"
  fi

  DOCKER_A_GATEWAY=${DOCKER_A_GATEWAY:-${DOCKER_A_SUBNET%.0/24}.1}
  DOCKER_A_IP=${DOCKER_A_IP:-${DOCKER_A_SUBNET%.0/24}.2}
  DOCKER_B_GATEWAY=${DOCKER_B_GATEWAY:-${DOCKER_B_SUBNET%.0/24}.1}
  DOCKER_B_IP=${DOCKER_B_IP:-${DOCKER_B_SUBNET%.0/24}.2}
fi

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

[ "$DO_RUN" = "1" ] || { echo; ok "构建完成。启动多容器：sudo ./deploy.sh --multi"; exit 0; }

# ---------------------------------------------------------------- 收尾旧容器
# 先移除本项目现有容器/网络再探测 IP 和端口，避免把自己的旧容器当成占用。
log "清理本项目的旧容器和网络（数据卷保留）"
docker rm -f "$NODE_A_NAME" "$NODE_B_NAME" >/dev/null 2>&1 || true
for net in "$NODE_A_NETWORK" "$NODE_B_NETWORK" "$MGMT_NETWORK"; do
  docker network rm "$net" >/dev/null 2>&1 || true
done

NODE_A_IP=$(choose_ip "$NODE_A_IFACE" "$NODE_A_SUBNET" "$NODE_A_GATEWAY" "$NODE_A_IP") \
  || die "无法为 $NODE_A_IFACE 自动选择空闲 IP；在 .env 设置 NODE_A_IP"
NODE_B_IP=$(choose_ip "$NODE_B_IFACE" "$NODE_B_SUBNET" "$NODE_B_GATEWAY" "$NODE_B_IP" "$NODE_A_IP") \
  || die "无法为 $NODE_B_IFACE 自动选择空闲 IP；在 .env 设置 NODE_B_IP"
[ "$NODE_A_IP" != "$NODE_B_IP" ] \
  || die "A/B 出口 IP 相同（$NODE_A_IP）；同网段双网卡请在 .env 指定不同的 NODE_A_IP / NODE_B_IP"

for spec in "A:$NODE_A_IP:$NODE_A_SUBNET:$NODE_A_GATEWAY" "B:$NODE_B_IP:$NODE_B_SUBNET:$NODE_B_GATEWAY"; do
  label=${spec%%:*}; rest=${spec#*:}; ip=${rest%%:*}; rest=${rest#*:}; subnet=${rest%%:*}; gw=${rest##*:}
  [ "$ip" != "$gw" ] || die "$label 的容器 IP 与网关相同：$ip"
  ip -4 addr show 2>/dev/null | grep -q "inet $ip/" \
    && die "$label 的 IP $ip 已经配置在宿主机接口上，拒绝启动；请在 .env 设置另一个 NODE_${label}_IP"
  case "$subnet" in
    */24) ;;
    *) warn "$label 网段 $subnet 不是 /24，静态 IP $ip 需自行确认在该网段内" ;;
  esac
done

seen_ports=" "
for p in "$NODE_A_HTTP_PORT" "$NODE_A_SIGN_PORT" "$NODE_B_HTTP_PORT" "$NODE_B_SIGN_PORT"; do
  case "$seen_ports" in
    *" $p "*) die "宿主机发布端口重复：$p" ;;
  esac
  seen_ports="$seen_ports$p "
  if port_in_use "$p"; then
    die "宿主机端口 $p 已被占用，拒绝启动以免与现有服务冲突；检查 ss -lntp，必要时修改 .env 中的 NODE_*_PORT"
  fi
done

export IMAGE TAG BASE APK_MIRROR
export NODE_A_IFACE NODE_A_SUBNET NODE_A_GATEWAY NODE_A_IP NODE_A_PREFIX
export NODE_B_IFACE NODE_B_SUBNET NODE_B_GATEWAY NODE_B_IP NODE_B_PREFIX
export NODE_A_HTTP_PORT NODE_A_SIGN_PORT NODE_B_HTTP_PORT NODE_B_SIGN_PORT
export DOCKER_A_SUBNET DOCKER_A_GATEWAY DOCKER_A_IP
export DOCKER_B_SUBNET DOCKER_B_GATEWAY DOCKER_B_IP DOCKER_MGMT_SUBNET
export JDN_SIGN_TOKEN

log "启动双容器：A=$NODE_A_IFACE ($NODE_A_IP)  B=$NODE_B_IFACE ($NODE_B_IP)"
log "Docker IPAM：A=$DOCKER_A_SUBNET→$DOCKER_A_IP  B=$DOCKER_B_SUBNET→$DOCKER_B_IP  mgmt=$DOCKER_MGMT_SUBNET"
docker compose -f compose.multi-container.yaml up -d --no-build --remove-orphans \
  || die "docker compose 启动失败；查看 docker logs jdn-node-sign-test-a / jdn-node-sign-test-b"

wait_ready() {
  name=$1; i=0
  while [ "$i" -lt 30 ]; do
    if docker exec "$name" sh -c 'curl -fsS http://127.0.0.1:8088/healthz >/dev/null 2>&1 && curl -fsS http://127.0.0.1:18089/healthz >/dev/null 2>&1'; then
      return 0
    fi
    if ! docker ps --format '{{.Names}}' | grep -qx "$name"; then
      return 1
    fi
    i=$((i + 1))
    sleep 2
  done
  return 1
}

NODE_A_FAIL=0
NODE_B_FAIL=0
wait_ready "$NODE_A_NAME" || NODE_A_FAIL=1
wait_ready "$NODE_B_NAME" || NODE_B_FAIL=1
if [ "$NODE_A_FAIL" = "1" ] || [ "$NODE_B_FAIL" = "1" ]; then
  docker logs --tail 80 "$NODE_A_NAME" 2>&1 || true
  docker logs --tail 80 "$NODE_B_NAME" 2>&1 || true
  die "容器启动后健康检查未通过；查看上面的日志"
fi

echo
echo "════════════════════════════════════════════════════"
echo "  两个节点容器已运行"
echo
echo "  A（默认出口）$NODE_A_IFACE"
echo "    本地页:      http://127.0.0.1:${NODE_A_HTTP_PORT}"
echo "    签名 API:    http://127.0.0.1:${NODE_A_SIGN_PORT}"
echo "    容器出口 IP: ${NODE_A_IP}  网关 ${NODE_A_GATEWAY}（Docker IPAM ${DOCKER_A_SUBNET}）"
echo "    容器内节点/签名端口: 8088 / 18089"
echo
echo "  B（第二出口）$NODE_B_IFACE"
echo "    本地页:      http://127.0.0.1:${NODE_B_HTTP_PORT}"
echo "    签名 API:    http://127.0.0.1:${NODE_B_SIGN_PORT}"
echo "    容器出口 IP: ${NODE_B_IP}  网关 ${NODE_B_GATEWAY}（Docker IPAM ${DOCKER_B_SUBNET}）"
echo "    容器内节点/签名端口: 8088 / 18089"
echo
echo "  数据卷: $NODE_A_VOLUME、$NODE_B_VOLUME（保留）"
echo "  默认路由检查："
echo -n "    A "; docker exec "$NODE_A_NAME" ip -4 route show default 2>/dev/null || true
echo -n "    B "; docker exec "$NODE_B_NAME" ip -4 route show default 2>/dev/null || true
echo "════════════════════════════════════════════════════"
