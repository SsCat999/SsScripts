#!/bin/sh
# RelayDock one-click control menu.
# First use / reinstall menu:
#   curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/relaydock.sh | sudo bash
# After install, reload PATH then use:
#   source /etc/profile.d/relaydock.sh; hash -r; sudo relaydock
#   sudo relaydock status|start|stop|restart|update|uninstall|log
#
# script-rev: 2026-12-17-envpath
set -eu

SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock}"
CTL_PATH="/usr/local/bin/relaydock"
SERVICE_UNIT="relaydock"
AGENT_UNIT="relaydock-agent"
SERVICE_ENV="/etc/relaydock/service.env"
AGENT_ENV="/etc/relaydock/agent.env"

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用 root 执行（sudo relaydock）" >&2
    exit 1
  fi
}

have_service() {
  [ -f "${SERVICE_ENV}" ] || [ -x /opt/relaydock/bin/relaydock-service ] || systemctl list-unit-files "${SERVICE_UNIT}.service" >/dev/null 2>&1
}

have_agent() {
  [ -f "${AGENT_ENV}" ] || [ -x /opt/relaydock-agent/bin/relaydock-agent ] || systemctl list-unit-files "${AGENT_UNIT}.service" >/dev/null 2>&1
}

run_remote() {
  name="$1"
  shift
  curl -fsSL "${SCRIPT_BASE}/${name}" | sh -s -- "$@"
}

install_self() {
  need_root
  tmp="$(mktemp)"
  self_ok=0
  # Prefer copying this file when launched from a real path (not curl|bash).
  case "${0:-}" in
    *ctl.sh|*relaydock.sh|"${CTL_PATH}")
      if [ -f "$0" ] && grep -q 'RelayDock one-click control' "$0" 2>/dev/null; then
        cp -f "$0" "${tmp}"
        self_ok=1
      fi
      ;;
  esac
  if [ "${self_ok}" != "1" ]; then
    if ! curl -fsSL "${SCRIPT_BASE}/relaydock.sh" -o "${tmp}"; then
      curl -fsSL "${SCRIPT_BASE}/ctl.sh" -o "${tmp}"
    fi
  fi
  install -m 0755 "${tmp}" "${CTL_PATH}"
  rm -f "${tmp}"
  # Prefer /usr/bin so current shells find it without reloading PATH.
  ln -sfn "${CTL_PATH}" /usr/bin/relaydock
  # Persist PATH for login shells that omit /usr/local/bin.
  if [ -d /etc/profile.d ]; then
    cat > /etc/profile.d/relaydock.sh <<'EOF'
# RelayDock management CLI
export PATH="/usr/local/bin:/usr/bin:${PATH}"
EOF
    chmod 0644 /etc/profile.d/relaydock.sh
  fi
  hash -r 2>/dev/null || true
  echo "已安装管理命令: ${CTL_PATH} 以及 /usr/bin/relaydock"
  echo "当前终端请执行下面两行后再用（或重新 SSH 登录）："
  echo "  source /etc/profile.d/relaydock.sh 2>/dev/null || true"
  echo "  hash -r"
  echo "  sudo relaydock"
}

ensure_local_command() {
  # curl|bash 第一次进入菜单时，先落到本机命令，避免退出后找不到 relaydock。
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用: curl -fsSL ${SCRIPT_BASE}/relaydock.sh | sudo bash" >&2
    echo "安装后执行: source /etc/profile.d/relaydock.sh; hash -r; sudo relaydock" >&2
    return 0
  fi
  # Always refresh local command on menu entry so curl|bash picks up latest script.
  install_self
}

unit_action() {
  action="$1"
  unit="$2"
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "未找到 systemd" >&2
    return 1
  fi
  case "${action}" in
    start) systemctl start "${unit}" ;;
    stop) systemctl stop "${unit}" ;;
    restart) systemctl restart "${unit}" ;;
    enable) systemctl enable "${unit}" >/dev/null ;;
    disable) systemctl disable "${unit}" >/dev/null 2>&1 || true ;;
    status) systemctl --no-pager --full status "${unit}" || true ;;
    *)
      echo "unknown action ${action}" >&2
      return 1
      ;;
  esac
}

