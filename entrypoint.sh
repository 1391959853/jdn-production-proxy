#!/bin/sh
# =============================================================================
# 节点容器入口
#
# 形态：privileged；既支持原来的 host 网络 + mv0，也支持测试版的双容器 Docker
# macvlan 网络（JDN_EGRESS_IFACE / JDN_EGRESS_IP / JDN_EGRESS_GATEWAY）。
# 双容器模式下容器还会接一个管理网桥，本脚本会把 IPv4 默认路由固定到指定出口网卡，
# 避免业务流量误走管理网桥。
# 控制面流量走 OpenVPN（jdn 内部启动，route-nopull + 仅控制网段路由）；
# 转发/浏览器等业务流量走节点默认路由（默认出口网卡、物理网卡或 mv0）。
#
# 本脚本准备可选的 mv0 或测试版容器 macvlan 出口，然后 exec jdn-boot（3.0 稳定启动器）。
# jdn-boot 拉起可替换的 jdn serve worker；旧镜像没有 jdn-boot 时回退到 jdn serve。
# 浏览器、转发、OpenVPN 三个组件均由 worker 看门狗拉起与重启，不在这里后台启动。
# =============================================================================
set -eu

# 生产节点禁止写 core dump，防止进程崩溃生成 GB 级 core 占满 eMMC。
ulimit -c 0 2>/dev/null || true

log() { echo "[entry] $*"; }

