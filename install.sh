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
#
#  架构：x86_64、aarch64（ARM64）、armv7l（32 位 ARM / armhf）都支持，安装包 /
#  Node / frp / cloudflared 按 uname -m 自动选；ARM 上 MySQL 走发行版 MariaDB
#  （Oracle 只出了 x86_64 的 8.0.28 minimal 包）。
# =============================================================================
set -euo pipefail

VER="${MSWEB_VERSION:-1.0.3}"
PORT="${MSWEB_PORT:-11451}"
PREFIX="${MSWEB_PREFIX:-/opt/msweb}"
MIRROR="${MSWEB_MIRROR:-https://dawn.jmjmc.icu}"
MIRROR_LAN="${MSWEB_MIRROR_LAN:-http://192.168.1.59:13141}"
NODE_VERSION="${MSWEB_NODE_VERSION:-22.23.2}"
CLOUDFLARED_VERSION="${MSWEB_CLOUDFLARED_VERSION:-2026.12.0}"
WITH_DEPS=1
WITH_SERVICE=1
SKIP_CODE=0
ONLY="${MSWEB_ONLY:-}"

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
    --version) VER="${2:?}"; shift 2 ;;
    --no-deps) WITH_DEPS=0; shift ;;
    --deps-only) SKIP_CODE=1; WITH_DEPS=1; shift ;;
    --only) ONLY="${2:?}"; shift 2 ;;
    --only=*) ONLY="${1#--only=}"; shift ;;
    --port=*) PORT="${1#--port=}"; shift ;;
    --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
    --mirror=*) MIRROR="${1#--mirror=}"; shift ;;
    --service) WITH_SERVICE=1; shift ;;
    --no-service) WITH_SERVICE=0; shift ;;
    -h|--help) [ -r "$0" ] && sed -n '2,20p' "$0" || say "用法见 https://github.com/miaofurry/msweb-linux"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

ARCH_RAW="$(uname -m)"
case "$ARCH_RAW" in
  x86_64|amd64)  ARCH=x64;   NODE_ARCH=x64;   FRP_ARCH=amd64; CF_ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64; NODE_ARCH=arm64; FRP_ARCH=arm64; CF_ARCH=arm64 ;;
  armv7l|armv8l|armhf) ARCH=arm32; NODE_ARCH=armv7l; FRP_ARCH=arm; CF_ARCH=arm ;;
  armv6l) die "暂不支持 armv6l（树莓派 1/Zero）：Node 22 没有 armv6 构建，请换 armv7 设备" ;;
  *) die "不支持的 CPU 架构：$ARCH_RAW（支持 x86_64 / aarch64 / armv7l）" ;;
esac
PKG="MSweb-Linux-${VER}-${ARCH}.tar.gz"

[ "$(id -u)" -eq 0 ] || die "需要 root：请用 curl -fsSL <地址> | sudo bash"
RUN_USER="${SUDO_USER:-root}"
if [ "$RUN_USER" = "root" ] && [ -n "${MSWEB_USER:-}" ]; then RUN_USER="$MSWEB_USER"; fi

say ""
say "${C_ORG}  MSweb Linux 安装器${C_OFF}  ${C_DIM}v${VER} · 端口 ${PORT} · ${PREFIX}${C_OFF}"

# ----------------------------------------------------------------- 基础环境 --
step "检查系统"
command -v apt-get >/dev/null || die "目前只支持 Debian / Ubuntu（需要 apt）"
. /etc/os-release 2>/dev/null || true
ok "${PRETTY_NAME:-Linux} $(uname -m) → ${ARCH}"

TMPD="$(mktemp -d)"
cleanup() { rm -rf "$TMPD"; }
trap cleanup EXIT

# 局域网镜像只在真正连得上时才排到前面，否则每下载一个文件都要白等超时。
if [ -n "$MIRROR_LAN" ]; then
  curl -fsS --connect-timeout 2 --max-time 3 -o /dev/null "${MIRROR_LAN}/install.sh" 2>/dev/null \
    || MIRROR_LAN=""
