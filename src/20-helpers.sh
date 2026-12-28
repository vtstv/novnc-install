# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: This script must be run as root or with sudo privileges." >&2
    exit 1
  fi
}

has_systemd() {
  [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1
}

resolve_init_mode() {
  case "$INIT_MODE" in
    auto)
      if has_systemd; then
        echo "systemd"
      else
        echo "supervisor"
      fi
      ;;
    systemd|supervisor|manual)
      echo "$INIT_MODE"
      ;;
    *)
      echo "Error: Invalid INIT_MODE '$INIT_MODE' (expected: auto, systemd, supervisor, manual)." >&2
      return 1
      ;;
  esac
}

get_os_name() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    echo "${PRETTY_NAME:-Unknown Linux}"
  else
    echo "Unknown Linux"
  fi
}

get_os_id() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    echo "${ID:-debian}"
  else
    echo "debian"
  fi
}

get_user_home() {
  getent passwd "$1" | cut -d: -f6
}

run_as_user() {
  local user="$1"
  shift
  local user_home
  user_home="$(get_user_home "$user")"
  if command -v runuser >/dev/null 2>&1; then
    runuser -u "$user" -- env HOME="$user_home" USER="$user" LOGNAME="$user" "$@"
  else
    su -s /bin/bash "$user" -c 'HOME="$1" USER="$2" LOGNAME="$2"; shift 2; exec "$@"' _ "$user_home" "$user" "$@"
  fi
}

apt_update_once() {
  if [[ "$APT_UPDATED" == "true" ]]; then
    return 0
  fi
  export DEBIAN_FRONTEND=noninteractive
  apt-get update || return 1
  APT_UPDATED="true"
}

apt_install() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get install -y --no-install-recommends "$@"
}

generate_random_password() {
  local len="${1:-8}"
  if command -v openssl >/dev/null 2>&1; then
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$len"
  else
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$len"
  fi
  echo ""
}

is_valid_username() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

is_valid_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