# 允许在 compose 中通过 command 选择入口脚本（Docker 会把 command 作为参数
# 传给本 ENTRYPOINT）。例如：
#   command: ["entrypoint-multi-nic.sh"]
# 会把启动转交给 /usr/local/bin/entrypoint-multi-nic.sh；也支持
#   command: ["sh", "entrypoint-multi-nic.sh"]
# 不写 command、写 entrypoint.sh 或直接可执行的绝对路径时按原行为启动。
if [ $# -gt 0 ]; then
  case "$1" in
    sh|ash|/bin/sh|/bin/ash)
      shift
      [ $# -gt 0 ] || { echo "[entry] sh 后面缺少入口脚本" >&2; exit 2; }
      next=$1
      shift
      case "$next" in
        /*) target=$next ;;
        *) target=/usr/local/bin/$next ;;
      esac
      [ -x "$target" ] || { echo "[entry] 找不到入口脚本：$target" >&2; exit 127; }
      exec /bin/sh "$target" "$@"
      ;;
    entrypoint.sh|/usr/local/bin/entrypoint.sh)
      shift
      ;;
    *.sh)
      next=$1
      case "$next" in
        /*) target=$next ;;
        *) target=/usr/local/bin/$next ;;
      esac
      shift
      [ -x "$target" ] || { echo "[entry] 找不到入口脚本：$target" >&2; exit 127; }
      exec "$target" "$@"
      ;;
    *)
      echo "[entry] 不支持的入口参数：$1（期望 *.sh）" >&2
      exit 2
      ;;
  esac
fi

# ---- 以下网络配置可由多网口入口跳过（JDN_SKIP_NIC_SETUP=1） ----------------
if [ "${JDN_SKIP_NIC_SETUP:-0}" = "1" ]; then
  log "跳过 mv0/macvlan 出口配置（由多网口入口使用宿主网卡）"
else

# ---- 固定容器出口网卡（测试版双容器 / Docker macvlan） ------------------
# 两个容器各自在独立网络命名空间，通过 macvlan 接到宿主不同的物理网卡。
# Docker 还会为本地管理接一个 bridge；桥的默认路由必须先被移除，否则节点业务
# 和 OpenVPN 会从管理网桥出去。这里按容器 IP 找到 macvlan，重命名为约定名称，
# 并明确写入 IPv4 默认路由。
EGRESS_IFACE=${JDN_EGRESS_IFACE:-}
EGRESS_IP=${JDN_EGRESS_IP:-}
EGRESS_PREFIX=${JDN_EGRESS_PREFIX:-}
EGRESS_GATEWAY=${JDN_EGRESS_GATEWAY:-}
# Docker IPAM 可能用一个不冲突的私有子网把容器接进 macvlan；真正的 LAN 地址由
# 本脚本在容器内替换，这样两张网卡在同一个 LAN 时 Docker 也不会因网段重叠拒绝。
DOCKER_EGRESS_IP=${JDN_DOCKER_EGRESS_IP:-}
DOCKER_SUBNET=${JDN_DOCKER_SUBNET:-}
if [ -n "$EGRESS_IFACE" ]; then
  log "固定出口网卡：$EGRESS_IFACE（容器 macvlan）"

  CUR_IFACE=""
  if [ -n "$DOCKER_EGRESS_IP" ]; then
    CUR_IFACE=$(ip -4 -o addr show 2>/dev/null \
      | awk -v ip="$DOCKER_EGRESS_IP" 'index($4, ip "/") == 1 {print $2; exit}')
  fi
  if [ -z "$CUR_IFACE" ] && [ -n "$EGRESS_IP" ]; then
    CUR_IFACE=$(ip -4 -o addr show 2>/dev/null \
      | awk -v ip="$EGRESS_IP" 'index($4, ip "/") == 1 {print $2; exit}')
  fi
  if [ -z "$CUR_IFACE" ] && ip -d link show dev "$EGRESS_IFACE" 2>/dev/null | grep -qw macvlan; then
    CUR_IFACE=$EGRESS_IFACE
  fi
  if [ -z "$CUR_IFACE" ]; then
    for d in /sys/class/net/*; do
      n=${d##*/}
      [ "$n" = "lo" ] && continue
      if ip -d link show dev "$n" 2>/dev/null | grep -qw macvlan; then
        CUR_IFACE=$n
        break
      fi
    done
  fi

  if [ -z "$CUR_IFACE" ]; then
    log "错误：未找到容器 macvlan 出口接口（JDN_EGRESS_IP=$EGRESS_IP）"
    exit 1
  fi
  if [ "$CUR_IFACE" != "$EGRESS_IFACE" ]; then
    if ip link show dev "$EGRESS_IFACE" >/dev/null 2>&1; then
      log "错误：接口名 $EGRESS_IFACE 已被占用（当前出口接口 $CUR_IFACE）"
      exit 1
    fi
    ip link set dev "$CUR_IFACE" name "$EGRESS_IFACE" || {
      log "错误：无法把 $CUR_IFACE 重命名为 $EGRESS_IFACE"
      exit 1
    }
    log "已把容器 macvlan $CUR_IFACE 重命名为 $EGRESS_IFACE"
  fi

  if [ -z "$EGRESS_GATEWAY" ]; then
    log "错误：JDN_EGRESS_GATEWAY 为空，无法固定默认路由"
    exit 1
  fi
  if [ -n "$DOCKER_EGRESS_IP" ] && [ -n "$EGRESS_IP" ]; then
    if [ "$DOCKER_EGRESS_IP" != "$EGRESS_IP" ] || [ -z "$EGRESS_PREFIX" ]; then
      if [ -z "$EGRESS_PREFIX" ]; then
        log "错误：JDN_EGRESS_PREFIX 为空，无法配置真实 LAN 地址"
        exit 1
      fi
      # 去掉 Docker 分配的占位 IPv4；保留链路本地 IPv6，后续仍由 SLAAC 配置。
      ip -4 addr flush dev "$EGRESS_IFACE" 2>/dev/null || true
      ip -4 addr add "$EGRESS_IP/$EGRESS_PREFIX" dev "$EGRESS_IFACE" || {
        log "错误：无法在 $EGRESS_IFACE 配置真实 LAN 地址 $EGRESS_IP/$EGRESS_PREFIX"
        exit 1
      }
      if [ -n "$DOCKER_SUBNET" ]; then
        ip -4 route del "$DOCKER_SUBNET" dev "$EGRESS_IFACE" 2>/dev/null || true
      fi
      log "已把 Docker 占位地址 $DOCKER_EGRESS_IP 替换为真实 LAN 地址 $EGRESS_IP/$EGRESS_PREFIX"
    fi
  fi
  while ip -4 route del default 2>/dev/null; do :; done
  ip -4 route add default via "$EGRESS_GATEWAY" dev "$EGRESS_IFACE" metric 100 || {
    log "错误：无法设置 IPv4 默认路由 via $EGRESS_GATEWAY dev $EGRESS_IFACE"
    exit 1
  }
  log "IPv4 默认路由已固定：via $EGRESS_GATEWAY dev $EGRESS_IFACE"

  JDN_IFACE=$EGRESS_IFACE
  MV_IFACE=$EGRESS_IFACE
  export JDN_IFACE MV_IFACE
