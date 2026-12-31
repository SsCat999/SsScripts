#!/bin/sh
# Uninstall RelayDock rd-agent.
# Partial (keep config and data):
#   curl -fsSL https://panel.example.com/install/uninstall-agent.sh | sudo bash -s -- partial
# Complete (also remove this agent's config and data):
#   curl -fsSL https://panel.example.com/install/uninstall-agent.sh | sudo bash -s -- full
# Only files installed for rd-agent are removed. Shared cores such as
# /usr/local/bin/xray and /usr/local/bin/sing-box are left untouched.
set -eu

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用 root 执行（sudo）。" >&2
    exit 1
  fi
}

PREFIX="${RELAYDOCK_AGENT_PREFIX:-/opt/relaydock-agent}"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/agent.env"
UNIT_FILE="/etc/systemd/system/rd-agent.service"
SERVICE_PREFIX="${RELAYDOCK_PREFIX:-/opt/relaydock}"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
PURGE=0

choose_mode() {
  mode="${1:-}"
  case "${mode}" in
    full|purge|complete|--purge|--full) PURGE=1 ;;
    partial|keep|--partial|--keep) PURGE=0 ;;
    "")
      if [ "${RELAYDOCK_PURGE:-0}" = "1" ]; then
        PURGE=1
      elif [ -r /dev/tty ] && [ -w /dev/tty ]; then
        echo "请选择 Agent 卸载方式:" > /dev/tty
        echo "  1) 部分卸载：停止服务并删除程序，保留配置和数据" > /dev/tty
        echo "  2) 完全卸载：只删除本 Agent 安装目录、配置和数据" > /dev/tty
        printf "请输入 [1/2]，默认 1: " > /dev/tty
        choice=""
        read -r choice < /dev/tty || choice="1"
        case "${choice}" in
          2|full|purge|complete|FULL|PURGE) PURGE=1 ;;
          *) PURGE=0 ;;
        esac
      else
        PURGE=0
      fi
      ;;
    *)
      echo "用法: uninstall-agent.sh [partial|full]" >&2
      exit 1
      ;;
  esac
}

service_present() {
  [ -f "${ENV_DIR}/service.env" ] || [ -x "${SERVICE_PREFIX}/bin/rd-server" ] || [ -f /etc/systemd/system/rd-server.service ]
}

agent_present() {
  [ -f "${ENV_FILE}" ] || [ -x "${PREFIX}/bin/rd-agent" ] || [ -f "${UNIT_FILE}" ]
}

stop_owned_processes() {
  prefix="$1"
  [ -d /proc ] || return 0
  for pid_dir in /proc/[0-9]*; do
    pid="${pid_dir#/proc/}"
    exe="$(readlink "${pid_dir}/exe" 2>/dev/null || true)"
    cmd=""
    if [ -r "${pid_dir}/cmdline" ]; then
      cmd="$(tr '\0' ' ' < "${pid_dir}/cmdline" 2>/dev/null || true)"
    fi
    case "${exe}" in
      "${prefix}"/*)
        kill "${pid}" 2>/dev/null || true
        continue
        ;;
    esac
    case "${cmd}" in
      *"${prefix}/"*)
        base="${exe##*/}"
        case "${base}" in
          xray|sing-box|rd-agent)
            kill "${pid}" 2>/dev/null || true
            ;;
        esac
        ;;
    esac
  done
}

remove_ctl_if_unused() {
  if service_present || agent_present; then
    return 0
  fi
  rm -f /usr/local/bin/rdui /usr/bin/rdui /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock /etc/profile.d/rdui.sh /etc/profile.d/relaydock.sh
  echo "已删除管理命令 rdui"
}

remove_user_if_unused() {
  if service_present || agent_present; then
    return 0
  fi
  if id "${SERVICE_USER}" >/dev/null 2>&1; then
    userdel "${SERVICE_USER}" 2>/dev/null || true
    echo "已删除用户 ${SERVICE_USER}"
  fi
}

need_root
choose_mode "${1:-}"

echo "==> 停止 rd-agent"
if command -v systemctl >/dev/null 2>&1; then
  systemctl stop rd-agent 2>/dev/null || true
  systemctl disable rd-agent 2>/dev/null || true
  systemctl stop rd-firewall-agent.path rd-firewall-agent.service 2>/dev/null || true
  systemctl disable rd-firewall-agent.path 2>/dev/null || true
fi

if [ -f "${UNIT_FILE}" ]; then
  rm -f "${UNIT_FILE}"
  echo "已删除 ${UNIT_FILE}"
fi
if [ -x "${PREFIX}/bin/rd-firewall" ]; then
  mkdir -p "${PREFIX}/data"
  printf '%s\n' '{"backend":"off","comment":"relaydock-agent","ports":[]}' > "${PREFIX}/data/firewall-desired.json"
  "${PREFIX}/bin/rd-firewall" sync \
    --state "${PREFIX}/data/firewall-desired.json" \
    --applied "${PREFIX}/data/firewall-applied.json" \
    --status "${PREFIX}/data/firewall-status.json" >/dev/null 2>&1 || true
fi
rm -f /etc/systemd/system/rd-firewall-agent.service /etc/systemd/system/rd-firewall-agent.path
systemctl daemon-reload 2>/dev/null || true

stop_owned_processes "${PREFIX}"

rm -f "${PREFIX}/bin/rd-agent" "${PREFIX}/bin/rd-agent.next" "${PREFIX}/bin/rd-firewall"

if [ "${PURGE}" = "1" ]; then
  echo "==> 完全卸载：只删除本 Agent 安装目录、配置和数据"
  rm -rf "${PREFIX}"
  rm -f "${ENV_FILE}"
  if [ -d "${ENV_DIR}" ] && [ ! -f "${ENV_DIR}/service.env" ]; then
    rm -rf "${ENV_DIR}"
  fi
  echo "已删除 ${PREFIX} 与 Agent 配置"
  echo "未删除 /usr/local/bin/xray、/usr/local/bin/sing-box 或其他软件文件。"
  remove_ctl_if_unused
  remove_user_if_unused
else
  echo "==> 部分卸载：已删除程序和服务，配置与数据已保留"
  echo "保留: ${ENV_FILE}"
  echo "保留: ${PREFIX}/data"
  echo "已保留系统中的 sing-box / xray 与管理命令 rdui。"
fi

echo "Agent 卸载完成。"
