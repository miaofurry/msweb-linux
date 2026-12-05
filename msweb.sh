#!/usr/bin/env bash
# =============================================================================
#  MSweb 服务控制
#
#    msweb start | stop | restart | status | logs [n] | follow | deps
#    msweb service [用户]     装成 systemd 服务（推荐，NAS 重启也能自己起来）
#
#  安装时由 install.sh 放到 <prefix>/linux/msweb.sh，并在 /usr/local/bin/msweb
#  放一个软链接，所以装完之后直接敲 msweb 就行。
#
#  两种运行方式：
#    · 有 systemd 单元（msweb.service）→ 一切交给 systemctl
#    · 没有 → 直接 setsid 起来（临时调试用；NAS 的 logind 可能会在会话结束时
#      杀掉用户进程，所以正式部署请用 service 子命令）
# =============================================================================
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="$(cd "$SELF_DIR/.." && pwd)"
UNIT_NAME="msweb.service"
UNIT_PATH="/etc/systemd/system/$UNIT_NAME"

C_OK=$'\033[38;5;114m'; C_ERR=$'\033[38;5;203m'; C_DIM=$'\033[2m'
C_ORG=$'\033[38;5;209m'; C_OFF=$'\033[0m'

PID_FILE="$PREFIX/data/run/panel.pid"
OUT_LOG="$PREFIX/data/logs/panel.out"
CONFIG="$PREFIX/data/config.json"

find_node() {
  if [ -x "$PREFIX/runtime/bin/node" ]; then echo "$PREFIX/runtime/bin/node"; return; fi
  command -v node 2>/dev/null || true
}

read_port() {
  local node port=''
  node="$(find_node)"
  if [ -n "$node" ]; then
    port="$("$node" -e 'try{const c=require(process.argv[1]);process.stdout.write(String(c.panel&&c.panel.port||11451))}catch{process.stdout.write("11451")}' "$CONFIG" 2>/dev/null)"
  fi
  echo "${MSWEB_PORT:-${port:-11451}}"
}

read_host() {
  local node host=''
  node="$(find_node)"
  host="$("$node" -e 'try{const c=require(process.argv[1]);process.stdout.write(c.panel&&c.panel.host||"0.0.0.0")}catch{process.stdout.write("0.0.0.0")}' "$CONFIG" 2>/dev/null)"
  echo "${host:-0.0.0.0}"
}

