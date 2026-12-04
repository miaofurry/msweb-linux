#!/usr/bin/env bash
# =============================================================================
#  MSweb Linux 一键安装
#
#    curl -fsSL https://dawn.jmjmc.icu/install.sh | sudo bash
#
#  可选参数（也可用环境变量）：
#    --port <n>        面板端口，默认 11451
#    --prefix <dir>    安装目录，默认 /opt/msweb
#    --mirror <url>    下载镜像，默认 https://dawn.jmjmc.icu
#    --no-deps         只装面板，不装 nginx/mysql/redis/php
#    --service         顺手装成 systemd 服务（开机自启）
#
#  脚本做的事：装 Node 运行时 → 解开面板 → 从镜像拉组件 → 写端口配置 →
#  启动面板。重复执行等于升级，data/ 目录不会被覆盖。
# =============================================================================
set -euo pipefail

VER="${MSWEB_VERSION:-1.0.8}"
PORT="${MSWEB_PORT:-11451}"
PREFIX="${MSWEB_PREFIX:-/opt/msweb}"
MIRROR="${MSWEB_MIRROR:-https://dawn.jmjmc.icu}"
MIRROR_LAN="${MSWEB_MIRROR_LAN:-http://192.168.1.59:13141}"
NODE_VERSION="${MSWEB_NODE_VERSION:-22.23.2}"
WITH_DEPS=1
WITH_SERVICE=1
SKIP_CODE=0
PKG="MSweb-Linux-${VER}-x64.tar.gz"

C_OK=$'\033[38;5;114m'; C_WARN=$'\033[38;5;221m'; C_ERR=$'\033[38;5;203m'
C_DIM=$'\033[2m'; C_OFF=$'\033[0m'; C_ORG=$'\033[38;5;209m'

say()  { printf '%s\n' "$*"; }
ok()   { printf '  %s✔%s %s\n' "$C_OK" "$C_OFF" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_WARN" "$C_OFF" "$*"; }
die()  { printf '  %s✘%s %s\n' "$C_ERR" "$C_OFF" "$*" >&2; exit 1; }
step() { printf '\n%s▸ %s%s\n' "$C_ORG" "$*" "$C_OFF"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="${2:?}"; shift 2 ;;
    --prefix) PREFIX="${2:?}"; shift 2 ;;
    --mirror) MIRROR="${2:?}"; shift 2 ;;
    --version) VER="${2:?}"; PKG="MSweb-Linux-${VER}-x64.tar.gz"; shift 2 ;;
    --no-deps) WITH_DEPS=0; shift ;;
    --deps-only) SKIP_CODE=1; WITH_DEPS=1; shift ;;
    --service) WITH_SERVICE=1; shift ;;
    --no-service) WITH_SERVICE=0; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "需要 root：请用 curl -fsSL <地址> | sudo bash"
RUN_USER="${SUDO_USER:-root}"
if [ "$RUN_USER" = "root" ] && [ -n "${MSWEB_USER:-}" ]; then RUN_USER="$MSWEB_USER"; fi

say ""
say "${C_ORG}  MSweb Linux 安装器${C_OFF}  ${C_DIM}v${VER} · 端口 ${PORT} · ${PREFIX}${C_OFF}"

# ----------------------------------------------------------------- 基础环境 --
step "检查系统"
command -v apt-get >/dev/null || die "目前只支持 Debian / Ubuntu（需要 apt）"
. /etc/os-release 2>/dev/null || true
ok "${PRETTY_NAME:-Linux} $(uname -m)"
[ "$(uname -m)" = "x86_64" ] || die "目前只提供 x86_64 版本"

TMPD="$(mktemp -d)"
cleanup() { rm -rf "$TMPD"; }
trap cleanup EXIT

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

apt-get update -qq || warn "apt-get update 失败，继续用现有索引"

step "安装基础依赖"
apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends \
  curl ca-certificates xz-utils tar procps iproute2 >/dev/null 2>&1 || true
ok "curl / xz / tar / ss 就绪"

