#!/bin/sh
# Uninstall Agent then Service on the same VPS.
# Partial:
#   curl -fsSL https://panel.example.com/install/uninstall-colocated.sh | sudo bash -s -- partial
# Complete:
#   curl -fsSL https://panel.example.com/install/uninstall-colocated.sh | sudo bash -s -- full
# Only RelayDock install directories and owned service files are removed.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock}"
MODE="${1:-}"
PURGE=0

choose_mode() {
  mode="${1:-}"
  case "${mode}" in
    full|purge|complete|--purge|--full) PURGE=1; MODE="full" ;;
    partial|keep|--partial|--keep) PURGE=0; MODE="partial" ;;
    "")
      if [ "${RELAYDOCK_PURGE:-0}" = "1" ]; then
        PURGE=1
        MODE="full"
      elif [ -r /dev/tty ] && [ -w /dev/tty ]; then
        echo "请选择同机卸载方式:" > /dev/tty
        echo "  1) 部分卸载：停止服务并删除程序，保留配置和数据" > /dev/tty
        echo "  2) 完全卸载：只删除本程序安装目录、配置和数据" > /dev/tty
        printf "请输入 [1/2]，默认 1: " > /dev/tty
        choice=""
        read -r choice < /dev/tty || choice="1"
        case "${choice}" in
          2|full|purge|complete|FULL|PURGE) PURGE=1; MODE="full" ;;
          *) PURGE=0; MODE="partial" ;;
        esac
      else
        PURGE=0
        MODE="partial"
      fi
      ;;
    *)
      echo "用法: uninstall-colocated.sh [partial|full]" >&2
      exit 1
      ;;
  esac
}

choose_mode "${MODE}"

run_one() {
  name="$1"
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/${name}" ]; then
    env RELAYDOCK_PURGE="${PURGE}" \
      sh "${SCRIPT_DIR}/${name}" "${MODE}"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/${name}" | env \
    RELAYDOCK_PURGE="${PURGE}" \
    sh -s -- "${MODE}"
}

echo "==> [1/2] 卸载 Agent"
run_one uninstall-agent.sh

echo "==> [2/2] 卸载面板"
run_one uninstall-service.sh

if [ "${PURGE}" = "1" ]; then
  rm -f /usr/local/bin/rdui /usr/bin/rdui /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock /etc/profile.d/rdui.sh /etc/profile.d/relaydock.sh
  echo "已删除管理命令 rdui"
else
  echo "部分卸载完成：配置、数据和 rdui 已保留。"
fi

echo "同机卸载完成。"
