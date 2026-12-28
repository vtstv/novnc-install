#!/usr/bin/env bash
set -uo pipefail

# Debian/Ubuntu/Kali Linux: TigerVNC + desktop environment + noVNC installer
# Optional Caddy reverse proxy (automatic HTTPS/WSS, Basic Auth, IP allowlist, tls internal)
# Supports CLI flags, environment variables, config files, interactive menu, systemd, and supervisor (Docker)
# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

SCRIPT_VERSION="2.0.0"

# Known configuration keys allowed in --config files
ALLOWED_CONFIG_KEYS=(
  VNC_USER VNC_PASSWORD VNC_PASSWORD_FILE GENERATE_PASSWORD LINUX_PASSWORD VNC_SUDO
  VNC_DISPLAY VNC_PORT VNC_GEOMETRY VNC_DEPTH VNC_FPS VNC_LOCALHOST VNC_CLIPBOARD
  NOVNC_PORT NOVNC_BIND NOVNC_VERSION WEBSOCKIFY_VERSION
  DESKTOP_ENV INSTALL_GOODIES INSTALL_BROWSER INSTALL_AUDIO
  TIMEZONE KEYBOARD_LAYOUTS KEYBOARD_TOGGLE SYSTEM_LOCALE
  ENABLE_CADDY PROXY_DOMAIN ACME_EMAIL SELF_SIGNED_TLS
  AUTH_USER AUTH_PASSWORD CADDY_ALLOW_IPS
  CONFIGURE_UFW INSTALL_FAIL2BAN OPTIMIZE_SERVER TUNNEL_MODE INIT_MODE
)

# Capture environment variables before loading defaults / config file
declare -A ENV_OVERRIDES=()
for _k in "${ALLOWED_CONFIG_KEYS[@]}"; do
  if [[ -v "$_k" ]]; then
    ENV_OVERRIDES["$_k"]="${!_k}"
  fi
done
unset _k

# Defaults
VNC_USER="vncuser"
VNC_PASSWORD=""
VNC_PASSWORD_FILE=""
GENERATE_PASSWORD="false"
LINUX_PASSWORD=""
VNC_SUDO="false"

VNC_DISPLAY=":1"
VNC_PORT=""
VNC_GEOMETRY="1280x800"
VNC_DEPTH="24"
VNC_FPS="30"
VNC_LOCALHOST="true"
VNC_CLIPBOARD="true"

NOVNC_PORT="6080"
NOVNC_BIND="0.0.0.0"
NOVNC_VERSION="v1.7.0"
WEBSOCKIFY_VERSION="v0.13.0"

DESKTOP_ENV="xfce4"
INSTALL_GOODIES="false"
INSTALL_BROWSER="none"
INSTALL_AUDIO="false"

TIMEZONE=""
KEYBOARD_LAYOUTS=""
KEYBOARD_TOGGLE="grp:alt_shift_toggle"
SYSTEM_LOCALE=""

ENABLE_CADDY="false"
PROXY_DOMAIN=""
ACME_EMAIL=""
SELF_SIGNED_TLS="false"
AUTH_USER=""
AUTH_PASSWORD=""
CADDY_ALLOW_IPS=""

CONFIGURE_UFW="true"
INSTALL_FAIL2BAN="false"
OPTIMIZE_SERVER="false"
TUNNEL_MODE="none"
INIT_MODE="auto"

# Runtime control flags (CLI-only)
ACTION=""
PRESET=""
OUTPUT_FORMAT="text"
SET_GEOMETRY_VAL=""
SET_FPS_VAL=""
CONFIG_FILE=""
SAVE_CONFIG_PATH=""
SAVE_SECRETS="false"
NON_INTERACTIVE="false"
DRY_RUN="false"
PURGE_ON_UNINSTALL="false"
REMOVE_USER_ON_UNINSTALL="false"
BIND_EXPLICIT="false"
GENERATED_VNC_PASSWORD="false"
GENERATED_AUTH_PASSWORD="false"
GENERATED_LINUX_PASSWORD="false"
APT_UPDATED="false"

# System paths
CADDYFILE="/etc/caddy/Caddyfile"
CADDY_LOG_FILE="/var/log/caddy/novnc.log"
TIGERVNC_USERS_FILE="/etc/tigervnc/vncserver.users"
SUPERVISOR_CONF="/etc/supervisor/conf.d/novnc.conf"
ENTRYPOINT_SCRIPT="/usr/local/bin/novnc-entrypoint.sh"
FAIL2BAN_JAIL="/etc/fail2ban/jail.d/novnc.local"
FAIL2BAN_CADDY_FILTER="/etc/fail2ban/filter.d/caddy-auth.conf"
OPTIMIZE_SYSCTL="/etc/sysctl.d/99-novnc-optimize.conf"
OPTIMIZE_JOURNALD="/etc/systemd/journald.conf.d/99-novnc-size.conf"

