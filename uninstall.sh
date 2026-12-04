#!/usr/bin/env bash
# =============================================================================
#  MSweb Linux 卸载
#
#    curl -fsSL https://dawn.jmjmc.icu/uninstall.sh | sudo bash
#
#  默认只停服务、删 systemd 单元，保留程序与 data/（站点、数据库都在里面）。
#  真要全删：sudo bash uninstall.sh --purge
# =============================================================================
set -uo pipefail

PREFIX="${MSWEB_PREFIX:-/opt/msweb}"
PURGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) PREFIX="${2:?}"; shift 2 ;;
    --purge) PURGE=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 1 ;;
  esac
done

C_OK=$'\033[38;5;114m'; C_ERR=$'\033[38;5;203m'; C_OFF=$'\033[0m'
step() { printf '\n\033[38;5;209m▸ %s%s\n' "$*" "$C_OFF"; }

[ "$(id -u)" -eq 0 ] || { printf '%s需要 root%s\n' "$C_ERR" "$C_OFF" >&2; exit 1; }

step "停止服务"
systemctl disable --now msweb 2>/dev/null || true
[ -f "$PREFIX/linux/msweb.sh" ] && bash "$PREFIX/linux/msweb.sh" stop >/dev/null 2>&1 || true
rm -f /etc/systemd/system/msweb.service
systemctl daemon-reload 2>/dev/null || true
rm -f /usr/local/bin/msweb
printf '  %s✔ 服务已停止并移除%s\n' "$C_OK" "$C_OFF"

if [ "$PURGE" -eq 1 ]; then
  step "删除程序目录 $PREFIX（含 data/ 站点与数据库）"
  rm -rf "$PREFIX"
  printf '  %s✔ 已删除%s\n' "$C_OK" "$C_OFF"
else
  printf '\n  程序留在 %s，数据没动。要连目录一起删：sudo bash uninstall.sh --purge\n\n' "$PREFIX"
fi
