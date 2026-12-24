# =============================================================================
# jdn 节点容器（正式版仓库：节点文件 + 预编译二进制，无 Go 源码）
#
#   一个容器只有节点程序及其自身依赖：
#     jdn-boot  稳定启动器（容器 PID1，不参与一键升级）
#     jdn       worker：转发（与本地页/Agent/浏览器同端口）、浏览器控制、心跳、看门狗
#     chromium  由 jdn worker 看门狗拉起，仅监听 127.0.0.1 的 CDP 端口
#     openvpn   由 jdn worker 看门狗拉起，只安装配置里的控制网段路由
#
#   二进制来自仓库内的 bin/jdn-linux-<arch>（由内部 node 源码构建，本机无需安装 Go）。
#   镜像同时内置 amd64/arm64/armv7 三套 jdn 与 jdn-boot，容器启动时由 jdn-arch 按 uname -m 自动选择；
#   armv7 为 GOARCH=arm GOARM=7 的 32 位 ARM 制品（ARMv6 及以下不支持）。
#   不使用 "# syntax=docker/dockerfile:1.7"：部分镜像源（如 fnOS 的 docker.fnnas.com）
#   无法拉取 docker/dockerfile 前端镜像（401），命令全用内置语法即可。
#
#   不含 Runner、脚本库、任务领取/执行或脚本目录。默认国内镜像 docker.m.daocloud.io/library/alpine:3.20（仅 IPv4）；
#   build.sh 会探测本机已有镜像并用 --build-arg BASE=... 传入。
# =============================================================================
ARG BASE=docker.m.daocloud.io/library/alpine:3.20
FROM ${BASE}

LABEL org.opencontainers.image.title="jdn-node" \
      org.opencontainers.image.description="节点 3.0 基座：稳定启动器 + 可替换 worker（无 Runner/脚本库）" \
      org.opencontainers.image.version="3.0.2"

# iproute2：可选 mv0 出口网卡；ca-certificates/curl：健康检查与 HTTPS 心跳。
# chromium：远程浏览器运行环境；openvpn：控制网段 VPN 客户端。
# Alpine 包源切到华为云镜像（dl-cdn.alpinelinux.org 国内常拉不动；
# 阿里云对 apk 的 HTTP/1.1 下载限速明显，chromium 包大，构建会长时间没有输出）。
# 只填镜像域名，可用 --build-arg APK_MIRROR=... 换成其他 Alpine 镜像。
ARG APK_MIRROR=mirrors.huaweicloud.com

RUN if command -v apk >/dev/null 2>&1; then \
      sed -i "s#dl-cdn\.alpinelinux\.org#${APK_MIRROR}#g" /etc/apk/repositories; \
      apk add --no-cache iproute2 ca-certificates tzdata curl chromium openvpn; \
    elif command -v apt-get >/dev/null 2>&1; then \
      apt-get update >/dev/null && apt-get install -y --no-install-recommends \
        iproute2 ca-certificates tzdata curl chromium openvpn >/dev/null \
        && rm -rf /var/lib/apt/lists/*; \
    else \
      echo "基础镜像既无 apk 也无 apt，请用 --build-arg BASE=docker.m.daocloud.io/library/alpine:3.20"; exit 1; \
    fi \
 && command -v chromium >/dev/null 2>&1 \
 && command -v openvpn >/dev/null 2>&1

COPY bin/jdn-linux-amd64      /opt/jdn/amd64/jdn
COPY bin/jdn-boot-linux-amd64 /opt/jdn/amd64/jdn-boot
COPY bin/jdn-linux-arm64      /opt/jdn/arm64/jdn
COPY bin/jdn-boot-linux-arm64 /opt/jdn/arm64/jdn-boot
COPY bin/jdn-linux-armv7      /opt/jdn/armv7/jdn
COPY bin/jdn-boot-linux-armv7 /opt/jdn/armv7/jdn-boot
COPY arch-exec.sh             /usr/local/bin/jdn-arch
COPY entrypoint.sh            /usr/local/bin/entrypoint.sh

RUN set -eu; \
    for spec in amd64:02:3e00 arm64:02:b700 armv7:01:2800; do \
      arch=${spec%%:*}; rest=${spec#*:}; want_class=${rest%%:*}; want_em=${rest##*:}; \
      for name in jdn jdn-boot; do \
        file=/opt/jdn/$arch/$name; \
        got_class=$(od -An -tx1 -j4 -N1 "$file" | tr -d ' \n'); \
        got_em=$(od -An -tx1 -j18 -N2 "$file" | tr -d ' \n'); \
        if [ "$got_class" != "$want_class" ] || [ "$got_em" != "$want_em" ]; then \
          echo "错误：$file 不是 $arch ELF（class=$got_class e_machine=$got_em，期望 $want_class/$want_em）" >&2; \
          exit 1; \
        fi; \
      done; \
    done; \
    chmod 0755 /opt/jdn/amd64/jdn /opt/jdn/amd64/jdn-boot \
      /opt/jdn/arm64/jdn /opt/jdn/arm64/jdn-boot \
      /opt/jdn/armv7/jdn /opt/jdn/armv7/jdn-boot \
      /usr/local/bin/jdn-arch /usr/local/bin/entrypoint.sh \
 && ln -sf jdn-arch /usr/local/bin/jdn \
 && ln -sf jdn-arch /usr/local/bin/jdn-boot \
 && mkdir -p /data \
 && chmod 0700 /data

ENV JDN_DATA=/data \
    JDN_ADDR=:8088 \
    TZ=Asia/Shanghai

VOLUME ["/data"]
EXPOSE 8088

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8088/healthz >/dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