pid_alive() {
  [ -f "$PID_FILE" ] || return 1
  local pid && pid="$(cat "$PID_FILE" 2>/dev/null)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

have_unit() { [ -f "$UNIT_PATH" ] && command -v systemctl >/dev/null 2>&1; }

write_unit() {
  local user="${1:-${SUDO_USER:-root}}"
  local node && node="$(find_node)"
  cat > "$UNIT_PATH" <<UNIT
[Unit]
Description=MSweb 建站面板
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${user}
WorkingDirectory=${PREFIX}
Environment=HOME=${PREFIX}
ExecStart=${node} ${PREFIX}/app/main.mjs --console --no-tray --no-browser
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT
}

start() {
  if have_unit; then
    systemctl start "$UNIT_NAME" && sleep 1 && status && return 0
    printf '  %s✘ systemd 启动失败：journalctl -u %s -n 30%s\n' "$C_ERR" "$UNIT_NAME" "$C_OFF"
    return 1
  fi
  if pid_alive; then
    printf '  %s已经运行中%s (pid %s)\n' "$C_OK" "$C_OFF" "$(cat "$PID_FILE")"
    return 0
  fi
  local node host port
  node="$(find_node)"
  [ -n "$node" ] || { printf '  %s找不到 node，请先跑一次安装脚本%s\n' "$C_ERR" "$C_OFF"; return 1; }
  host="$(read_host)"; port="$(read_port)"
  mkdir -p "$PREFIX/data/logs" "$PREFIX/data/run"
  # setsid：脱离当前会话。nohup 只挡 SIGHUP，挡不住会话清理时的 SIGKILL。
  if command -v setsid >/dev/null 2>&1; then
    setsid "$node" "$PREFIX/app/main.mjs" --console --no-tray --no-browser --host "$host" --port "$port" \
      >>"$OUT_LOG" 2>&1 < /dev/null &
  else
    nohup "$node" "$PREFIX/app/main.mjs" --console --no-tray --no-browser --host "$host" --port "$port" \
      >>"$OUT_LOG" 2>&1 < /dev/null &
  fi
  local launcher=$!
  for _ in $(seq 1 40); do
    sleep 0.25
    if pid_alive; then
      printf '  %s✔ 面板已启动%s  http://%s:%s  %s(pid %s)%s\n' \
        "$C_OK" "$C_OFF" "$( [ "$host" = "0.0.0.0" ] && echo 127.0.0.1 || echo "$host" )" "$port" "$C_DIM" "$(cat "$PID_FILE")" "$C_OFF"
      return 0
    fi
    kill -0 "$launcher" 2>/dev/null || break
  done
  printf '  %s✘ 启动失败，最后 20 行日志：%s\n' "$C_ERR" "$C_OFF"
  tail -20 "$OUT_LOG" 2>/dev/null
  return 1
}

stop() {
  if have_unit; then
    systemctl stop "$UNIT_NAME" 2>/dev/null
    printf '  %s✔ 已停止%s\n' "$C_OK" "$C_OFF"
    return 0
  fi
  if ! pid_alive; then
    printf '  %s没有在运行%s\n' "$C_DIM" "$C_OFF"
    rm -f "$PID_FILE"
    return 0
  fi
  local pid && pid="$(cat "$PID_FILE")"
  printf '  正在停止 (pid %s) …\n' "$pid"
  kill -TERM "$pid" 2>/dev/null
  for _ in $(seq 1 60); do
    sleep 0.25
    kill -0 "$pid" 2>/dev/null || { rm -f "$PID_FILE"; printf '  %s✔ 已停止%s\n' "$C_OK" "$C_OFF"; return 0; }
  done
  kill -KILL "$pid" 2>/dev/null
  rm -f "$PID_FILE"
  printf '  %s✔ 已强制停止%s\n' "$C_OK" "$C_OFF"
}

status() {
  local port host
  port="$(read_port)"; host="$(read_host)"
  if have_unit && systemctl is-active --quiet "$UNIT_NAME"; then
    printf '  %s● 运行中（systemd）%s  %shttp://%s:%s%s\n' "$C_OK" "$C_OFF" "$C_DIM" \
      "$( [ "$host" = "0.0.0.0" ] && echo 127.0.0.1 || echo "$host" )" "$port" "$C_OFF"
    return 0
  fi
  if pid_alive; then
    printf '  %s● 运行中%s  pid %s  %shttp://%s:%s%s\n' "$C_OK" "$C_OFF" \
      "$(cat "$PID_FILE")" "$C_DIM" "$( [ "$host" = "0.0.0.0" ] && echo 127.0.0.1 || echo "$host" )" "$port" "$C_OFF"
    return 0
  fi
  printf '  %s○ 未运行%s\n' "$C_DIM" "$C_OFF"
  return 1
}

deps() {
  printf '  %s▸ 重新安装组件%s\n' "$C_ORG" "$C_OFF"
  bash "$PREFIX/linux/install.sh" --prefix "$PREFIX" --deps-only ${1:+--only="$1"}
}

install_service() {
  local user="${1:-${SUDO_USER:-root}}"
  write_unit "$user"
  systemctl daemon-reload
  systemctl enable "$UNIT_NAME" >/dev/null 2>&1 || true
  # 手动起的进程会占着端口，先收掉再交给 systemd。
  if pid_alive; then
    local pid && pid="$(cat "$PID_FILE")"
    kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 20); do sleep 0.25; kill -0 "$pid" 2>/dev/null || break; done
    rm -f "$PID_FILE"
  fi
  if systemctl restart "$UNIT_NAME"; then
    sleep 2
    printf '  %s✔ 已装成 systemd 服务（开机自启）：%s%s\n' "$C_OK" "$UNIT_NAME" "$C_OFF"
  else
    printf '  %s!%s 服务已写入，但启动失败：journalctl -u %s -n 30\n' "$C_ERR" "$C_OFF" "$UNIT_NAME"
    return 1
  fi
}

cmd="${1:-status}"
case "$cmd" in
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  status) status ;;
  logs)
    lines="${2:-60}"
    if have_unit; then journalctl -u "$UNIT_NAME" -n "$lines" --no-pager 2>/dev/null | tail -n "$lines"; fi
    tail -n "$lines" "$OUT_LOG" 2>/dev/null || echo "还没有日志：$OUT_LOG"
    ;;
  follow) tail -f "$OUT_LOG" ;;
  deps) deps ;;
  service) install_service "${2:-}" ;;
  *)
    printf '用法：msweb {start|stop|restart|status|logs [n]|follow|deps|service <user>}\n'
    exit 1
    ;;
esac