fi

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
# 已经装过便携 Node 就别再下一次（面板里点「重装组件」会频繁走这里）。
if [ -x "$PREFIX/runtime/bin/node" ] && [ "$("$PREFIX/runtime/bin/node" -v 2>/dev/null | sed 's/^v//' | cut -d. -f1)" -ge 18 ] 2>/dev/null; then
  NODE_BIN="$PREFIX/runtime/bin/node"
  ok "已有内置 Node $("$NODE_BIN" -v)"
fi
if [ -z "$NODE_BIN" ] && command -v node >/dev/null 2>&1; then
  NV="$(node -v 2>/dev/null | sed 's/^v//')"
  MAJOR="${NV%%.*}"
  if [ -n "$MAJOR" ] && [ "$MAJOR" -ge 18 ] 2>/dev/null; then NODE_BIN="$(command -v node)"; ok "使用系统 Node v${NV}"; fi
fi
if [ -z "$NODE_BIN" ]; then
  NODE_TAR="node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz"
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
  fetch "$PKG" "$TMPD/$PKG" "https://github.com/miaofurry/msweb-linux/releases/download/v${VER}/${PKG}" \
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
  # redis-tools 依赖 liblzf / jemalloc，dpkg -x 不会带依赖；缺库就退回装整包
  # （装完立刻停掉它的系统服务，端口交给面板管）。
  apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends liblzf1 libjemalloc2 libssl3t64 libssl3 >/dev/null 2>&1 || true
  if [ -n "$(ldd "$PREFIX/components/redis/redis-server" 2>/dev/null | awk '/not found/')" ]; then
    apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends redis-server >/dev/null 2>&1 || true
    systemctl disable --now redis-server >/dev/null 2>&1 || true
    if [ -x /usr/bin/redis-server ]; then
      for b in redis-server redis-cli; do
        [ -x "/usr/bin/$b" ] && ln -sfn "/usr/bin/$b" "$PREFIX/components/redis/$b"
      done
    fi
  fi
  return 0
}

install_php() {
  # 不同发行版的 PHP 版本差得很远（Debian 12 = 8.2，Ubuntu 24.04 = 8.3，
  # 26.04 = 8.5），硬编码 php8.2-cgi 会直接失败。先问 apt 哪个 php*-cgi 存在。
  local pkg="" ver="" cand=""
  cand="$(apt-cache search --names-only '^php[0-9]+\.[0-9]+-cgi$' 2>/dev/null | awk '{print $1}' | sort -V | tail -1)"
  if [ -n "$cand" ]; then
    pkg="$cand"; ver="${cand%-cgi}"
  elif apt-cache show php-cgi >/dev/null 2>&1; then
    pkg="php-cgi"; ver="php"
  else
    return 1
  fi

  # 核心包必须成功；失败时把 apt 的真实报错打出来，别只丢一句「未装好」。
  if ! apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends "$pkg" >"$TMPD/php.log" 2>&1; then
    warn "apt 安装 $pkg 失败："
    grep -E '^(E:|Err:|错误[:：])' "$TMPD/php.log" | head -3 | sed 's/^/      /'
    return 1
  fi

  # 扩展包一个一个装：某个扩展在源里没有，不该拖垮整个 PHP。
  for ext in mysql curl gd mbstring xml zip intl sqlite3 opcache; do
    apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends "${ver}-${ext}" >/dev/null 2>&1 || true
  done

  # 真正的 CGI 二进制可能叫 php-cgi、php8.5-cgi，也可能只在 alternatives 里。
  local cgi="" f
  for f in "$(command -v php-cgi 2>/dev/null)" /usr/bin/php-cgi /usr/bin/php*-cgi; do
    [ -n "$f" ] && [ -x "$f" ] && { cgi="$f"; break; }
  done
  [ -n "$cgi" ] || return 1

  mkdir -p "$PREFIX/components/php"
  ln -sfn "$cgi" "$PREFIX/components/php/php-cgi"
  local cli=""
  for f in "$(command -v php 2>/dev/null)" /usr/bin/php "${cgi%-cgi}"; do
    [ -n "$f" ] && [ -x "$f" ] && { cli="$f"; break; }
  done
  [ -n "$cli" ] && ln -sfn "$cli" "$PREFIX/components/php/php"
  "$cgi" -v 2>/dev/null | head -1
  return 0
}