cmd_status() {
  echo "======== RelayDock 状态 ========"
  if have_service; then
    echo "[面板 service]"
    systemctl is-active "${SERVICE_UNIT}" 2>/dev/null || echo "inactive"
    systemctl --no-pager -l status "${SERVICE_UNIT}" 2>/dev/null | sed -n '1,12p' || true
  else
    echo "[面板] 未安装"
  fi
  echo
  if have_agent; then
    echo "[节点 agent]"
    systemctl is-active "${AGENT_UNIT}" 2>/dev/null || echo "inactive"
    systemctl --no-pager -l status "${AGENT_UNIT}" 2>/dev/null | sed -n '1,12p' || true
  else
    echo "[节点] 未安装"
  fi
}

cmd_start() {
  need_root
  target="${1:-all}"
  case "${target}" in
    panel|service) unit_action start "${SERVICE_UNIT}" ;;
    agent) unit_action start "${AGENT_UNIT}" ;;
    all|"")
      have_service && unit_action start "${SERVICE_UNIT}" || true
      have_agent && unit_action start "${AGENT_UNIT}" || true
      ;;
    *) echo "用法: relaydock start [panel|agent|all]" >&2; exit 1 ;;
  esac
  cmd_status
}

cmd_stop() {
  need_root
  target="${1:-all}"
  case "${target}" in
    panel|service) unit_action stop "${SERVICE_UNIT}" ;;
    agent) unit_action stop "${AGENT_UNIT}" ;;
    all|"")
      have_agent && unit_action stop "${AGENT_UNIT}" || true
      have_service && unit_action stop "${SERVICE_UNIT}" || true
      ;;
    *) echo "用法: relaydock stop [panel|agent|all]" >&2; exit 1 ;;
  esac
}

cmd_restart() {
  need_root
  target="${1:-all}"
  case "${target}" in
    panel|service) unit_action restart "${SERVICE_UNIT}" ;;
    agent) unit_action restart "${AGENT_UNIT}" ;;
    all|"")
      have_service && unit_action restart "${SERVICE_UNIT}" || true
      have_agent && unit_action restart "${AGENT_UNIT}" || true
      ;;
    *) echo "用法: relaydock restart [panel|agent|all]" >&2; exit 1 ;;
  esac
  cmd_status
}

cmd_log() {
  target="${1:-}"
  lines="${2:-80}"
  if [ -z "${target}" ]; then
    if have_service && have_agent; then
      target="all"
    elif have_agent; then
      target="agent"
    else
      target="panel"
    fi
  fi
  case "${target}" in
    panel|service) journalctl -u "${SERVICE_UNIT}" -n "${lines}" --no-pager -e ;;
    agent) journalctl -u "${AGENT_UNIT}" -n "${lines}" --no-pager -e ;;
    all)
      echo "---- panel ----"
      journalctl -u "${SERVICE_UNIT}" -n "${lines}" --no-pager -e || true
      echo "---- agent ----"
      journalctl -u "${AGENT_UNIT}" -n "${lines}" --no-pager -e || true
      ;;
    *) echo "用法: relaydock log [panel|agent|all] [行数]" >&2; exit 1 ;;
  esac
}

cmd_update() {
  need_root
  target="${1:-}"
  if [ -z "${target}" ]; then
    if have_service && have_agent; then
      target="all"
    elif have_agent; then
      target="agent"
    elif have_service; then
      target="panel"
    else
      echo "未检测到已安装组件，请先安装。" >&2
      exit 1
    fi
  fi
  case "${target}" in
    panel|service) run_remote update-service.sh ;;
    agent) run_remote update-agent.sh ;;
    all|colocated) run_remote update-colocated.sh ;;
    *) echo "用法: relaydock update [panel|agent|all]" >&2; exit 1 ;;
  esac
  install_self
}

cmd_uninstall() {
  need_root
  target="${1:-}"
  purge="${2:-}"
  export RELAYDOCK_PURGE=0
  if [ "${purge}" = "purge" ] || [ "${purge}" = "--purge" ] || [ "${RELAYDOCK_PURGE:-0}" = "1" ]; then
    export RELAYDOCK_PURGE=1
  fi
  if [ -z "${target}" ]; then
    if have_service && have_agent; then
      target="all"
    elif have_agent; then
      target="agent"
    elif have_service; then
      target="panel"
    else
      echo "未检测到已安装组件。" >&2
      exit 1
    fi
  fi
  case "${target}" in
    panel|service) run_remote uninstall-service.sh ;;
    agent) run_remote uninstall-agent.sh ;;
    all|colocated) run_remote uninstall-colocated.sh ;;
    *) echo "用法: relaydock uninstall [panel|agent|all] [purge]" >&2; exit 1 ;;
  esac
  if [ "${target}" = "all" ] || [ "${target}" = "colocated" ]; then
    rm -f "${CTL_PATH}"
  elif [ "${target}" = "panel" ] || [ "${target}" = "service" ]; then
    have_agent || rm -f "${CTL_PATH}"
  elif [ "${target}" = "agent" ]; then
    have_service || rm -f "${CTL_PATH}"
  fi
}

