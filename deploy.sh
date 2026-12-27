#!/bin/sh
# =============================================================================
# JDN 节点一键构建并部署
#
# 默认：单容器单网口
#   sudo ./deploy.sh                         构建镜像并启动单容器（最常用）
#   sudo ./deploy.sh --ip 192.168.1.200      指定出口 IP
#   sudo ./deploy.sh --iface eth0            指定出口网卡
#   sudo ./deploy.sh --down                  停止并移除单容器（数据保留）
#
# 可选：多网口多容器（A/B 两个节点容器，各走一张物理网卡）
#   sudo ./deploy.sh --multi                 自动探测两张物理网卡并一键部署
#   sudo ./deploy.sh --multi --down          停止多容器（数据保留）
#   自动选择不合适时再用 --iface-a/--iface-b/--ip-a/--ip-b 覆盖。
#
# 说明：本脚本是 build.sh / build-multi.sh 的便捷入口，会先检查 Docker，
# 不是 root 时自动用 sudo 重新执行。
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

if [ "${1:-}" = "--multi" ]; then
  shift
  [ -x ./build-multi.sh ] || {
    echo "✗ 缺少 build-multi.sh（请使用完整的发布目录）" >&2
    exit 1
  }
  exec ./build-multi.sh --run "$@"
fi

[ -x ./build.sh ] || {
  echo "✗ 缺少 build.sh（请使用完整的发布目录）" >&2
  exit 1
}

case " $* " in
  *" --down "*) exec ./build.sh "$@" ;;
esac

exec ./build.sh --run "$@"