install_mariadb() {
  apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends \
    mariadb-server mariadb-client mariadb-server-core mariadb-client-core >/dev/null 2>&1 || true
  systemctl disable --now mariadb >/dev/null 2>&1 || true
  [ -x /usr/sbin/mariadbd ] && [ -x /usr/bin/mariadb ] || return 1
  rm -rf "$PREFIX/components/mysql"
  mkdir -p "$PREFIX/components/mysql/bin"
  ln -sfn /usr/sbin/mariadbd     "$PREFIX/components/mysql/bin/mariadbd"
  ln -sfn /usr/bin/mariadb       "$PREFIX/components/mysql/bin/mysql"
  ln -sfn /usr/bin/mariadb       "$PREFIX/components/mysql/bin/mariadb"
  ln -sfn /usr/bin/mariadb-admin "$PREFIX/components/mysql/bin/mysqladmin"
  ln -sfn /usr/bin/mariadb-dump  "$PREFIX/components/mysql/bin/mysqldump"
  command -v mariadb-install-db >/dev/null 2>&1 \
    || ln -sfn /usr/bin/mariadb-install-db "$PREFIX/components/mysql/bin/" 2>/dev/null || true
  # 发行版的 mariadbd 带 AppArmor 配置，只允许 /var/lib/mysql；把我们的前缀
  # 追加进 local 配置再重载，否则初始化会以「Permission denied」告终。
  if [ -f /etc/apparmor.d/mariadbd ] && [ -f "$PREFIX/linux/mariadb.apparmor" ]; then
    mkdir -p /etc/apparmor.d/local
    sed "s#/opt/msweb#$PREFIX#g" "$PREFIX/linux/mariadb.apparmor" > /etc/apparmor.d/local/mariadbd
    command -v apparmor_parser >/dev/null 2>&1 && apparmor_parser -r /etc/apparmor.d/mariadbd >/dev/null 2>&1 || true
  fi
  # MariaDB 没有 --initialize-insecure，用 mariadb-install-db；root 身份跑一次，
  # 面板以后只管启动，不会再碰初始化。
  if [ ! -d "$PREFIX/data/mysql/mysql" ]; then
    mkdir -p "$PREFIX/data/mysql"
    chown -R "$RUN_USER" "$PREFIX/data/mysql" 2>/dev/null || true
    mariadb-install-db --datadir="$PREFIX/data/mysql" \
      --auth-root-authentication-method=normal --skip-test-db --user="$RUN_USER" >/dev/null 2>&1 \
      || warn "MariaDB 数据目录初始化失败，可在面板里点重试"
  fi
  ok "使用 MariaDB $(/usr/sbin/mariadbd --version 2>/dev/null | awk '{print $3}')"
  return 0
}

install_mysql() {
  # Oracle 只为 x86_64 出 8.0.28 的 minimal 包；ARM64 直接走发行版 MariaDB，
  # 面板本来就兼容 mariadbd / mariadb-install-db。
  if [ "$ARCH" != "x64" ]; then
    warn "ARM64 没有对应的 Oracle MySQL 8.0 包，改用发行版 MariaDB"
    install_mariadb && return 0
    warn "MariaDB 也没装上，MySQL 组件不可用"
    return 1
  fi
  local tar="mysql-8.0.28-linux-glibc2.17-x86_64-minimal.tar.xz"
  if ! fetch "$tar" "$TMPD/$tar" "https://dev.mysql.com/get/Downloads/MySQL-8.0/$tar"; then
    warn "Oracle MySQL 包下载失败，改用发行版 MariaDB"
    install_mariadb && return 0
    return 1
  fi
  mkdir -p "$TMPD/mysqlx"
  tar -xJf "$TMPD/$tar" -C "$TMPD/mysqlx" || { install_mariadb && return 0; }
  local root="" && root="$(find "$TMPD/mysqlx" -maxdepth 1 -mindepth 1 -type d | head -1)"
  [ -x "$root/bin/mysqld" ] || { install_mariadb && return 0; }
  rm -rf "$PREFIX/components/mysql"
  mkdir -p "$PREFIX/components/mysql"
  cp -a "$root/bin" "$root/lib" "$root/share" "$PREFIX/components/mysql/" 2>/dev/null || true
  [ -d "$root/support-files" ] && cp -a "$root/support-files" "$PREFIX/components/mysql/" || true
  # MySQL 8.0 的共享库依赖：Ubuntu 24.04+ 把 libaio 换成了 t64 ABI，
  # 二进制里写的还是 libaio.so.1，得手动补一条软链。
  apt-get install "${APT_OPTS[@]}" -qq --no-install-recommends \
    libaio1t64 libaio1 libnuma1 libncurses6 libtinfo6 libzstd1 liblz4-1 \
    libssl3t64 libssl3 >/dev/null 2>&1 || true
  local libdir="/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || echo x86_64-linux-gnu)"
  if [ ! -e "$libdir/libaio.so.1" ]; then
    for cand in "$libdir/libaio.so.1t64" "$libdir"/libaio.so.1t64.*; do
      if [ -e "$cand" ]; then ln -sfn "$cand" "$libdir/libaio.so.1" 2>/dev/null && break; fi
    done
  fi
  if ! "$PREFIX/components/mysql/bin/mysqld" --version >/dev/null 2>&1; then
    warn "内置 MySQL 在这台机器上缺库，改用发行版 MariaDB"
    install_mariadb || { warn "MariaDB 也没装上，MySQL 组件不可用"; return 1; }
  fi
  return 0
}

