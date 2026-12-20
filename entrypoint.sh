#!/bin/sh
# =============================================================================
# 节点容器入口
#
# 形态：host 网络 + privileged，容器内可选自建 macvlan 子接口 mv0 作为业务出口。
# 控制面流量走 OpenVPN（jdn 内部启动，route-nopull + 仅控制网段路由）；
# 转发/浏览器等业务流量走节点默认路由（物理网卡或 mv0）。
#
# 本脚本只准备可选的 mv0 出口，然后 exec jdn-boot（3.0 稳定启动器）。
# jdn-boot 拉起可替换的 jdn serve worker；旧镜像没有 jdn-boot 时回退到 jdn serve。
# 浏览器、转发、OpenVPN 三个组件均由 worker 看门狗拉起与重启，不在这里后台启动。
# =============================================================================
set -eu

log() { echo "[entry] $*"; }

# ---- 可选：建 macvlan 业务出口 mv0 ------------------------------------
# 没有默认路由网卡或非特权运行时，跳过 mv0，节点仍用宿主默认路由做业务出口。
PARENT_IFACE=${PARENT_IFACE:-}
if [ -z "$PARENT_IFACE" ] && command -v ip >/dev/null 2>&1; then
  PARENT_IFACE=$(ip route show default 2>/dev/null \
    | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
fi

IFACE=${MV_IFACE:-${JDN_IFACE:-mv0}}
if [ -n "$PARENT_IFACE" ] && [ -d "/sys/class/net/$PARENT_IFACE" ] && command -v ip >/dev/null 2>&1; then
  log "父网卡：$PARENT_IFACE"
  if ip link show "$IFACE" >/dev/null 2>&1; then
    log "接口 $IFACE 已存在，复用"
  else
    if ip link add "$IFACE" link "$PARENT_IFACE" type macvlan mode bridge 2>/dev/null; then
      log "已创建 macvlan 子接口 $IFACE（父 $PARENT_IFACE）"
    else
      log "警告：创建 $IFACE 失败（可能缺少 NET_ADMIN），保留 $IFACE 名称但业务走宿主默认路由"
      IFACE=""
    fi
  fi
else
  log "未找到可用的父网卡，跳过 mv0；业务出口使用宿主默认路由"
  IFACE=""
fi

if [ -n "$IFACE" ]; then
  ip link set "$IFACE" up || true

  # 打开 IPv6 与 SLAAC（换 MAC 后由路由器重新分配前缀）
  sysctl -qw "net.ipv6.conf.$IFACE.disable_ipv6=0" || true
  sysctl -qw "net.ipv6.conf.$IFACE.accept_ra=2"    || true
  sysctl -qw "net.ipv6.conf.$IFACE.autoconf=1"     || true

  # 可选 IPv4：MV_IP 指定 mv0 地址，并用 metric 200 的默认路由优先走 mv0
  if [ -n "${MV_IP:-}" ]; then
    GW=${MV_GATEWAY:-}
    PREFIX=${MV_PREFIX:-24}
    if [ -z "$GW" ]; then
      GW=$(ip route show default 2>/dev/null \
        | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
    fi
    ip addr add "$MV_IP/$PREFIX" dev "$IFACE" 2>/dev/null || true
    [ -n "$GW" ] && ip route replace default via "$GW" dev "$IFACE" metric 200 2>/dev/null || true
    log "IPv4：$MV_IP/$PREFIX  网关 ${GW:-未设置}"
  fi

  i=0
  while [ $i -lt 20 ]; do
    ip -6 addr show "$IFACE" 2>/dev/null | grep -q "scope global" && break
    i=$((i + 1)); sleep 1
  done

  V6=$(ip -6 addr show "$IFACE" 2>/dev/null | awk '/inet6.*scope global/ {print $2; exit}')
  MAC=$(cat "/sys/class/net/$IFACE/address" 2>/dev/null || echo "?")
  if [ -n "$V6" ]; then
    log "IPv6：$V6   MAC：$MAC"
    # 部分宿主在父网卡上保留了不可出网的旧地址，内核按最长前缀/优先级选中它时
    # IPv6 会超时；业务出口明确优先走 mv0 的 RA 默认路由，保证探测与实际转发一致。
    V6GW=$(ip -6 route show default dev "$IFACE" 2>/dev/null \
      | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
    if [ -n "$V6GW" ]; then
      ip -6 route replace default via "$V6GW" dev "$IFACE" metric 50 2>/dev/null || true
      log "IPv6 默认路由优先：via $V6GW dev $IFACE metric 50"
    else
      log "警告：$IFACE 未找到 IPv6 默认网关，继续使用系统默认"
    fi
  else
    log "警告：$IFACE 没拿到 IPv6（路由器可能没开 RA / 网段无 v6）"
  fi
fi

if [ -x /usr/local/bin/jdn-boot ]; then
  exec /usr/local/bin/jdn-boot
fi
exec /usr/local/bin/jdn serve
