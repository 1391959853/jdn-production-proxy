#!/bin/sh
# =============================================================================
# JDN 节点一键构建并部署
#
#   sudo ./deploy.sh                      构建镜像并启动容器（最常用）
#   sudo ./deploy.sh --ip 192.168.1.200   指定出口 IP
#   sudo ./deploy.sh --iface eth0         指定网卡
#   sudo ./deploy.sh --down               停止并移除容器（数据保留）
#
# 说明：本脚本就是 build.sh --run 的便捷入口，会先检查 Docker，
# 不是 root 时自动用 sudo 重新执行；其余参数原样传给 build.sh。
# =============================================================================
set -eu
cd "$(dirname "$0")"

if [ "$(id -u)" != "0" ]; then
  echo "→ 需要 root 权限（容器使用 host 网络 + privileged），自动用 sudo 重新执行…"
  exec sudo -E "$0" "$@"
fi

command -v docker >/dev/null 2>&1 || {
  echo "✗ 没装 docker，请先安装 Docker 再执行本脚本" >&2
  exit 1
}
docker info >/dev/null 2>&1 || {
  echo "✗ Docker 服务未运行或不可用，请确认 Docker 已启动" >&2
  exit 1
}
[ -x ./build.sh ] || {
  echo "✗ 缺少 build.sh（请使用完整的发布目录）" >&2
  exit 1
}

case " $* " in
  *" --down "*) exec ./build.sh "$@" ;;
esac

exec ./build.sh --run "$@"