install_frp() {
  local tar="frp_0.61.0_linux_${FRP_ARCH}.tar.gz"
  fetch "$tar" "$TMPD/$tar" "https://github.com/fatedier/frp/releases/download/v0.61.0/$tar" || return 1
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
  local name="cloudflared-linux-${CF_ARCH}"
  fetch "$name" "$TMPD/cloudflared" \
    "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/${name}" || return 1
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
    if [ -n "$ONLY" ] && [ "$ONLY" != "all" ]; then
      case ",$ONLY," in *",$id,"*) ;; *) continue ;; esac
    fi
    if "$fn"; then ok "$id"; else warn "$id 未装好（面板里会显示未安装，可稍后重跑：sudo msweb.sh deps）"; fi
  done
fi

# ---------------------------------------------------------------- 端口配置 --
step "生成面板配置"
mkdir -p "$PREFIX/data/logs" "$PREFIX/data/run"
if [ -f "$PREFIX/data/config.json" ]; then
  FIRST_RUN=0
  ok "沿用已有 data/config.json（升级模式）"
  # 面板不是 root 跑的话，80/443 根本绑不上（会报 Permission denied）——
  # 老配置里如果是 80，就地改成 8081/8443。
  if [ "$RUN_USER" != "root" ] && [ -n "${NODE_BIN:-}" ]; then
    "$NODE_BIN" - "$PREFIX/data/config.json" <<'PATCH' >/dev/null 2>&1 || true
const fs = require('fs');
const [file] = process.argv.slice(2);
const cfg = JSON.parse(fs.readFileSync(file, 'utf8'));
let changed = false;
cfg.nginx = cfg.nginx || {};
if (!cfg.nginx.port || cfg.nginx.port < 1024) { cfg.nginx.port = 8081; changed = true; }
if (!cfg.nginx.sslPort || cfg.nginx.sslPort < 1024) { cfg.nginx.sslPort = 8443; changed = true; }
if (changed) fs.writeFileSync(file, JSON.stringify(cfg, null, 2));
PATCH
  fi
else
  FIRST_RUN=1
  NGINX_PORT=80;    if [ "$RUN_USER" != "root" ]; then NGINX_PORT=8081; else port_busy 80 && NGINX_PORT=8081; fi
  NGINX_SSL=443;    if [ "$RUN_USER" != "root" ]; then NGINX_SSL=8443; else port_busy 443 && NGINX_SSL=8443; fi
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
chmod 755 "$PREFIX/linux/msweb.sh" "$PREFIX/linux/install.sh" 2>/dev/null || true

# -------------------------------------------------------------------- 启动 --
if [ "$SKIP_CODE" -eq 0 ]; then
step "启动面板"
if [ -d /run/systemd/system ] && [ "$WITH_SERVICE" -eq 1 ]; then
  # NAS / 服务器一律走 systemd：重启自启，也不会被登录会话清理掉。
  "$PREFIX/linux/msweb.sh" service "$RUN_USER" >/dev/null 2>&1 || true