fi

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
  # （测试版双容器走 JDN_EGRESS_GATEWAY，不使用这里的 MV_IP）。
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
  V6GW=$(ip -6 route show default dev "$IFACE" 2>/dev/null \
    | awk '/^default/ {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
  MAC=$(cat "/sys/class/net/$IFACE/address" 2>/dev/null || echo "?")
  # 双容器模式下先删掉管理网桥可能带出的 IPv6 默认路由；出口没有 RA 时宁可
  # IPv6 不通，也不能从管理网桥泄漏出去。
  if [ -n "$EGRESS_IFACE" ]; then
    while ip -6 route del default 2>/dev/null; do :; done
  fi
  if [ -n "$V6" ]; then
    log "IPv6：$V6   MAC：$MAC"
    # 部分宿主在父网卡上保留了不可出网的旧地址，内核按最长前缀/优先级选中它时
    # IPv6 会超时；业务出口明确优先走出口网卡的 RA 默认路由，保证探测与实际转发一致。
    if [ -n "$V6GW" ]; then
      ip -6 route replace default via "$V6GW" dev "$IFACE" metric 50 2>/dev/null || true
      log "IPv6 默认路由优先：via $V6GW dev $IFACE metric 50"
    else
      if [ -n "$EGRESS_IFACE" ]; then
        log "警告：$IFACE 未找到 IPv6 默认网关；双容器模式下不回退到管理网桥"
      else
        log "警告：$IFACE 未找到 IPv6 默认网关，继续使用系统默认"
      fi
    fi
  else
    log "警告：$IFACE 没拿到 IPv6（路由器可能没开 RA / 网段无 v6）"
  fi
fi

fi  # JDN_SKIP_NIC_SETUP

# 容器重建后 hostname 会变（默认是容器 ID），旧 Chromium 的
# browser-profile/Singleton* 还会留在数据卷里，报 “profile appears to be in use
# ... on another computer”，浏览器看门狗会永远重启，健康检查也过不了。
# 这里在容器启动、尚未拉起浏览器时清掉单实例锁；只删锁，不动 profile 数据。
DATA_DIR=${JDN_DATA:-/data}
PROFILE_DIR="$DATA_DIR/browser-profile"
if [ -d "$PROFILE_DIR" ]; then
  had_lock=0
  for lock_name in SingletonLock SingletonCookie SingletonSocket; do
    if [ -e "$PROFILE_DIR/$lock_name" ] || [ -L "$PROFILE_DIR/$lock_name" ]; then
      had_lock=1
      rm -f "$PROFILE_DIR/$lock_name" 2>/dev/null || true
    fi
  done
  if [ "$had_lock" = "1" ]; then
    log "已清理残留的 Chromium 单实例锁：$PROFILE_DIR"
  fi
fi

# 3.0.3 bridge worker 的版本串被手工改成了 3.0.3，和正式 3.0.3 相同；jdn-boot
# 会因版本相同保留数据卷里的 bridge，新镜像的正式 worker（内嵌签名）永远不会
# 生效，健康检查会卡在 18089。这里只处理“版本相同但二进制不同”：移除 current
# 链接，让 jdn-boot 按镜像内的正式 worker 重新导入；版本更高/更低仍由 jdn-boot
# 自己决定，不在这里抢。
DATA_ARCH=${JDN_ARCH:-$(uname -m)}
case "$DATA_ARCH" in
  x86_64|amd64) IMG_WORKER="${JDN_ROOT:-/opt/jdn}/amd64/jdn" ;;
  aarch64|arm64) IMG_WORKER="${JDN_ROOT:-/opt/jdn}/arm64/jdn" ;;
  armv7l|armv7|armv7hf|armv8l|arm32v7|arm) IMG_WORKER="${JDN_ROOT:-/opt/jdn}/armv7/jdn" ;;
  *) IMG_WORKER="" ;;
