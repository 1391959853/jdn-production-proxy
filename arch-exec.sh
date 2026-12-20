#!/bin/sh
# 同一镜像带 amd64/arm64 两套 Linux 二进制，按本机架构选择。
# JDN_ROOT 只用于本地验证；JDN_ARCH 可在需要时显式指定架构。
set -eu

name=${0##*/}
root=${JDN_ROOT:-/opt/jdn}
machine=${JDN_ARCH:-$(uname -m)}

case "$machine" in
  x86_64|amd64) arch=amd64 ;;
  aarch64|arm64) arch=arm64 ;;
  *)
    echo "jdn: 不支持的 CPU 架构：$machine（只支持 amd64/arm64）" >&2
    exit 126
    ;;
esac

target="$root/$arch/$name"
if [ ! -x "$target" ]; then
  echo "jdn: 镜像内缺少 $target" >&2
  exit 127
fi

exec "$target" "$@"
