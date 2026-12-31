#!/bin/sh
# RelayDock unified management command.
# First use:
#   bash <(curl -Ls https://panel.example.com/install/rdui.sh)
#   curl -fsSL https://panel.example.com/install/rdui.sh | sudo bash
# Daily use:
#   sudo rdui
#   sudo rdui install-server|install-agent|update|start|stop|restart|status|cert
#
# script-rev: 2026-12-26-rdui
set -eu

GITHUB_SCRIPT_BASE="https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock"
if [ -z "${RELAYDOCK_SCRIPT_BASE:-}" ]; then
  if [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
    RELAYDOCK_SCRIPT_BASE="${RELAYDOCK_PANEL_URL%/}/install"
  else
    RELAYDOCK_SCRIPT_BASE="${GITHUB_SCRIPT_BASE}"
  fi
fi
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE}"
export RELAYDOCK_SCRIPT_BASE RELAYDOCK_PANEL_URL

is_github_url() {
  case "$1" in
    *github.com/*|*githubusercontent.com/*) return 0 ;;
    *) return 1 ;;
  esac
}

append_proxy_candidate() {
  candidate="$1"
  [ -n "${candidate}" ] || return 0
  case " ${PROXY_CANDIDATES} " in
    *" ${candidate} "*) return 0 ;;
  esac
  PROXY_CANDIDATES="${PROXY_CANDIDATES} ${candidate}"
}


append_wsl_host_proxy() {
  host_ip="$1"
  [ -n "${host_ip}" ] || return 0
  case "${host_ip}" in
    127.*|::1) return 0 ;;
  esac
  append_proxy_candidate "socks5h://${host_ip}:1080"
  append_proxy_candidate "http://${host_ip}:1080"
  append_proxy_candidate "socks5h://${host_ip}:10808"
  append_proxy_candidate "http://${host_ip}:10808"
  append_proxy_candidate "http://${host_ip}:7890"
  append_proxy_candidate "http://${host_ip}:7897"
}

collect_download_proxies() {
  PROXY_CANDIDATES=""
  append_proxy_candidate "${RELAYDOCK_DOWNLOAD_PROXY:-}"
  append_proxy_candidate "${ALL_PROXY:-}"
  append_proxy_candidate "${all_proxy:-}"
  append_proxy_candidate "${HTTPS_PROXY:-}"
  append_proxy_candidate "${https_proxy:-}"
  append_proxy_candidate "${HTTP_PROXY:-}"
  append_proxy_candidate "${http_proxy:-}"
  append_proxy_candidate "socks5h://127.0.0.1:1080"
  append_proxy_candidate "http://127.0.0.1:1080"
  append_proxy_candidate "socks5h://127.0.0.1:10808"
  append_proxy_candidate "http://127.0.0.1:7890"
  append_proxy_candidate "http://127.0.0.1:7897"
  if grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
    # WSL2 NAT: Windows host is usually the default gateway.
    # resolv.conf nameserver is often a DNS stub such as 10.255.255.254.
    for host_ip in $(ip route 2>/dev/null | awk '/default/ { print $3; exit }' || true)       $(awk '/^nameserver / { print $2 }' /etc/resolv.conf 2>/dev/null || true); do
      append_wsl_host_proxy "${host_ip}"
    done
  fi
}

fetch_url() {
  source_url="$1"
  target_file="$2"
  proxy_url="$3"
  direct="$4"
  if command -v curl >/dev/null 2>&1; then
    if [ "${direct}" = "1" ]; then
      curl -fsSL --noproxy '*' --retry 2 --connect-timeout 8 "${source_url}" -o "${target_file}"
    elif [ -n "${proxy_url}" ]; then
      curl -fsSL --proxy "${proxy_url}" --retry 2 --connect-timeout 6 "${source_url}" -o "${target_file}"
    else
      curl -fsSL --retry 3 --connect-timeout 15 "${source_url}" -o "${target_file}"
    fi
  elif command -v wget >/dev/null 2>&1; then
    if [ "${direct}" = "1" ]; then
      wget -q --no-proxy --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
    elif [ -n "${proxy_url}" ]; then
      https_proxy="${proxy_url}" http_proxy="${proxy_url}" all_proxy="${proxy_url}" \
        wget -q --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
    else
      wget -q --timeout=15 --tries=3 -O "${target_file}" "${source_url}"
    fi
  else
    return 1
  fi
}

download() {
  source_url="$1"
  target_file="$2"
  if ! is_github_url "${source_url}"; then
    fetch_url "${source_url}" "${target_file}" "" ""
    return
  fi
  echo "Checking GitHub connectivity for ${source_url}"
  if fetch_url "${source_url}" "${target_file}" "" "1"; then
    echo "GitHub is reachable directly."
    return 0
  fi
  echo "GitHub is not reachable directly; looking for a proxy..."
  collect_download_proxies
  for proxy_url in ${PROXY_CANDIDATES}; do
    echo "Trying proxy ${proxy_url}"
    if fetch_url "${source_url}" "${target_file}" "${proxy_url}" ""; then
      echo "Downloaded through proxy ${proxy_url}"
      return 0
    fi
  done
  echo "无法直连 GitHub，也没有找到可用代理。" >&2
  echo "请开启 SOCKS5 或 HTTP 代理后重试，例如: export ALL_PROXY=socks5h://127.0.0.1:1080" >&2
  return 1
}

CTL_PATH="/usr/local/bin/rdui"
SERVICE_ENV="/etc/relaydock/service.env"
AGENT_ENV="/etc/relaydock/agent.env"
SERVICE_BIN="/opt/relaydock/bin/rd-server"
AGENT_BIN="/opt/relaydock-agent/bin/rd-agent"
SERVICE_BACKUP_DIR="/opt/relaydock/backups"
AGENT_BACKUP_DIR="/opt/relaydock-agent/backups"
CERT_DIR="/opt/relaydock/certs"

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用 root 执行（sudo rdui）" >&2
    exit 1
  fi
}

prompt() {
  _p="$1"
  _d="${2:-}"
  if [ -n "${_d}" ]; then
    _msg="${_p} [${_d}]: "
  else
    _msg="${_p}: "
  fi
  if [ -r /dev/tty ]; then
    printf "%s" "${_msg}" > /dev/tty
    IFS= read -r REPLY < /dev/tty || REPLY=""
  elif [ -t 0 ]; then
    printf "%s" "${_msg}"
    IFS= read -r REPLY || REPLY=""
  else
    REPLY=""
  fi
  if [ -z "${REPLY}" ]; then
    REPLY="${_d}"
  fi
}

can_prompt() {
  [ -r /dev/tty ] || [ -t 0 ]
}

unit_exists() {
  unit="$1"
  [ -f "/etc/systemd/system/${unit}.service" ] || systemctl list-unit-files "${unit}.service" >/dev/null 2>&1
}

service_unit() {
  printf 'rd-server\n'
}

agent_unit() {
  printf 'rd-agent\n'
}

have_service() {
  [ -f "${SERVICE_ENV}" ] || [ -x "${SERVICE_BIN}" ] || unit_exists rd-server
}

have_agent() {
  [ -f "${AGENT_ENV}" ] || [ -x "${AGENT_BIN}" ] || unit_exists rd-agent
}

env_value() {
  file="$1"
  key="$2"
  if [ -f "${file}" ]; then
    awk -F= -v key="${key}" '$1 == key { print substr($0, index($0, "=") + 1); exit }' "${file}"
  fi
}

set_env_value() {
  file="$1"
  key="$2"
  value="$3"
  if [ ! -f "${file}" ]; then
    echo "缺少 ${file}" >&2
    return 1
  fi
  if grep -q "^${key}=" "${file}"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "${file}"
  else
    printf '%s=%s\n' "${key}" "${value}" >> "${file}"
  fi
}

unit_state() {
  unit="$1"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-active "${unit}" 2>/dev/null || echo "inactive"
  else
    echo "no-systemd"
  fi
}

listen_port() {
  listen="$1"
  case "${listen}" in
    *:*) printf '%s\n' "${listen##*:}" ;;
    *) printf '%s\n' "${listen}" ;;
  esac
}

sqlite_site_value() {
  db_path="$1"
  field="$2"
  if [ ! -f "${db_path}" ]; then
    return 1
  fi
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "${db_path}" "SELECT ${field} FROM site_settings WHERE id = 1 LIMIT 1;" 2>/dev/null && return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 - "${db_path}" "${field}" <<'PY'
import sqlite3
import sys

db_path, field = sys.argv[1], sys.argv[2]
if field not in ("admin_path", "public_url"):
    raise SystemExit(1)
connection = sqlite3.connect(db_path)
try:
    row = connection.execute(
        f"SELECT {field} FROM site_settings WHERE id = 1 LIMIT 1"
    ).fetchone()
finally:
    connection.close()
print("" if not row or row[0] is None else row[0])
PY
    return 0
  fi
  return 1
}

mysql_site_value() {
  field="$1"
  host="$(env_value "${SERVICE_ENV}" RELAYDOCK_MYSQL_HOST)"
  port="$(env_value "${SERVICE_ENV}" RELAYDOCK_MYSQL_PORT)"
  user="$(env_value "${SERVICE_ENV}" RELAYDOCK_MYSQL_USER)"
  password="$(env_value "${SERVICE_ENV}" RELAYDOCK_MYSQL_PASSWORD)"
  database="$(env_value "${SERVICE_ENV}" RELAYDOCK_MYSQL_DATABASE)"
  host="${host:-127.0.0.1}"
  port="${port:-3306}"
  database="${database:-relaydock}"
  mysql_bin=""
  if command -v mysql >/dev/null 2>&1; then
    mysql_bin="mysql"
  elif command -v mariadb >/dev/null 2>&1; then
    mysql_bin="mariadb"
  elif [ -x /www/server/mysql/bin/mysql ]; then
    mysql_bin="/www/server/mysql/bin/mysql"
  elif [ -x /www/server/mysql/bin/mariadb ]; then
    mysql_bin="/www/server/mysql/bin/mariadb"
  else
    return 1
  fi
  MYSQL_PWD="${password}" "${mysql_bin}" -N -B -h "${host}" -P "${port}" -u "${user}" "${database}" \
    -e "SELECT ${field} FROM site_settings WHERE id = 1 LIMIT 1;" 2>/dev/null
}

site_setting() {
  field="$1"
  case "${field}" in
    admin_path|public_url) ;;
    *) return 1 ;;
  esac
  driver="$(env_value "${SERVICE_ENV}" RELAYDOCK_DB_DRIVER)"
  driver="${driver:-sqlite}"
  case "${driver}" in
    mysql|mariadb)
      mysql_site_value "${field}"
      ;;
    *)
      db_path="$(env_value "${SERVICE_ENV}" RELAYDOCK_DB_PATH)"
      if [ -z "${db_path}" ]; then
        data_dir="$(env_value "${SERVICE_ENV}" RELAYDOCK_DATA_DIR)"
        db_path="${data_dir:-/opt/relaydock/data}/relaydock.db"
      fi
      sqlite_site_value "${db_path}" "${field}"
      ;;
  esac
}

admin_login_url() {
  public_url="$(site_setting public_url 2>/dev/null || true)"
  if [ -z "${public_url}" ]; then
    public_url="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
  fi
  if [ -z "${public_url}" ]; then
    public_url="${RELAYDOCK_PANEL_URL:-}"
  fi
  admin_path="$(site_setting admin_path 2>/dev/null || true)"
  if [ -z "${admin_path}" ]; then
    admin_path="$(env_value "${SERVICE_ENV}" RELAYDOCK_ADMIN_PATH)"
  fi
  if [ -z "${admin_path}" ] && command -v journalctl >/dev/null 2>&1; then
    admin_url="$(journalctl -u rd-server --no-pager -o cat 2>/dev/null | awk '
      /management entry initialized/ {
        if (match($0, /"url":"[^"]+"/)) {
          url = substr($0, RSTART + 7, RLENGTH - 8)
        }
      }
      END { if (url != "") print url }
    ')"
    if [ -n "${admin_url}" ]; then
      printf '%s\n' "${admin_url}"
      return 0
    fi
  fi
  public_url="${public_url%/}"
  case "${admin_path}" in
    "") return 1 ;;
    /*) ;;
    *) admin_path="/${admin_path}" ;;
  esac
  if [ -z "${public_url}" ]; then
    printf '%s/\n' "${admin_path}"
  else
    printf '%s%s/\n' "${public_url}" "${admin_path}"
  fi
}

print_login_info() {
  if [ ! -f "${SERVICE_ENV}" ]; then
    echo "未找到面板配置: ${SERVICE_ENV}"
    return 1
  fi
  public_url="$(site_setting public_url 2>/dev/null || true)"
  if [ -z "${public_url}" ]; then
    public_url="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
  fi
  listen_val="$(env_value "${SERVICE_ENV}" RELAYDOCK_LISTEN)"
  username="$(env_value "${SERVICE_ENV}" RELAYDOCK_ADMIN_USERNAME)"
  password="$(env_value "${SERVICE_ENV}" RELAYDOCK_ADMIN_PASSWORD)"
  username="${username:-admin}"
  echo "管理端地址: $(admin_login_url 2>/dev/null || echo 未能读取，请确认 rd-server 已启动)"
  if [ -n "${public_url}" ]; then
    echo "用户中心: ${public_url%/}/portal/"
  fi
  echo "监听: ${listen_val:-未知}"
  echo "端口: $(listen_port "${listen_val:-}")"
  echo "用户名: ${username}"
  if [ -n "${password}" ]; then
    echo "密码: ${password}"
  else
    echo "密码: 配置文件中没有保存，请使用当前后台密码"
  fi
}

fetch_script() {
  name="$1"
  dest="$2"
  if curl -fsSL "${SCRIPT_BASE}/${name}" -o "${dest}"; then
    return 0
  fi
  case "${name}" in
    rdui.sh) alt="ctl.sh" ;;
    ctl.sh) alt="rdui.sh" ;;
    install.sh) alt="rdui.sh" ;;
    install-agent.sh) alt="agent.sh" ;;
    agent.sh) alt="install-agent.sh" ;;
    install-service.sh) alt="service.sh" ;;
    service.sh) alt="install-service.sh" ;;
    install-colocated.sh) alt="colocated.sh" ;;
    colocated.sh) alt="install-colocated.sh" ;;
    *) alt="" ;;
  esac
  if [ -n "${alt}" ] && curl -fsSL "${SCRIPT_BASE}/${alt}" -o "${dest}"; then
    return 0
  fi
  if [ "${SCRIPT_BASE}" != "${GITHUB_SCRIPT_BASE}" ]; then
    download "${GITHUB_SCRIPT_BASE}/${name}" "${dest}"
    return
  fi
  return 1
}

run_remote() {
  name="$1"
  shift
  tmp="$(mktemp)"
  if ! fetch_script "${name}" "${tmp}"; then
    echo "无法下载脚本: ${name}" >&2
    rm -f "${tmp}"
    exit 1
  fi
  sh "${tmp}" "$@"
  rm -f "${tmp}"
}

install_self() {
  need_root
  tmp="$(mktemp)"
  self_ok=0
  case "${0:-}" in
    *ctl.sh|*rdui.sh|*install.sh|*rdui|"${CTL_PATH}")
      if [ -f "$0" ] && grep -q 'RelayDock unified management' "$0" 2>/dev/null; then
        cp -f "$0" "${tmp}"
        self_ok=1
      fi
      ;;
  esac
  if [ "${self_ok}" != "1" ]; then
    fetch_script rdui.sh "${tmp}" || fetch_script ctl.sh "${tmp}"
  fi
  install -m 0755 "${tmp}" "${CTL_PATH}"
  rm -f "${tmp}"
  ln -sfn "${CTL_PATH}" /usr/bin/rdui
  rm -f /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock
  if [ -d /etc/profile.d ]; then
    cat > /etc/profile.d/rdui.sh <<'EOF'
# RelayDock management CLI
export PATH="/usr/local/bin:/usr/bin:${PATH}"
EOF
    chmod 0644 /etc/profile.d/rdui.sh
    rm -f /etc/profile.d/relaydock.sh
  fi
  hash -r 2>/dev/null || true
  if [ "${1:-0}" = "1" ]; then
    echo "已安装管理命令: ${CTL_PATH} 以及 /usr/bin/rdui"
    echo "之后执行: sudo rdui"
  fi
}

ensure_local_command() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用: curl -fsSL ${SCRIPT_BASE}/rdui.sh | sudo bash" >&2
    echo "安装后执行: sudo rdui" >&2
    return 0
  fi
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
    enable) systemctl enable "${unit}" ;;
    disable) systemctl disable "${unit}" ;;
    status) systemctl --no-pager --full status "${unit}" || true ;;
    *)
      echo "unknown action ${action}" >&2
      return 1
      ;;
  esac
}

print_header() {
  panel_url="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
  echo "======== RDUI ========"
  if [ -n "${panel_url}" ]; then
    echo "面板: ${panel_url}"
  elif [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
    echo "面板: ${RELAYDOCK_PANEL_URL}"
  fi
  if have_service; then
    echo "rd-server: $(unit_state "$(service_unit)")"
  else
    echo "rd-server: 未安装"
  fi
  if have_agent; then
    echo "rd-agent: $(unit_state "$(agent_unit)")"
  else
    echo "rd-agent: 未安装"
  fi
  echo "======================"
}

cmd_status() {
  print_header
  echo
  if have_service; then
    echo "[rd-server]"
    systemctl --no-pager -l status "$(service_unit)" 2>/dev/null | sed -n '1,12p' || true
  else
    echo "[rd-server] 未安装"
  fi
  echo
  if have_agent; then
    echo "[rd-agent]"
    systemctl --no-pager -l status "$(agent_unit)" 2>/dev/null | sed -n '1,12p' || true
  else
    echo "[rd-agent] 未安装"
  fi
}

cmd_info() {
  if have_service; then
    print_login_info
  else
    echo "rd-server: 未安装"
  fi
  if [ -f "${AGENT_ENV}" ]; then
    echo "Agent 面板: $(env_value "${AGENT_ENV}" RELAYDOCK_AGENT_SERVER)"
    echo "节点 ID: $(env_value "${AGENT_ENV}" RELAYDOCK_AGENT_NODE_ID)"
  fi
}

cmd_check() {
  print_header
  echo
  fail=0
  if have_service; then
    if [ "$(unit_state "$(service_unit)")" = "active" ]; then
      echo "[OK] rd-server 运行中"
    else
      echo "[!!] rd-server 未运行"
      fail=1
    fi
    listen_val="$(env_value "${SERVICE_ENV}" RELAYDOCK_LISTEN)"
    health_host="$(printf '%s' "${listen_val:-127.0.0.1:8080}" | sed 's/0\.0\.0\.0/127.0.0.1/;s/\[::\]/127.0.0.1/')"
    if command -v curl >/dev/null 2>&1 && curl -fsS "http://${health_host}/api/health" >/dev/null; then
      echo "[OK] 面板健康检查通过"
    else
      echo "[!!] 面板健康检查失败: http://${health_host}/api/health"
      fail=1
    fi
  fi
  if have_agent; then
    if [ "$(unit_state "$(agent_unit)")" = "active" ]; then
      echo "[OK] rd-agent 运行中"
    else
      echo "[!!] rd-agent 未运行"
      fail=1
    fi
    agent_server="$(env_value "${AGENT_ENV}" RELAYDOCK_AGENT_SERVER)"
    if [ -n "${agent_server}" ] && command -v curl >/dev/null 2>&1; then
      if curl -fsS "${agent_server%/}/api/health" >/dev/null; then
        echo "[OK] rd-agent 可访问面板 ${agent_server}"
      else
        echo "[!!] rd-agent 无法访问面板 ${agent_server}"
        fail=1
      fi
    fi
  fi
  if [ ! -x "${CTL_PATH}" ]; then
    echo "[!!] 未安装管理命令 ${CTL_PATH}"
    fail=1
  else
    echo "[OK] 管理命令已安装"
  fi
  if [ "${fail}" -ne 0 ]; then
    return 1
  fi
  echo "检查完成。"
}

cmd_backup() {
  need_root
  stamp="$(date +%Y%m%d-%H%M%S)"
  made=0
  if [ -f "${SERVICE_ENV}" ]; then
    dest="${SERVICE_BACKUP_DIR}/manual-${stamp}"
    mkdir -p "${dest}"
    cp -a "${SERVICE_ENV}" "${dest}/service.env"
    db_path="$(env_value "${SERVICE_ENV}" RELAYDOCK_DB_PATH)"
    if [ -z "${db_path}" ]; then
      db_path="/opt/relaydock/data/relaydock.db"
    fi
    if [ -f "${db_path}" ]; then
      cp -a "${db_path}" "${dest}/relaydock.db"
    fi
    if [ -x "${SERVICE_BIN}" ]; then
      cp -a "${SERVICE_BIN}" "${dest}/rd-server"
    fi
    echo "rd-server 备份: ${dest}"
    made=1
  fi
  if [ -f "${AGENT_ENV}" ]; then
    dest="${AGENT_BACKUP_DIR}/manual-${stamp}"
    mkdir -p "${dest}"
    cp -a "${AGENT_ENV}" "${dest}/agent.env"
    if [ -x "${AGENT_BIN}" ]; then
      cp -a "${AGENT_BIN}" "${dest}/rd-agent"
    fi
    echo "rd-agent 备份: ${dest}"
    made=1
  fi
  if [ "${made}" -eq 0 ]; then
    echo "没有可备份的配置。" >&2
    return 1
  fi
}

resolve_target() {
  target="${1:-}"
  if [ -n "${target}" ]; then
    printf '%s\n' "${target}"
    return 0
  fi
  if have_service && have_agent; then
    printf 'all\n'
  elif have_agent; then
    printf 'agent\n'
  else
    printf 'server\n'
  fi
}

cmd_start() {
  need_root
  target="$(resolve_target "${1:-}")"
  case "${target}" in
    server|panel|service) unit_action start "$(service_unit)" ;;
    agent) unit_action start "$(agent_unit)" ;;
    all|"")
      have_service && unit_action start "$(service_unit)" || true
      have_agent && unit_action start "$(agent_unit)" || true
      ;;
    *) echo "用法: rdui start [server|agent|all]" >&2; exit 1 ;;
  esac
  cmd_status
}

cmd_stop() {
  need_root
  target="$(resolve_target "${1:-}")"
  case "${target}" in
    server|panel|service) unit_action stop "$(service_unit)" ;;
    agent) unit_action stop "$(agent_unit)" ;;
    all|"")
      have_agent && unit_action stop "$(agent_unit)" || true
      have_service && unit_action stop "$(service_unit)" || true
      ;;
    *) echo "用法: rdui stop [server|agent|all]" >&2; exit 1 ;;
  esac
}

cmd_restart() {
  need_root
  target="$(resolve_target "${1:-}")"
  case "${target}" in
    server|panel|service) unit_action restart "$(service_unit)" ;;
    agent) unit_action restart "$(agent_unit)" ;;
    all|"")
      have_service && unit_action restart "$(service_unit)" || true
      have_agent && unit_action restart "$(agent_unit)" || true
      ;;
    *) echo "用法: rdui restart [server|agent|all]" >&2; exit 1 ;;
  esac
  cmd_status
}

cmd_autostart() {
  need_root
  mode="${1:-}"
  target="$(resolve_target "${2:-}")"
  if [ -z "${mode}" ]; then
    prompt "1) 开启开机自启  2) 关闭开机自启" "1"
    case "${REPLY}" in
      2) mode="disable" ;;
      *) mode="enable" ;;
    esac
  fi
  case "${mode}" in
    enable|on|1) action="enable" ;;
    disable|off|0) action="disable" ;;
    *) echo "用法: rdui autostart [enable|disable] [server|agent|all]" >&2; exit 1 ;;
  esac
  case "${target}" in
    server|panel|service) unit_action "${action}" "$(service_unit)" ;;
    agent) unit_action "${action}" "$(agent_unit)" ;;
    all|"")
      have_service && unit_action "${action}" "$(service_unit)" || true
      have_agent && unit_action "${action}" "$(agent_unit)" || true
      ;;
    *) echo "用法: rdui autostart [enable|disable] [server|agent|all]" >&2; exit 1 ;;
  esac
  echo "开机自启已${action}。"
}

cmd_log() {
  target=""
  follow=0
  lines="80"
  for arg in "$@"; do
    case "${arg}" in
      -f|--follow|follow) follow=1 ;;
      server|panel|service|agent|all) target="${arg}" ;;
      *)
        case "${arg}" in
          ''|*[!0-9]*) echo "用法: rdui log [server|agent|all] [-f] [行数]" >&2; exit 1 ;;
          *) lines="${arg}" ;;
        esac
        ;;
    esac
  done
  if [ -z "${target}" ]; then
    target="$(resolve_target "")"
  fi
  follow_flag=""
  if [ "${follow}" = "1" ]; then
    follow_flag="-f"
  fi
  case "${target}" in
    server|panel|service) journalctl -u "$(service_unit)" -n "${lines}" --no-pager -e ${follow_flag} ;;
    agent) journalctl -u "$(agent_unit)" -n "${lines}" --no-pager -e ${follow_flag} ;;
    all)
      if [ "${follow}" = "1" ]; then
        journalctl -u "$(service_unit)" -u "$(agent_unit)" -n "${lines}" --no-pager -e -f
      else
        echo "---- rd-server ----"
        journalctl -u "$(service_unit)" -n "${lines}" --no-pager -e || true
        echo "---- rd-agent ----"
        journalctl -u "$(agent_unit)" -n "${lines}" --no-pager -e || true
      fi
      ;;
    *) echo "用法: rdui log [server|agent|all] [-f] [行数]" >&2; exit 1 ;;
  esac
}

cmd_update() {
  need_root
  target="$(resolve_target "${1:-}")"
  if ! have_service && ! have_agent; then
    echo "未检测到已安装组件，请先安装。" >&2
    exit 1
  fi
  cmd_backup || true
  case "${target}" in
    server|panel|service) run_remote update-service.sh ;;
    agent) run_remote update-agent.sh ;;
    all|colocated) run_remote update-colocated.sh ;;
    *) echo "用法: rdui update [server|agent|all]" >&2; exit 1 ;;
  esac
  install_self
}

cmd_update_menu() {
  need_root
  install_self
  echo "管理脚本已更新。"
}

cmd_uninstall() {
  need_root
  target="${1:-}"
  mode="${2:-}"
  case "${mode}" in
    full|purge|complete|--purge|--full) mode="full"; export RELAYDOCK_PURGE=1 ;;
    partial|keep|--partial|--keep|"") mode="partial"; export RELAYDOCK_PURGE="${RELAYDOCK_PURGE:-0}" ;;
    *) echo "用法: rdui uninstall [server|agent|all] [partial|full]" >&2; exit 1 ;;
  esac
  if [ "${RELAYDOCK_PURGE:-0}" = "1" ]; then
    mode="full"
  fi
  if [ -z "${target}" ]; then
    target="$(resolve_target "")"
  fi
  case "${target}" in
    server|panel|service) run_remote uninstall-service.sh "${mode}" ;;
    agent) run_remote uninstall-agent.sh "${mode}" ;;
    all|colocated) run_remote uninstall-colocated.sh "${mode}" ;;
    *) echo "用法: rdui uninstall [server|agent|all] [partial|full]" >&2; exit 1 ;;
  esac
  if [ "${mode}" != "full" ]; then
    echo "部分卸载已保留配置、数据和 rdui。"
    return 0
  fi
  if [ "${target}" = "all" ] || [ "${target}" = "colocated" ]; then
    rm -f "${CTL_PATH}" /usr/bin/rdui /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock /usr/local/bin/rd-s /usr/bin/rd-s /usr/local/bin/rd-a /usr/bin/rd-a /etc/profile.d/rdui.sh /etc/profile.d/relaydock.sh
  elif [ "${target}" = "server" ] || [ "${target}" = "panel" ] || [ "${target}" = "service" ]; then
    rm -f /usr/local/bin/rd-s /usr/bin/rd-s
    have_agent || rm -f "${CTL_PATH}" /usr/bin/rdui /etc/profile.d/rdui.sh
  elif [ "${target}" = "agent" ]; then
    rm -f /usr/local/bin/rd-a /usr/bin/rd-a
    have_service || rm -f "${CTL_PATH}" /usr/bin/rdui /etc/profile.d/rdui.sh
  fi
}

cmd_install_server() {
  need_root
  if [ "$#" -ge 1 ]; then
    run_remote install-service.sh "$@"
  else
    run_remote install-service.sh
  fi
  install_self
}

cmd_install_agent() {
  need_root
  server=""
  node=""
  token=""
  if [ "$#" -ge 3 ]; then
    server="${1}"
    node="${2}"
    token="${3}"
  elif [ "$#" -ge 2 ]; then
    node="${1}"
    token="${2}"
    server="${RELAYDOCK_PANEL_URL:-}"
    if [ -z "${server}" ]; then
      server="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
    fi
  fi
  if [ -z "${node}" ] || [ -z "${token}" ]; then
    default_server="${RELAYDOCK_PANEL_URL:-}"
    if [ -z "${default_server}" ]; then
      default_server="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
    fi
    if have_service; then
      prompt "面板地址 (同机填 local)" "${default_server:-local}"
    else
      prompt "面板地址" "${default_server}"
    fi
    server="${REPLY}"
    prompt "节点 ID" ""
    node="${REPLY}"
    prompt "节点令牌" ""
    token="${REPLY}"
  elif [ -z "${server}" ]; then
    prompt "面板地址 (同机填 local)" "local"
    server="${REPLY}"
  fi
  if [ -z "${node}" ] || [ -z "${token}" ]; then
    echo "节点 ID 和令牌不能为空。" >&2
    return 1
  fi
  run_remote install-agent.sh "${server}" "${node}" "${token}"
  install_self
}

panel_domain() {
  url="$(env_value "${SERVICE_ENV}" RELAYDOCK_PUBLIC_URL)"
  if [ -z "${url}" ]; then
    url="${RELAYDOCK_PANEL_URL:-}"
  fi
  printf '%s' "${url}" | sed -e 's|^https\?://||' -e 's|/.*||' -e 's|:.*||'
}

find_cert_file() {
  domain="$1"
  for candidate in \
    "${CERT_DIR}/${domain}/fullchain.pem" \
    "/www/server/panel/vhost/cert/${domain}/fullchain.pem" \
    "/etc/letsencrypt/live/${domain}/fullchain.pem" \
    "/root/.acme.sh/${domain}_ecc/fullchain.cer" \
    "/root/.acme.sh/${domain}/fullchain.cer" \
    "/opt/relaydock/data/acme/${domain}"
  do
    if [ -f "${candidate}" ]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done
  return 1
}

show_cert_file() {
  file="$1"
  echo "证书: ${file}"
  if command -v openssl >/dev/null 2>&1; then
    openssl x509 -in "${file}" -noout -subject -issuer -dates 2>/dev/null || echo "无法解析该证书文件"
  fi
}

reload_https_frontend() {
  if command -v nginx >/dev/null 2>&1; then
    nginx -t >/dev/null 2>&1 && nginx -s reload >/dev/null 2>&1 || true
  fi
  if [ -x /etc/init.d/nginx ]; then
    /etc/init.d/nginx reload >/dev/null 2>&1 || true
  fi
  if have_service && [ "$(env_value "${SERVICE_ENV}" RELAYDOCK_ACME_ENABLED)" = "true" ]; then
    unit_action restart "$(service_unit)" || true
  fi
}

port80_in_use() {
  if command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null | grep -q ':80 '
    return
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null | grep -q ':80 '
    return
  fi
  return 1
}

nginx_running() {
  if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
    return 0
  fi
  if [ -x /etc/init.d/nginx ]; then
    return 0
  fi
  return 1
}

cmd_cert_status() {
  domain="$(panel_domain)"
  echo "======== 证书状态 ========"
  if [ -z "${domain}" ]; then
    echo "未找到面板域名。请先安装 rd-server，或设置 RELAYDOCK_PUBLIC_URL。"
  else
    echo "域名: ${domain}"
    if cert_file="$(find_cert_file "${domain}")"; then
      show_cert_file "${cert_file}"
    else
      echo "未在常见路径找到证书文件。"
    fi
    if command -v openssl >/dev/null 2>&1; then
      echo
      echo "在线证书:"
      echo | openssl s_client -servername "${domain}" -connect "${domain}:443" 2>/dev/null | openssl x509 -noout -subject -issuer -dates 2>/dev/null || echo "无法读取 ${domain}:443 的证书"
    fi
  fi
  echo
  if [ -x /root/.acme.sh/acme.sh ]; then
    echo "续订工具: acme.sh"
  elif command -v certbot >/dev/null 2>&1; then
    echo "续订工具: certbot"
  elif [ -x /etc/init.d/bt ] || [ -x /usr/bin/bt ]; then
    echo "续订工具: 宝塔面板"
  else
    echo "续订工具: 未检测到 acme.sh / certbot"
  fi
}

install_issued_cert() {
  domain="$1"
  dest="${CERT_DIR}/${domain}"
  mkdir -p "${dest}"
  if [ -x /root/.acme.sh/acme.sh ]; then
    /root/.acme.sh/acme.sh --install-cert -d "${domain}" \
      --key-file "${dest}/privkey.pem" \
      --fullchain-file "${dest}/fullchain.pem" \
      --reloadcmd "nginx -s reload >/dev/null 2>&1 || true"
  fi
  if [ -d /www/server/panel/vhost/cert ]; then
    mkdir -p "/www/server/panel/vhost/cert/${domain}"
    if [ -f "${dest}/fullchain.pem" ]; then
      cp -a "${dest}/fullchain.pem" "/www/server/panel/vhost/cert/${domain}/fullchain.pem"
      cp -a "${dest}/privkey.pem" "/www/server/panel/vhost/cert/${domain}/privkey.pem"
      echo "已写入宝塔证书目录: /www/server/panel/vhost/cert/${domain}"
    fi
  fi
  echo "证书文件: ${dest}/fullchain.pem"
  echo "私钥文件: ${dest}/privkey.pem"
}

cmd_cert_issue() {
  need_root
  domain="${1:-}"
  if [ -z "${domain}" ]; then
    domain="$(panel_domain)"
  fi
  prompt "证书域名" "${domain}"
  domain="${REPLY}"
  if [ -z "${domain}" ]; then
    echo "域名不能为空。" >&2
    return 1
  fi
  cmd_cert_install_acme
  echo "==> 申请 ${domain} 的证书"
  if nginx_running; then
    /root/.acme.sh/acme.sh --issue -d "${domain}" --nginx --force
  elif port80_in_use; then
    echo "80 端口已被占用，且未检测到可用 Nginx。请先释放 80，或在宝塔里申请 SSL。" >&2
    return 1
  else
    /root/.acme.sh/acme.sh --issue -d "${domain}" --standalone --force
  fi
  install_issued_cert "${domain}"
  reload_https_frontend
  echo "证书申请完成。若面板走 Nginx/宝塔反代，请确认站点已启用 HTTPS。"
  cmd_cert_status
}

cmd_cert_renew() {
  need_root
  domain="$(panel_domain)"
  renewed=0
  if [ -x /root/.acme.sh/acme.sh ]; then
    echo "==> 使用 acme.sh 续订"
    if [ -n "${domain}" ]; then
      /root/.acme.sh/acme.sh --renew -d "${domain}" --force || /root/.acme.sh/acme.sh --renew-all --force
      install_issued_cert "${domain}" || true
    else
      /root/.acme.sh/acme.sh --renew-all --force
    fi
    renewed=1
  elif command -v certbot >/dev/null 2>&1; then
    echo "==> 使用 certbot 续订"
    certbot renew
    renewed=1
  elif [ -x /etc/init.d/bt ]; then
    echo "==> 尝试通过宝塔续订"
    if command -v btpython >/dev/null 2>&1; then
      btpython /www/server/panel/script/upgrade_panel.py >/dev/null 2>&1 || true
    fi
    echo "请在宝塔面板确认 SSL 自动续期已开启。如已配置计划任务，系统会按宝塔流程续订。"
    renewed=1
  fi
  if [ "${renewed}" != "1" ]; then
    echo "未找到可用的证书续订工具。" >&2
    echo "可先安装 acme.sh: curl https://get.acme.sh | sh" >&2
    echo "或使用: sudo rdui cert install-acme" >&2
    return 1
  fi
  reload_https_frontend
  echo "证书续订流程已执行。"
  cmd_cert_status
}

cmd_cert_install_acme() {
  need_root
  if [ -x /root/.acme.sh/acme.sh ]; then
    echo "acme.sh 已安装。"
    return 0
  fi
  echo "==> 安装 acme.sh"
  curl -fsSL https://get.acme.sh | sh
  echo "安装完成。之后可用: sudo rdui cert renew"
}

cmd_cert_enable_panel_acme() {
  need_root
  if [ ! -f "${SERVICE_ENV}" ]; then
    echo "请先安装 rd-server。" >&2
    return 1
  fi
  domain="$(panel_domain)"
  prompt "ACME 邮箱" "ops@${domain:-example.com}"
  email="${REPLY}"
  prompt "ACME 域名" "${domain}"
  domain="${REPLY}"
  if [ -z "${email}" ] || [ -z "${domain}" ]; then
    echo "邮箱和域名不能为空。" >&2
    return 1
  fi
  echo "面板内置 ACME 需要直接监听 443，且 80 端口用于校验。若前面有 Nginx/宝塔，请继续用反代证书。"
  prompt "确认启用面板内置 ACME？(y/N)" "N"
  case "${REPLY}" in
    y|Y|yes|YES) ;;
    *) echo "已取消"; return 0 ;;
  esac
  set_env_value "${SERVICE_ENV}" RELAYDOCK_ACME_ENABLED true
  set_env_value "${SERVICE_ENV}" RELAYDOCK_ACME_EMAIL "${email}"
  set_env_value "${SERVICE_ENV}" RELAYDOCK_ACME_DOMAINS "${domain}"
  set_env_value "${SERVICE_ENV}" RELAYDOCK_LISTEN ":443"
  unit_action restart "$(service_unit)"
  echo "已启用面板 ACME。请放行 80/443，并用 https://${domain} 访问。"
}

cmd_cert_menu() {
  while true; do
    echo
    echo "======== 证书管理 ========"
    echo "1. 查看证书状态"
    echo "2. 申请域名证书"
    echo "3. 强制续订"
    echo "4. 安装 acme.sh"
    echo "5. 启用面板内置 ACME"
    echo "0. 返回"
    prompt "请选择" "0"
    case "${REPLY}" in
      1) cmd_cert_status ;;
      2) cmd_cert_issue || true ;;
      3) cmd_cert_renew || true ;;
      4) cmd_cert_install_acme ;;
      5) cmd_cert_enable_panel_acme || true ;;
      0|q|Q) return 0 ;;
      *) echo "无效选项" ;;
    esac
  done
}

cmd_cert() {
  action="${1:-}"
  if [ "$#" -gt 0 ]; then
    shift
  fi
  case "${action}" in
    "")
      if can_prompt; then
        cmd_cert_menu
      else
        cmd_cert_status
      fi
      ;;
    status) cmd_cert_status ;;
    issue|get) cmd_cert_issue "$@" ;;
    renew|reload) cmd_cert_renew ;;
    install-acme|install) cmd_cert_install_acme ;;
    enable-acme|panel-acme) cmd_cert_enable_panel_acme ;;
    menu) cmd_cert_menu ;;
    *)
      echo "用法: rdui cert [status|issue|renew|install-acme|enable-acme]" >&2
      exit 1
      ;;
  esac
}

first_run_install() {
  if have_service || have_agent; then
    return 0
  fi
  if ! can_prompt; then
    echo "尚未安装。请执行: sudo rdui install-server  或  sudo rdui install-agent" >&2
    return 0
  fi
  echo
  echo "尚未检测到 rd-server / rd-agent。"
  echo "1. 安装 rd-server 面板"
  echo "2. 安装 rd-agent 节点"
  echo "0. 仅安装管理命令，稍后在菜单中选择"
  prompt "请选择" "1"
  case "${REPLY}" in
    1) cmd_install_server ;;
    2) cmd_install_agent ;;
    *) echo "已安装管理命令。之后执行: sudo rdui" ;;
  esac
}

show_menu() {
  if ! can_prompt; then
    usage
    return 0
  fi
  while true; do
    echo
    print_header
    echo "1. 安装 rd-server"
    echo "2. 安装 rd-agent"
    echo "3. 更新程序"
    echo "4. 更新管理脚本"
    echo "5. 卸载"
    echo "6. 启动"
    echo "7. 停止"
    echo "8. 重启"
    echo "9. 状态"
    echo "10. 日志"
    echo "11. 查看设置"
    echo "12. 检查"
    echo "13. 备份"
    echo "14. 证书管理"
    echo "15. 开机自启"
    echo "0. 退出"
    echo "================================"
    prompt "请选择 [0-15]" ""
    choice="${REPLY}"
    case "${choice}" in
      1) cmd_install_server ;;
      2) cmd_install_agent ;;
      3)
        prompt "更新范围 server/agent/all" "all"
        cmd_update "${REPLY}"
        ;;
      4) cmd_update_menu ;;
      5)
        prompt "卸载范围 server/agent/all" "all"
        t="${REPLY}"
        prompt "1) 部分卸载保留配置  2) 完全卸载（只删除本程序安装目录）" "1"
        case "${REPLY}" in
          2|full|purge|FULL|PURGE) cmd_uninstall "${t}" full ;;
          *) cmd_uninstall "${t}" partial ;;
        esac
        ;;
      6)
        prompt "启动范围 server/agent/all" "all"
        cmd_start "${REPLY}"
        ;;
      7)
        prompt "停止范围 server/agent/all" "all"
        cmd_stop "${REPLY}"
        ;;
      8)
        prompt "重启范围 server/agent/all" "all"
        cmd_restart "${REPLY}"
        ;;
      9) cmd_status ;;
      10)
        prompt "日志范围 server/agent/all" "all"
        t="${REPLY}"
        prompt "是否跟踪日志? y/N" "N"
        case "${REPLY}" in
          y|Y|yes|YES) cmd_log "${t}" -f ;;
          *) cmd_log "${t}" ;;
        esac
        ;;
      11) cmd_info ;;
      12) cmd_check || true ;;
      13) cmd_backup ;;
      14) cmd_cert_menu ;;
      15) cmd_autostart ;;
      0|q|Q) exit 0 ;;
      *) echo "无效选项" ;;
    esac
  done
}

usage() {
  cat <<'EOF'
用法:
  rdui                         打开菜单
  rdui install-server [URL] [密码]
  rdui install-agent [面板地址|local] [节点ID] [令牌]
  rdui install-agent [节点ID] [令牌]
  rdui update [server|agent|all]
  rdui update-menu
  rdui start|stop|restart [server|agent|all]
  rdui autostart [enable|disable] [server|agent|all]
  rdui status
  rdui info
  rdui check
  rdui backup
  rdui log [server|agent|all] [-f] [行数]
  rdui cert [status|issue|renew|install-acme|enable-acme]
  rdui uninstall [server|agent|all] [partial|full]
  rdui install-ctl             仅安装本管理命令到 /usr/local/bin/rdui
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
      first_run_install
      show_menu
      ;;
    install-server|install-panel|server|panel) cmd_install_server "$@" ;;
    install-agent|agent) cmd_install_agent "$@" ;;
    update) cmd_update "$@" ;;
    update-menu) cmd_update_menu ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    restart) cmd_restart "$@" ;;
    autostart|enable|disable)
      if [ "${cmd}" = "enable" ] || [ "${cmd}" = "disable" ]; then
        cmd_autostart "${cmd}" "$@"
      else
        cmd_autostart "$@"
      fi
      ;;
    status) cmd_status ;;
    info|version|settings) cmd_info ;;
    check) cmd_check ;;
    backup) cmd_backup ;;
    cert|certificate|ssl) cmd_cert "$@" ;;
    log|logs) cmd_log "$@" ;;
    uninstall|remove) cmd_uninstall "$@" ;;
    install-ctl|self-install) install_self 1 ;;
    help|-h|--help) usage ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