esac
CUR_WORKER="$DATA_DIR/bin/current/jdn"
if [ -n "$IMG_WORKER" ] && [ -x "$IMG_WORKER" ] && [ -x "$CUR_WORKER" ]; then
  cur_ver=$("$CUR_WORKER" version 2>/dev/null || true)
  img_ver=$("$IMG_WORKER" version 2>/dev/null || true)
  if [ -n "$cur_ver" ] && [ "$cur_ver" = "$img_ver" ]; then
    cur_sha=$(sha256sum "$CUR_WORKER" 2>/dev/null | awk '{print $1}')
    img_sha=$(sha256sum "$IMG_WORKER" 2>/dev/null | awk '{print $1}')
    if [ -n "$cur_sha" ] && [ -n "$img_sha" ] && [ "$cur_sha" != "$img_sha" ]; then
      rm -f "$DATA_DIR/bin/current" 2>/dev/null || true
      log "当前 worker v$cur_ver 与镜像版本相同但构建不同，改用镜像内 worker"
    fi
  fi
fi

# ---- 可选：签名/加密/二次混淆组件 ------------------------------------------
# 3.0.3 起签名源码内嵌在 jdn 二进制里，由 worker 释放到数据目录并托管；镜像不再
# 单独 COPY signing/。这里的守护块只在显式 JDN_SIGN_EMBEDDED=0（旧镜像/兼容）时
# 才启用，正常新镜像不会与本进程重复拉起签名服务。
SIGN_ENABLED=${JDN_SIGN_ENABLED:-1}
SIGN_EMBEDDED=${JDN_SIGN_EMBEDDED:-1}
SIGN_APP_DIR=${JDN_SIGN_APP_DIR:-/app/signing}
SIGN_PORT=${JDN_SIGN_PORT:-18089}
if [ "$SIGN_ENABLED" = "1" ]; then
  if [ "$SIGN_EMBEDDED" = "1" ]; then
    log "签名组件内嵌于 jdn 二进制，由 worker 释放到数据目录并托管"
  elif [ -z "${JDN_SIGN_TOKEN:-}" ] && [ -z "${JDN_SIGN_TOKEN_FILE:-}" ]; then
    log "未配置 JDN_SIGN_TOKEN/JDN_SIGN_TOKEN_FILE，跳过签名组件启动"
  elif [ ! -f "$SIGN_APP_DIR/node_service/__main__.py" ]; then
    log "警告：找不到签名组件目录 $SIGN_APP_DIR，跳过启动"
  else
    log "启动签名组件：监听端口 $SIGN_PORT（独立于节点 8088）"
    (
      set +e
      cd "$SIGN_APP_DIR" || exit 1
      while :; do
        python3 -m node_service
        code=$?
        log "签名组件退出（退出码 $code），2 秒后重启"
        sleep 2
      done
    ) &
  fi
else
  log "签名组件已关闭（JDN_SIGN_ENABLED=$SIGN_ENABLED）"
fi

if [ -x /usr/local/bin/jdn-boot ]; then
  exec /usr/local/bin/jdn-boot
fi
exec /usr/local/bin/jdn serve