# --------------------------------------------------------------------- 下载 --
# 先试局域网（NAS 直连最快），再试公网域名；都失败才用备用地址。
fetch() {
  local name="$1" dest="$2" fallback="${3:-}"
  local urls=("${MIRROR_LAN}/${name}" "${MIRROR}/${name}")
  [ -n "$fallback" ] && urls+=("$fallback")
  for url in "${urls[@]}"; do
    [ -z "$url" ] && continue
    printf '  %s↓%s %s\n' "$C_DIM" "$C_OFF" "$url"
    if curl -fL --connect-timeout 6 --max-time 420 --retry 2 --retry-delay 1 -o "$dest.part" "$url" 2>/dev/null; then
      mv "$dest.part" "$dest"
      return 0
    fi
    rm -f "$dest.part"
  done
  return 1
}

# --------------------------------------------------------------------- Node --
step "准备 Node 运行环境"
NODE_BIN=""
if command -v node >/dev/null 2>&1; then
  NV="$(node -v 2>/dev/null | sed 's/^v//')"
  MAJOR="${NV%%.*}"
  if [ -n "$MAJOR" ] && [ "$MAJOR" -ge 18 ] 2>/dev/null; then NODE_BIN="$(command -v node)"; ok "使用系统 Node v${NV}"; fi
fi
if [ -z "$NODE_BIN" ]; then
  NODE_TAR="node-v${NODE_VERSION}-linux-x64.tar.xz"
  fetch "$NODE_TAR" "$TMPD/$NODE_TAR" "https://nodejs.org/dist/v${NODE_VERSION}/${NODE_TAR}" \
    || die "Node 下载失败，请检查网络或 $MIRROR"
  mkdir -p "$PREFIX/runtime"
  tar -xJf "$TMPD/$NODE_TAR" -C "$PREFIX/runtime" --strip-components=1
  NODE_BIN="$PREFIX/runtime/bin/node"
  ok "内置 Node $("$NODE_BIN" -v)"
fi

# --------------------------------------------------------------------- 面板 --
if [ "$SKIP_CODE" -eq 0 ]; then
  step "解开面板 ${VER}"
  fetch "$PKG" "$TMPD/$PKG" "https://github.com/miaofurry/MSweb/releases/download/v${VER}/${PKG}" \
    || die "面板包下载失败：$PKG"
  mkdir -p "$PREFIX"
  tar -xzf "$TMPD/$PKG" -C "$PREFIX" --strip-components=1
  ok "代码已解压到 $PREFIX"
else
  step "跳过面板代码（--deps-only）"
fi
chmod +x "$PREFIX/linux/msweb.sh" 2>/dev/null || true
ln -sfn "$PREFIX/linux/msweb.sh" /usr/local/bin/msweb 2>/dev/null || true

