#!/bin/sh
# 同一镜像带 amd64/arm64/armv7 三套 Linux 二进制，按本机架构选择。
# JDN_ROOT 只用于本地验证；JDN_ARCH 可在需要时显式指定架构。
set -eu

name=${0##*/}
root=${JDN_ROOT:-/opt/jdn}
machine=${JDN_ARCH:-$(uname -m)}

case "$machine" in
  x86_64|amd64) arch=amd64 ;;
  aarch64|arm64) arch=arm64 ;;
  armv7l|armv7|armv7hf|armv8l|arm32v7|arm) arch=armv7 ;;
  armv6l|armv6|armv5*|armv4*)
    echo "jdn: $machine 低于 ARMv7，本镜像不含对应二进制（需要 armv7l 或 aarch64）" >&2
    exit 126
    ;;
  *)
    echo "jdn: 不支持的 CPU 架构：$machine（只支持 amd64/arm64/armv7）" >&2
    exit 126
    ;;
esac

target="$root/$arch/$name"
if [ ! -x "$target" ]; then
  echo "jdn: 镜像内缺少 $target" >&2
  exit 127
fi

exec "$target" "$@"