cmd_install_panel() {
  need_root
  # install-service.sh runs its own interactive wizard (domain/IP, listen, DB, admin).
  if [ "$#" -ge 1 ]; then
    run_remote install-service.sh "$@"
  else
    run_remote install-service.sh
  fi
  install_self
}

cmd_install_agent() {
  need_root
  server="${1:-}"
  node="${2:-}"
  token="${3:-}"
  adapter="${4:-}"
  if [ -z "${server}" ] || [ -z "${node}" ] || [ -z "${token}" ]; then
    printf "面板地址 (同机填 local): "
    read -r server
    printf "节点 ID: "
    read -r node
    printf "节点令牌: "
    read -r token
    printf "适配器 sing-box/xray [sing-box]: "
    read -r adapter
  fi
  adapter="${adapter:-sing-box}"
  run_remote install-agent.sh "${server}" "${node}" "${token}" "${adapter}"
  install_self
}

show_menu() {
  while true; do
    echo
    echo "======== RelayDock 管理 ========"
    echo "1. 安装面板"
    echo "2. 安装节点 Agent"
    echo "3. 更新"
    echo "4. 启动"
    echo "5. 停止"
    echo "6. 重启"
    echo "7. 状态"
    echo "8. 日志"
    echo "9. 卸载"
    echo "0. 退出"
    echo "================================"
    printf "请选择 [0-9]: "
    read -r choice || exit 0
    case "${choice}" in
      1) cmd_install_panel ;;
      2) cmd_install_agent ;;
      3)
        printf "更新范围 panel/agent/all [all]: "
        read -r t
        cmd_update "${t:-all}"
        ;;
      4)
        printf "启动范围 panel/agent/all [all]: "
        read -r t
        cmd_start "${t:-all}"
        ;;
      5)
        printf "停止范围 panel/agent/all [all]: "
        read -r t
        cmd_stop "${t:-all}"
        ;;
      6)
        printf "重启范围 panel/agent/all [all]: "
        read -r t
        cmd_restart "${t:-all}"
        ;;
      7) cmd_status ;;
      8)
        printf "日志范围 panel/agent/all [all]: "
        read -r t
        cmd_log "${t:-all}"
        ;;
      9)
        printf "卸载范围 panel/agent/all [all]: "
        read -r t
        printf "是否清空数据? y/N: "
        read -r p
        case "${p}" in
          y|Y|yes|YES) cmd_uninstall "${t:-all}" purge ;;
          *) cmd_uninstall "${t:-all}" ;;
        esac
        ;;
      0|q|Q) exit 0 ;;
      *) echo "无效选项" ;;
    esac
  done
}

usage() {
  cat <<'EOF'
用法:
  relaydock                  打开菜单
  relaydock install-panel [URL] [密码]
  relaydock install-agent [面板地址|local] [节点ID] [令牌]
  relaydock update [panel|agent|all]
  relaydock start|stop|restart [panel|agent|all]
  relaydock status
  relaydock log [panel|agent|all] [行数]
  relaydock uninstall [panel|agent|all] [purge]
  relaydock install-ctl      仅安装本管理命令到 /usr/local/bin/relaydock
EOF
}

main() {
  cmd="${1:-menu}"
  if [ "$#" -gt 0 ]; then
    shift
  fi
  case "${cmd}" in
    menu|"")
      ensure_local_command
      show_menu
      ;;
    install-panel|panel) cmd_install_panel "$@" ;;
    install-agent|agent) cmd_install_agent "$@" ;;
    update) cmd_update "$@" ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    restart) cmd_restart "$@" ;;
    status) cmd_status ;;
    log|logs) cmd_log "$@" ;;
    uninstall|remove) cmd_uninstall "$@" ;;
    install-ctl|self-install) install_self ;;
    help|-h|--help) usage ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