normalize_display() {
  local d="${1#:}"
  if [[ "$d" =~ ^[0-9]+$ ]] && (( 10#$d >= 1 && 10#$d <= 99 )); then
    echo ":$((10#$d))"
    return 0
  fi
  return 1
}

is_valid_geometry() {
  [[ "$1" =~ ^[0-9]{3,4}x[0-9]{3,4}$ ]]
}

is_valid_depth() {
  [[ "$1" == "16" || "$1" == "24" || "$1" == "32" ]]
}

is_valid_fps() {
  [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 60 ))
}

is_valid_desktop() {
  [[ "$1" =~ ^(xfce4|mate|lxqt|openbox)$ ]]
}

is_valid_browser() {
  [[ "$1" =~ ^(none|firefox|chromium)$ ]]
}

is_valid_domain() {
  [[ -n "$1" && "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

is_valid_ip_or_cidr() {
  local entry="$1"
  # IPv4 or IPv4/CIDR
  if [[ "$entry" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/([0-9]|[1-2][0-9]|3[0-2]))?$ ]]; then
    return 0
  fi
  # Basic IPv6 or IPv6/CIDR check
  if [[ "$entry" =~ ^[0-9a-fA-F:]+(/([0-9]|[1-9][0-9]|1[0-1][0-9]|12[0-8]))?$ ]]; then
    return 0
  fi
  return 1
}

is_valid_keyboard_layouts() {
  [[ "$1" =~ ^[a-z]{2,3}(,[a-z]{2,3})*$ ]]
}

validate_common_settings() {
  local err=0
  if ! is_valid_username "$VNC_USER"; then
    echo "Error: Invalid VNC_USER '$VNC_USER'." >&2
    err=1
  fi
  if ! VNC_DISPLAY="$(normalize_display "$VNC_DISPLAY")"; then
    echo "Error: Invalid VNC_DISPLAY (expected :1..:99)." >&2
    err=1
  fi
  if [[ -z "$VNC_PORT" ]]; then
    VNC_PORT=$((5900 + ${VNC_DISPLAY#:}))
  elif ! is_valid_port "$VNC_PORT"; then
    echo "Error: Invalid VNC_PORT '$VNC_PORT'." >&2
    err=1
  fi
  if ! is_valid_port "$NOVNC_PORT"; then
    echo "Error: Invalid NOVNC_PORT '$NOVNC_PORT'." >&2
    err=1
  fi
  if ! is_valid_geometry "$VNC_GEOMETRY"; then
    echo "Error: Invalid VNC_GEOMETRY '$VNC_GEOMETRY' (expected WxH)." >&2
    err=1
  fi
  if ! is_valid_depth "$VNC_DEPTH"; then
    echo "Error: Invalid VNC_DEPTH '$VNC_DEPTH' (expected 16, 24, or 32)." >&2
    err=1
  fi
  if ! is_valid_fps "$VNC_FPS"; then
    echo "Error: Invalid VNC_FPS '$VNC_FPS' (expected 1..60)." >&2
    err=1
  fi
  if ! is_valid_desktop "$DESKTOP_ENV"; then
    echo "Error: Invalid DESKTOP_ENV '$DESKTOP_ENV' (expected xfce4, mate, lxqt, openbox)." >&2
    err=1
  fi
  if ! is_valid_browser "$INSTALL_BROWSER"; then
    echo "Error: Invalid INSTALL_BROWSER '$INSTALL_BROWSER' (expected none, firefox, chromium)." >&2
    err=1
  fi
  if [[ -n "$TIMEZONE" ]]; then
    if [[ ! "$TIMEZONE" =~ ^[A-Za-z0-9_+./-]+$ ]]; then
      echo "Error: Invalid TIMEZONE format '$TIMEZONE'." >&2
      err=1
    elif [[ -f /usr/share/zoneinfo/UTC && ! -f "/usr/share/zoneinfo/$TIMEZONE" ]]; then
      echo "Error: Unknown TIMEZONE '$TIMEZONE' (not found in /usr/share/zoneinfo)." >&2
      err=1
    fi
  fi
  if [[ -n "$KEYBOARD_LAYOUTS" ]] && ! is_valid_keyboard_layouts "$KEYBOARD_LAYOUTS"; then
    echo "Error: Invalid KEYBOARD_LAYOUTS '$KEYBOARD_LAYOUTS' (example: us or us,ru)." >&2
    err=1
  fi
  if [[ -n "$PROXY_DOMAIN" ]] && ! is_valid_domain "$PROXY_DOMAIN"; then
    echo "Error: Invalid PROXY_DOMAIN '$PROXY_DOMAIN'." >&2
    err=1
  fi
  if [[ -n "$CADDY_ALLOW_IPS" ]]; then
    local item
    IFS=',' read -ra _ips <<< "$CADDY_ALLOW_IPS"
    for item in "${_ips[@]}"; do
      item="${item#"${item%%[![:space:]]*}"}"
      item="${item%"${item##*[![:space:]]}"}"
      if [[ -n "$item" ]] && ! is_valid_ip_or_cidr "$item"; then
        echo "Error: Invalid IP/CIDR entry '$item' in CADDY_ALLOW_IPS." >&2
        err=1
      fi
    done
  fi
  if [[ -n "$VNC_PASSWORD_FILE" ]]; then
    if [[ ! -r "$VNC_PASSWORD_FILE" ]]; then
      echo "Error: VNC_PASSWORD_FILE not readable: $VNC_PASSWORD_FILE" >&2
      err=1
    else
      VNC_PASSWORD="$(head -n 1 "$VNC_PASSWORD_FILE" | tr -d '\r\n')"
    fi
  fi
  if [[ ! "$TUNNEL_MODE" =~ ^(none|ssh|tailscale|cloudflared)$ ]]; then
    echo "Error: Invalid TUNNEL_MODE '$TUNNEL_MODE' (expected: none, ssh, tailscale, cloudflared)." >&2
    err=1
  fi
  if [[ ! "$OUTPUT_FORMAT" =~ ^(text|json)$ ]]; then
    echo "Error: Invalid OUTPUT_FORMAT '$OUTPUT_FORMAT' (expected: text, json)." >&2
    err=1
  fi
  if [[ "$TUNNEL_MODE" != "none" && "$BIND_EXPLICIT" != "true" ]]; then
    NOVNC_BIND="127.0.0.1"
    VNC_LOCALHOST="true"
  fi
  if is_truthy "$ENABLE_CADDY" && [[ "$BIND_EXPLICIT" != "true" ]]; then
    NOVNC_BIND="127.0.0.1"
  fi
  if [[ -n "$VNC_PASSWORD" ]] && (( ${#VNC_PASSWORD} < 6 )); then
    echo "Error: VNC_PASSWORD must be at least 6 characters." >&2
    err=1
  fi
  return "$err"
}

get_existing_novnc_listen() {
  local exec_line=""
  if has_systemd; then
    exec_line="$(systemctl show -p ExecStart --value novnc.service 2>/dev/null || true)"
  fi
  if [[ -z "$exec_line" && -f /etc/systemd/system/novnc.service ]]; then
    exec_line="$(grep -E '^ExecStart=' /etc/systemd/system/novnc.service | head -n 1 || true)"
  fi
  if [[ -z "$exec_line" && -f "$SUPERVISOR_CONF" ]]; then
    exec_line="$(grep -E '^command=.*novnc_proxy' "$SUPERVISOR_CONF" | head -n 1 || true)"
  fi
  if [[ "$exec_line" =~ --listen[[:space:]]+([^[:space:]\;]+) ]]; then
    echo "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

get_existing_novnc_port() {
  local listen
  if listen="$(get_existing_novnc_listen)"; then
    local port="${listen##*:}"
    if is_valid_port "$port"; then
      echo "$port"
      return 0
    fi
  fi
  return 1
}

get_existing_caddy_domain() {
  if [[ -f "$CADDYFILE" ]]; then
    awk '
      BEGIN { in_global = 0 }
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
      in_global {
        if (/^[[:space:]]*\}/) in_global = 0
        next
      }
      /^[[:space:]]*\{/ {
        in_global = 1
        next
      }
      /^[A-Za-z0-9.,:[:space:]-]+\{/ {
        sub(/[{,].*$/, "", $1)
        gsub(/[[:space:]]+/, "", $1)
        if ($1 != "") { print $1; exit }
      }
    ' "$CADDYFILE"
  fi
}

get_tigervnc_config_dir() {
  local home_dir="$1"
  if [[ -r /usr/share/perl5/TigerVNC/Config.pm ]] && grep -q 'vncLegacyDir' /usr/share/perl5/TigerVNC/Config.pm 2>/dev/null; then
    echo "$home_dir/.config/tigervnc"
  else
    echo "$home_dir/.vnc"
  fi
}

caddy_uses_basic_auth_underscore() {
  local ver major minor
  ver="$(caddy version 2>/dev/null | awk '{print $1}' | sed 's/^v//')"
  [[ -z "$ver" ]] && return 0
  IFS='.' read -r major minor _ <<< "$ver"
  major="${major:-0}"
  minor="${minor:-0}"
  (( major > 2 )) && return 0
  (( major == 2 && minor >= 8 )) && return 0
  return 1
}

detect_public_ip() {
  local ip=""
  if command -v curl >/dev/null 2>&1; then
    ip="$(curl -fsS4 --max-time 5 https://ifconfig.me 2>/dev/null || true)"
  fi
  if [[ -z "$ip" ]] && command -v hostname >/dev/null 2>&1; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  echo "${ip:-<server-ip>}"
}

get_desktop_packages() {
  local pkgs=()
  case "$DESKTOP_ENV" in
    xfce4)
      pkgs=(xfce4 xfce4-terminal thunar mousepad tango-icon-theme)
      if is_truthy "$INSTALL_GOODIES"; then
        pkgs+=(xfce4-goodies)
      fi
      ;;
    mate)
      pkgs=(mate-desktop-environment-core mate-terminal caja pluma)
      ;;
    lxqt)
      pkgs=(lxqt-core qterminal pcmanfm-qt featherpad)
      ;;
    openbox)
      pkgs=(openbox obconf xterm tint2 pcmanfm)
      ;;
  esac
  if is_truthy "$INSTALL_AUDIO"; then
    pkgs+=(pulseaudio pavucontrol)
  fi
  echo "${pkgs[@]}"
}

get_desktop_exec_line() {
  case "$DESKTOP_ENV" in
    xfce4)   echo "exec startxfce4" ;;
    mate)    echo "exec mate-session" ;;
    lxqt)    echo "exec startlxqt" ;;
    openbox) echo -e "tint2 &\nexec openbox-session" ;;
  esac
}

is_apt_snap_stub() {
  local pkg="$1"
  local candidate
  candidate="$(apt-cache policy "$pkg" 2>/dev/null | awk '/Candidate:/ {print $2}')"
  [[ -z "$candidate" || "$candidate" == "(none)" || "$candidate" == *snap* ]]
}

