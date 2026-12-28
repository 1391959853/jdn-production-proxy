#!/bin/sh
# =============================================================================
# 多网口（host 网络）节点入口
#
# 在 compose 里用 command 选择本脚本即可（镜像 ENTRYPOINT 是 entrypoint.sh，
# 它会把第一个 .sh 参数转交给 /usr/local/bin 下的同名脚本）：
#
#   network_mode: host
#   privileged: true          # 至少需要 NET_ADMIN + NET_RAW
#   command: ["entrypoint-multi-nic.sh"]
#
# 与默认 entrypoint.sh 的 macvlan/mv0 模式不同，本脚本不建 mv0、不改宿主默认
# 路由；它把 host 网络里真实存在的物理网卡交给签名 sidecar（JDN_SIGN_IFACES），
# 由 sidecar 的本地代理用 SO_BINDTODEVICE 按请求选择出口。
#
# 自动探测：有 /sys/class/net/<if>/device 且 UP、至少有一个全局 IPv4/IPv6 地址的
# 网卡（排除 lo/网桥/veth/tun/macvlan 等虚拟接口）。可用 JDN_MULTI_IFACES 指定
# 逗号分隔的网卡列表（跳过自动探测），用 JDN_MULTI_EXCLUDE_IFACES 排除自动探测
# 中的网卡。默认出口优先 JDN_SIGN_DEFAULT_IFACE，其次宿主 IPv4 默认路由网卡，
# 再其次列表第一张。
#
# 注意：SO_BINDTODEVICE 只限制“从哪张卡发”，不负责造默认路由；只有带默认网关
# （或宿主已配策略路由）的网卡才能直接出网。脚本会检查并警告没有默认路由的网卡，
# 但不会修改宿主的策略路由。日志只打印接口和路由，不打印 token。
# =============================================================================
set -eu

# 生产节点禁止写 core dump，防止进程崩溃生成 GB 级 core 占满 eMMC。
ulimit -c 0 2>/dev/null || true

log() { echo "[multi-nic] $*"; }
die() { echo "[multi-nic] 错误：$*" >&2; exit 1; }

command -v ip >/dev/null 2>&1 || die "缺少 ip 命令（iproute2）"
SYSFS_NET=${JDN_SYSFS_NET:-/sys/class/net}
[ -d "$SYSFS_NET" ] || die "找不到 $SYSFS_NET"

LIST=""
add_iface() {
  name=$1
  [ -n "$name" ] || return 0
  case "$name" in
    ''|*[!A-Za-z0-9_.:@-]*) die "网卡名不合法：$name" ;;
  esac
  [ "$name" = "lo" ] && die "多网口入口不接受 lo"
  [ -d "$SYSFS_NET/$name" ] || die "网卡不存在：$name"
  case " $LIST " in
    *" $name "*) return 0 ;;
  esac
  LIST="${LIST:+$LIST }$name"
}

# 明确指定优先；否则自动探测宿主物理网卡。
RAW=${JDN_MULTI_IFACES:-}
if [ -n "$RAW" ]; then
  for name in $(printf '%s' "$RAW" | tr ',;' '  '); do
    add_iface "$name"
  done
else
  EXCLUDE=" $(printf '%s' "${JDN_MULTI_EXCLUDE_IFACES:-}" | tr ',;' '  ') "
  for d in "$SYSFS_NET"/*; do
    [ -d "$d" ] || continue
    name=${d##*/}
    [ "$name" = "lo" ] && continue
    case "$name" in
      docker*|veth*|br-*|virbr*|tun*|tap*|wg*|tailscale*|cni*|flannel*|cali*|vxlan*|dummy*)
        continue ;;
    esac
    case "$EXCLUDE" in
      *" $name "*) continue ;;
    esac
    # 仅物理/虚拟化网卡（有 device 链接）；macvlan/veth/bridge 等没有。
    [ -e "$d/device" ] || continue
    state=$(cat "$d/operstate" 2>/dev/null || echo down)
    [ "$state" = "down" ] && continue
    ip link show dev "$name" 2>/dev/null | grep -q '<[^>]*UP' || continue
    has_addr=0
    ip -4 -o addr show dev "$name" scope global 2>/dev/null | grep -q 'inet ' && has_addr=1
    if [ "$has_addr" = 0 ]; then
      ip -6 -o addr show dev "$name" scope global 2>/dev/null | grep -q 'inet6 ' && has_addr=1
    fi
    [ "$has_addr" = 1 ] || continue
    add_iface "$name"
  done