else
  # 没有 systemd（或者 --no-service）时手动起。注意别用 su：那样进程属于一个
  # 登录会话，会话一结束就会被 systemd-logind 收掉；setpriv 只是降权，不属于
  # 任何会话，进程能活下来。
  if [ "$RUN_USER" != "root" ] && command -v setpriv >/dev/null 2>&1; then
    runas_group="$(id -gn "$RUN_USER" 2>/dev/null || echo "$RUN_USER")"
    env HOME="/home/$RUN_USER" setpriv --reuid="$RUN_USER" --regid="$runas_group" --init-groups \
      setsid "$PREFIX/linux/msweb.sh" start >/dev/null 2>&1 || true
  elif [ "$RUN_USER" != "root" ]; then
    su -s /bin/sh "$RUN_USER" -c "$PREFIX/linux/msweb.sh restart" >/dev/null 2>&1 || true
  else
    "$PREFIX/linux/msweb.sh" restart >/dev/null 2>&1 || true
  fi
fi
# 首次初始化要建库、写初始账号，给它几秒；否则「账号密码」那一段会空着。
for _ in $(seq 1 20); do
  [ -f "$PREFIX/data/logs/initial-credentials.log" ] && break
  sleep 0.5
done
sleep 3

if "$PREFIX/linux/msweb.sh" status >/dev/null 2>&1; then
  ok "面板已启动"
else
  warn "面板没有起来，看看日志：tail -50 $PREFIX/data/logs/panel.out"
fi

# --------------------------------------------------- 面板内重装组件（提权） --
# 面板以普通用户跑，点「安装组件」时需要一个不用输密码的入口。这里只放行
# 一个白名单包装脚本，参数只能是那几个组件名，大写小写都不行。
if [ "$RUN_USER" != "root" ] && [ -d /etc/sudoers.d ]; then
  cat > /usr/local/sbin/msweb-deps <<WRAP
#!/bin/sh
set -eu
case "\${1:-all}" in
  all|nginx|mysql|redis|php|frp|cloudflared) id="\${1:-all}" ;;
  *) echo "未知组件：\$1" >&2; exit 2 ;;
esac
exec bash "${PREFIX}/linux/install.sh" --prefix "${PREFIX}" --deps-only --only="\$id"
WRAP
  chmod 755 /usr/local/sbin/msweb-deps
  printf '%s ALL=(root) NOPASSWD: /usr/local/sbin/msweb-deps\n' "$RUN_USER" > /etc/sudoers.d/msweb-deps
  chmod 440 /etc/sudoers.d/msweb-deps
  if command -v visudo >/dev/null 2>&1 && ! visudo -cf /etc/sudoers.d/msweb-deps >/dev/null 2>&1; then
    rm -f /etc/sudoers.d/msweb-deps
    warn "sudoers 规则没通过校验，面板内的组件安装将不可用（仍可用 sudo msweb deps）"
  fi
fi

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
printf '\n%s  ✔ 安装完成%s\n' "$C_OK" "$C_OFF"
printf '     本机面板   http://%s:%s\n' "${IP:-127.0.0.1}" "$PORT"

# 首次安装：直接把一次性的账号密码打在屏幕上，不用去翻日志文件。
if [ "${FIRST_RUN:-0}" -eq 1 ] && [ -f "$PREFIX/data/logs/initial-credentials.log" ]; then
  printf '\n     首次登录账号密码（只显示这一次）：\n'
  sed -n '1,6p' "$PREFIX/data/logs/initial-credentials.log" | sed 's/^/       /'
  printf '\n     %s已保存到 %s/data/logs/initial-credentials.log%s\n' "$C_DIM" "$PREFIX" "$C_OFF"
fi

printf '     启停命令   sudo msweb start|stop|restart|status|logs|deps\n'
printf '     公网访问   用 Cloudflare 隧道 / FRP 把自己域名指向 http://127.0.0.1:%s 即可\n\n' "$PORT"
else
  printf '\n%s  ✔ 组件处理完成%s\n\n' "$C_OK" "$C_OFF"
fi
