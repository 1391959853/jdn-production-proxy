# =============================================================================
# jdn 节点容器（3.0.3：正式节点 + 内嵌签名/加密工具组件）
#
#   一个容器内运行：
#     jdn-boot  稳定启动器（容器 PID1，不参与一键升级）
#     jdn       worker：转发（与本地页/Agent/浏览器同端口）、浏览器控制、心跳、看门狗
#     chromium  由 jdn worker 看门狗拉起，仅监听 127.0.0.1 的 CDP 端口
#     openvpn   由 jdn worker 看门狗拉起，只安装配置里的控制网段路由
#     签名组件  签名源码内嵌在 jdn 二进制里，由 worker 释放到 /data/signing 并托管
#               （独立端口，默认 18089）；镜像里不再 COPY signing/
#
#   二进制来自仓库内的 bin/jdn-linux-<arch>（由内部 node 源码构建，本机无需安装 Go）。
#   镜像同时内置 amd64/arm64/armv7 三套 jdn 与 jdn-boot，容器启动时由 jdn-arch 按 uname -m 自动选择；
#   armv7 为 GOARCH=arm GOARM=7 的 32 位 ARM 制品（ARMv6 及以下不支持）。
#   不使用 "# syntax=docker/dockerfile:1.7"：部分镜像源（如 fnOS 的 docker.fnnas.com）
#   无法拉取 docker/dockerfile 前端镜像（401），命令全用内置语法即可。
#
#   不含 Runner、业务脚本库、任务领取/执行。默认国内镜像 docker.m.daocloud.io/library/alpine:3.20（仅 IPv4）；
#   build.sh 会探测本机已有镜像并用 --build-arg BASE=... 传入。
# =============================================================================
ARG BASE=docker.m.daocloud.io/library/alpine:3.20
FROM ${BASE}

LABEL org.opencontainers.image.title="jdn-node" \
      org.opencontainers.image.description="节点 3.0.3：稳定启动器 + 可替换 worker + 内嵌签名工具组件（无 Runner/业务脚本库）" \
      org.opencontainers.image.version="3.0.3"

# iproute2：可选 mv0 出口网卡；ca-certificates/curl：健康检查与 HTTPS 心跳。
# chromium：远程浏览器运行环境；openvpn：控制网段 VPN 客户端。
# Alpine 包源切到华为云镜像（dl-cdn.alpinelinux.org 国内常拉不动；
# 阿里云对 apk 的 HTTP/1.1 下载限速明显，chromium 包大，构建会长时间没有输出）。
# 只填镜像域名，可用 --build-arg APK_MIRROR=... 换成其他 Alpine 镜像。
ARG APK_MIRROR=mirrors.huaweicloud.com

RUN if command -v apk >/dev/null 2>&1; then \
      sed -i "s#dl-cdn\.alpinelinux\.org#${APK_MIRROR}#g" /etc/apk/repositories; \
      apk add --no-cache iproute2 ca-certificates tzdata curl chromium chromium-swiftshader openvpn \
        python3 py3-requests py3-prettytable nodejs xvfb font-freefont font-noto libssl3; \
    elif command -v apt-get >/dev/null 2>&1; then \
      apt-get update >/dev/null && apt-get install -y --no-install-recommends \
        iproute2 ca-certificates tzdata curl chromium openvpn \
        python3 python3-requests python3-prettytable nodejs xvfb fonts-freefont-ttf fonts-noto-core >/dev/null \
        && rm -rf /var/lib/apt/lists/*; \
    else \
      echo "基础镜像既无 apk 也无 apt，请用 --build-arg BASE=docker.m.daocloud.io/library/alpine:3.20"; exit 1; \
    fi \
 && command -v chromium >/dev/null 2>&1 \
 && command -v openvpn >/dev/null 2>&1 \
 && command -v python3 >/dev/null 2>&1 \
 && command -v node >/dev/null 2>&1 \
 && command -v Xvfb >/dev/null 2>&1 \
 && python3 -c "import prettytable"

COPY bin/jdn-linux-amd64      /opt/jdn/amd64/jdn
COPY bin/jdn-boot-linux-amd64 /opt/jdn/amd64/jdn-boot
COPY bin/jdn-linux-arm64      /opt/jdn/arm64/jdn
COPY bin/jdn-boot-linux-arm64 /opt/jdn/arm64/jdn-boot
COPY bin/jdn-linux-armv7      /opt/jdn/armv7/jdn
COPY bin/jdn-boot-linux-armv7 /opt/jdn/armv7/jdn-boot
COPY arch-exec.sh             /usr/local/bin/jdn-arch
COPY entrypoint.sh            /usr/local/bin/entrypoint.sh
COPY entrypoint-multi-nic.sh  /usr/local/bin/entrypoint-multi-nic.sh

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
      /usr/local/bin/jdn-arch /usr/local/bin/entrypoint.sh /usr/local/bin/entrypoint-multi-nic.sh \
 && ln -sf jdn-arch /usr/local/bin/jdn \
 && ln -sf jdn-arch /usr/local/bin/jdn-boot \
 && mkdir -p /data \
 && chmod 0700 /data

WORKDIR /app

ENV JDN_DATA=/data \
    JDN_ADDR=:8088 \
    JDN_SIGN_ENABLED=1 \
    JDN_SIGN_HOST=:: \
    JDN_SIGN_PORT=18089 \
    JDN_SIGN_MAX_SESSIONS=2 \
    JDN_SIGN_START_XVFB=1 \
    JDN_SIGN_EMBEDDED=1 \
    FARM_BROWSER=/usr/bin/chromium \
    FARM_XVFB=/usr/bin/Xvfb \
    TZ=Asia/Shanghai

VOLUME ["/data"]
EXPOSE 8088 18089

HEALTHCHECK --interval=30s --timeout=8s --start-period=30s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8088/healthz >/dev/null || exit 1; \
      if [ "${JDN_SIGN_ENABLED:-1}" = "1" ] && { [ -n "${JDN_SIGN_TOKEN:-}" ] || [ -n "${JDN_SIGN_TOKEN_FILE:-}" ] || [ "${JDN_SIGN_ALLOW_NO_AUTH:-0}" = "1" ]; }; then \
        curl -fsS "http://127.0.0.1:${JDN_SIGN_PORT:-18089}/healthz" >/dev/null || exit 1; \
      fi

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