fi

[ -n "$LIST" ] || die "未发现可用的物理网卡（host 网络下需有已启用且带全局地址的网卡；可用 JDN_MULTI_IFACES 显式指定）"

# 生成逗号分隔列表，并校验默认网卡。
CSV=""
N=0
for name in $LIST; do
  CSV="${CSV:+$CSV,}$name"
  N=$((N + 1))
done

in_list() {
  case " $LIST " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

DEFAULT=${JDN_SIGN_DEFAULT_IFACE:-}
if [ -n "$DEFAULT" ] && ! in_list "$DEFAULT"; then
  log "警告：JDN_SIGN_DEFAULT_IFACE=$DEFAULT 不在本次网卡列表里，忽略"
  DEFAULT=""
fi
if [ -z "$DEFAULT" ]; then
  DEF_ROUTE=$(ip -4 route show default 2>/dev/null \
    | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
  if in_list "${DEF_ROUTE:-}"; then
    DEFAULT=$DEF_ROUTE
  else
    DEFAULT=${LIST%% *}
  fi
fi

log "多网口模式：$N 张网卡：$CSV；默认出口：$DEFAULT"
for name in $LIST; do
  V4=$(ip -4 -o addr show dev "$name" scope global 2>/dev/null \
    | awk '{print $4}' | paste -sd, - 2>/dev/null || true)
  V6=$(ip -6 -o addr show dev "$name" scope global 2>/dev/null \
    | awk '{print $4}' | paste -sd, - 2>/dev/null || true)
  R4=$(ip -4 route show default dev "$name" 2>/dev/null | head -n 1 || true)
  R6=$(ip -6 route show default dev "$name" 2>/dev/null | head -n 1 || true)
  log "  $name  v4=${V4:-无}  v6=${V6:-无}"
  if [ -z "$R4" ]; then
    log "  警告：$name 没有 IPv4 默认路由（主路由表）；SO_BINDTODEVICE 绑定该网卡可能 ENETUNREACH，"
    log "        需在宿主机为该网卡补默认网关或策略路由（见 README-TEST 的“多网口”一节）"
  else
    log "  $name IPv4 默认路由：$R4"
  fi
  if [ -z "$R6" ]; then
    log "  $name 没有 IPv6 默认路由（无 IPv6 出口时正常）"
  else
    log "  $name IPv6 默认路由：$R6"
  fi
done

JDN_SIGN_IFACES=$CSV
JDN_SIGN_DEFAULT_IFACE=$DEFAULT
JDN_SIGN_ENABLE_IFACE_PROXY=1
JDN_SKIP_NIC_SETUP=1
# worker 的出口显示/换 IP 目标指向默认物理网卡；物理网卡不是 macvlan，
# 因此 /agent/egress/rotate 会按 unsupported 返回（host 多网口模式请换 IP 用其他方式）。
JDN_IFACE=$DEFAULT
MV_IFACE=$DEFAULT
export JDN_SIGN_IFACES JDN_SIGN_DEFAULT_IFACE JDN_SIGN_ENABLE_IFACE_PROXY \
  JDN_SKIP_NIC_SETUP JDN_IFACE MV_IFACE

if [ "${JDN_MULTI_NIC_PRINT_ONLY:-0}" = "1" ]; then
  log "仅打印（JDN_MULTI_NIC_PRINT_ONLY=1），不启动服务"
  exit 0
fi

# 交给原入口完成签名 sidecar 守护和 jdn-boot 启动；JDN_SKIP_NIC_SETUP 会跳过
# entrypoint.sh 自带的 mv0/macvlan 配置。
exec /usr/local/bin/entrypoint.sh