# ---------------------------------------------------------------- 组件安装 --
port_busy() { ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1$"; }

install_nginx() {
  local work="$TMPD/nginx" && mkdir -p "$work"
  ( cd "$work" && apt-get download nginx nginx-common >/dev/null 2>&1 ) || return 1
  for deb in "$work"/*.deb; do dpkg -x "$deb" "$work/x"; done
  local bin="$work/x/usr/sbin/nginx"
  [ -x "$bin" ] || return 1
  mkdir -p "$PREFIX/components/nginx/conf" "$PREFIX/components/nginx/logs" "$PREFIX/components/nginx/html"
  cp "$bin" "$PREFIX/components/nginx/nginx"
  chmod +x "$PREFIX/components/nginx/nginx"
  for f in mime.types fastcgi_params fastcgi.conf scgi_params uwsgi_params koi-utf koi-win win-utf; do
    [ -f "$work/x/etc/nginx/$f" ] && cp "$work/x/etc/nginx/$f" "$PREFIX/components/nginx/conf/$f"
  done
  [ -f "$work/x/usr/share/nginx/html/index.html" ] && cp "$work/x/usr/share/nginx/html/index.html" "$PREFIX/components/nginx/html/" || true
  # nginx 运行时需要的动态库
  ldd "$PREFIX/components/nginx/nginx" 2>/dev/null | grep -q "not found" && return 1
  return 0
}

install_redis() {
  mkdir -p "$PREFIX/components/redis"
  # 系统里已经装了 redis 的话直接用，省一次下载。
  if command -v redis-server >/dev/null 2>&1; then
    local rb && rb="$(command -v redis-server)"
    ln -sf "$rb" "$PREFIX/components/redis/redis-server"
    command -v redis-cli >/dev/null 2>&1 && ln -sf "$(command -v redis-cli)" "$PREFIX/components/redis/redis-cli"
    return 0
  fi
  local work="$TMPD/redis" && mkdir -p "$work"
  ( cd "$work" && apt-get download redis-tools >/dev/null 2>&1; apt-get download redis-server >/dev/null 2>&1 ) || true
  for deb in "$work"/*.deb; do [ -f "$deb" ] && dpkg -x "$deb" "$work/x"; done
  [ -x "$work/x/usr/bin/redis-server" ] || [ -x /usr/bin/redis-server ] || return 1
  for b in redis-server redis-cli redis-benchmark; do
    [ -f "$work/x/usr/bin/$b" ] && cp "$work/x/usr/bin/$b" "$PREFIX/components/redis/" && chmod +x "$PREFIX/components/redis/$b"
  done
  return 0
}

install_php() {
  local pkg=""
  for cand in php8.2-cgi php8.3-cgi php-cgi; do
    if apt-cache show "$cand" >/dev/null 2>&1; then pkg="$cand"; break; fi
  done
  [ -n "$pkg" ] || return 1
  local ver="${pkg%-cgi}"
  apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends \
    "$pkg" "${ver}-mysql" "${ver}-curl" "${ver}-gd" "${ver}-mbstring" \
    "${ver}-xml" "${ver}-zip" "${ver}-intl" "${ver}-sqlite3" "${ver}-opcache" >/dev/null 2>&1 || true
  local cgi="/usr/bin/php-cgi"
  [ -x "$cgi" ] || return 1
  mkdir -p "$PREFIX/components/php"
  ln -sfn "$cgi" "$PREFIX/components/php/php-cgi"
  [ -x /usr/bin/php ] && ln -sfn /usr/bin/php "$PREFIX/components/php/php"
  return 0
}

install_mysql() {
  local tar="mysql-8.0.28-linux-glibc2.17-x86_64-minimal.tar.xz"
  fetch "$tar" "$TMPD/$tar" || return 1
  mkdir -p "$TMPD/mysqlx"
  tar -xJf "$TMPD/$tar" -C "$TMPD/mysqlx" || return 1
  local root="" && root="$(find "$TMPD/mysqlx" -maxdepth 1 -mindepth 1 -type d | head -1)"
  [ -x "$root/bin/mysqld" ] || return 1
  rm -rf "$PREFIX/components/mysql"
  mkdir -p "$PREFIX/components/mysql"
  cp -a "$root/bin" "$root/lib" "$root/share" "$PREFIX/components/mysql/" 2>/dev/null || true
  [ -d "$root/support-files" ] && cp -a "$root/support-files" "$PREFIX/components/mysql/" || true
  apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends libaio1 libnuma1 libncurses6 libtinfo6 >/dev/null 2>&1 || true
  return 0
}

install_frp() {
  local tar="frp_0.61.0_linux_amd64.tar.gz"
  fetch "$tar" "$TMPD/$tar" || return 1
  mkdir -p "$TMPD/frp" && tar -xzf "$TMPD/$tar" -C "$TMPD/frp" || return 1
  local f && f="$(find "$TMPD/frp" -name frpc -type f | head -1)"
  [ -n "$f" ] || return 1
  mkdir -p "$PREFIX/components/frp"
  cp "$f" "$PREFIX/components/frp/frpc" && chmod +x "$PREFIX/components/frp/frpc"
  return 0
}

install_cloudflared() {
  if command -v cloudflared >/dev/null 2>&1; then
    mkdir -p "$PREFIX/components/cloudflared"
    ln -sfn "$(command -v cloudflared)" "$PREFIX/components/cloudflared/cloudflared"
    return 0
  fi
  fetch "cloudflared-linux-amd64" "$TMPD/cloudflared" || return 1
  mkdir -p "$PREFIX/components/cloudflared"
  cp "$TMPD/cloudflared" "$PREFIX/components/cloudflared/cloudflared"
  chmod +x "$PREFIX/components/cloudflared/cloudflared"
  return 0
}

if [ "$WITH_DEPS" -eq 1 ]; then
  step "安装组件（nginx / redis / php / mysql / frpc / cloudflared）"
  for pair in "nginx:install_nginx" "redis:install_redis" "php:install_php" \
              "mysql:install_mysql" "frp:install_frp" "cloudflared:install_cloudflared"; do
    id="${pair%%:*}"; fn="${pair##*:}"
    if "$fn"; then ok "$id"; else warn "$id 未装好（面板里会显示未安装，可稍后重跑：sudo msweb.sh deps）"; fi
  done
fi

# ---------------------------------------------------------------- 端口配置 --
step "生成面板配置"
mkdir -p "$PREFIX/data/logs" "$PREFIX/data/run"
if [ -f "$PREFIX/data/config.json" ]; then
  ok "沿用已有 data/config.json（升级模式）"
else
  NGINX_PORT=80;    port_busy 80   && NGINX_PORT=8081
  NGINX_SSL=443;    port_busy 443  && NGINX_SSL=8443
  MYSQL_PORT=3306;  port_busy 3306 && MYSQL_PORT=3307
  REDIS_PORT=6379;  port_busy 6379 && REDIS_PORT=6380
  PHP_PORT=9000;    port_busy 9000 && PHP_PORT=9001
  cat > "$PREFIX/data/config.json" <<JSON
{
  "panel": { "host": "0.0.0.0", "port": ${PORT}, "autoOpen": false, "allowLan": true },
  "nginx": { "port": ${NGINX_PORT}, "sslPort": ${NGINX_SSL} },
  "mysql": { "port": ${MYSQL_PORT} },
  "redis": { "port": ${REDIS_PORT} },
  "php":   { "port": ${PHP_PORT} }
}
JSON
  ok "面板 :${PORT} · nginx :${NGINX_PORT}/:${NGINX_SSL} · mysql :${MYSQL_PORT} · redis :${REDIS_PORT} · php :${PHP_PORT}"
fi

chown -R "$RUN_USER" "$PREFIX" 2>/dev/null || true
# 有些 NAS 文件系统（fnOS / Btrfs ACL）会给 root 新建的目录留 000 权限，
# 普通用户连目录都进不去，面板自然起不来——这里显式放开。
chmod 755 "$PREFIX" 2>/dev/null || true
chmod -R u+rwX,go+rX "$PREFIX/app" "$PREFIX/web" "$PREFIX/plugins" \
  "$PREFIX/linux" "$PREFIX/docs" "$PREFIX/components" 2>/dev/null || true
chmod -R u+rwX "$PREFIX/data" "$PREFIX/runtime" 2>/dev/null || true
chmod 755 "$PREFIX/runtime" "$PREFIX/runtime/bin" 2>/dev/null || true
chmod 755 "$PREFIX/runtime/bin/node" 2>/dev/null || true
chmod 755 "$PREFIX/linux/msweb.sh" 2>/dev/null || true

# -------------------------------------------------------------------- 启动 --
if [ "$SKIP_CODE" -eq 0 ]; then
step "启动面板"
if [ -d /run/systemd/system ] && [ "$WITH_SERVICE" -eq 1 ]; then
  # NAS / 服务器一律走 systemd：重启自启，也不会被登录会话清理掉。
  "$PREFIX/linux/msweb.sh" service "$RUN_USER" >/dev/null 2>&1 || true
else
  if [ "$RUN_USER" != "root" ]; then
    su -s /bin/sh "$RUN_USER" -c "$PREFIX/linux/msweb.sh restart" >/dev/null 2>&1 || true
  else
    "$PREFIX/linux/msweb.sh" restart >/dev/null 2>&1 || true
  fi
fi
sleep 3

if "$PREFIX/linux/msweb.sh" status >/dev/null 2>&1; then
  ok "面板已启动"
else
  warn "面板没有起来，看看日志：tail -50 $PREFIX/data/logs/panel.out"
fi

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
printf '\n%s  ✔ 安装完成%s\n' "$C_OK" "$C_OFF"
printf '     本机面板   http://%s:%s\n' "${IP:-127.0.0.1}" "$PORT"
printf '     首次登录用的账号密码在：%s\n' "$PREFIX/data/logs/initial-credentials.log"
printf '     启停命令   sudo msweb start|stop|restart|status|logs|deps\n'
printf '     公网访问   在 Cloudflare 隧道里加一条 work.jmjmc.icu → http://localhost:%s\n\n' "$PORT"
else
  printf '\n%s  ✔ 组件处理完成%s\n\n' "$C_OK" "$C_OFF"
fi
