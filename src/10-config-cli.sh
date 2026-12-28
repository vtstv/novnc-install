# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

print_help() {
  cat << EOF
novnc-install.sh v${SCRIPT_VERSION}
Install and manage TigerVNC, a desktop environment, noVNC, and an optional Caddy reverse proxy.

Usage:
  sudo ./novnc-install.sh [ACTION] [OPTIONS]

Actions (if omitted, opens the interactive menu with supplied values pre-filled):
  --install                 Install TigerVNC, desktop environment, noVNC (and Caddy if enabled)
  --caddy                   Configure Caddy reverse proxy (automatic HTTPS or --self-signed)
  --fix-caddy               Validate and reload existing Caddyfile
  --reinstall-caddy         Remove and reconfigure Caddyfile
  --list-sessions           List configured TigerVNC / noVNC sessions
  --add-session             Add an additional VNC user and display session (e.g. :2 on 6081)
  --remove-session          Remove an additional VNC display session
  --set-geometry WxH        Update screen resolution in TigerVNC config and restart session
  --set-fps N               Update max FPS in TigerVNC config and restart session
  --status                  Show OS, component versions, service states, and ports
  --doctor, --check         Run end-to-end health checks (RFB, HTTP, WS, Caddy, disk, journal)
  --update                  Update noVNC and websockify tags
  --restart                 Restart TigerVNC, noVNC, and Caddy (if configured)
  --change-password         Update VNC password (and optionally Linux password)
  --uninstall               Remove services, configs, and noVNC files
  -h, --help                Show this help text
  --version                 Show script version

Presets:
  --preset NAME             minimal-vps, dev-box, secure-public, or docker

User and authentication:
  --user NAME               VNC system username (default: vncuser)
  --password PASS           VNC password (6-8 chars used by standard VNC auth)
  --password-file FILE      Read VNC password from file
  --generate-password       Generate a random 8-character VNC password
  --linux-password PASS     Set Linux login password when creating the user
  --sudo [BOOL]             Add VNC user to the sudo group (default: false)

Display and TigerVNC:
  --display :N              X display number :1..:99 (default: :1)
  --vnc-port PORT           Override VNC RFB port (default: 5900 + display number)
  --geometry WxH            Screen resolution, e.g. 1280x800, 1920x1080 (default: 1280x800)
  --depth N                 Color depth: 16, 24, or 32 (default: 24)
  --fps N                   Max frame rate 1..60 (default: 30)
  --vnc-localhost BOOL      Bind VNC only to localhost (default: true)
  --clipboard BOOL          Enable clipboard sync (default: true)

noVNC and versions:
  --port PORT               noVNC listening port (default: 6080)
  --bind ADDR               noVNC bind address (default: 0.0.0.0; 127.0.0.1 with Caddy)
  --novnc-version TAG       noVNC git tag/branch (default: v1.7.0)
  --websockify-version TAG  websockify git tag/branch (default: v0.13.0)

Desktop environment and software:
  --desktop NAME            xfce4, mate, lxqt, or openbox (default: xfce4)
  --goodies [BOOL]          Install xfce4-goodies when desktop is xfce4 (default: false)
  --browser NAME            none, firefox, or chromium (default: none)
  --audio [BOOL]            Install PulseAudio packages (default: false)

Localization:
  --timezone TZ             Timezone, e.g. UTC, Europe/Berlin
  --keyboard LAYOUTS        X11 keyboard layouts, e.g. us or us,ru
  --keyboard-toggle OPT     Layout toggle option (default: grp:alt_shift_toggle)
  --locale LOCALE           System locale, e.g. en_US.UTF-8 or ru_RU.UTF-8

Caddy, HTTPS, and security:
  --caddy [BOOL]            Enable Caddy setup during --install (default: false)
  --domain FQDN             Domain name for Caddy reverse proxy
  --email EMAIL             Email for ACME TLS notifications (default: admin@<domain>)
  --self-signed [BOOL]      Use Caddy's built-in internal TLS (tls internal)
  --auth-user USER          Enable HTTP Basic Auth in Caddy with this username
  --auth-password PASS      HTTP Basic Auth password
  --allow-ip LIST           Comma-separated IP/CIDR allowlist for Caddy
  --ufw BOOL                Configure ufw rules if ufw is installed (default: true)
  --fail2ban [BOOL]         Install and configure fail2ban (default: false)
  --optimize [BOOL]         Apply server/VNC optimizations (swap, sysctl/BBR, journald, no compositor)
  --tunnel MODE             none, ssh, tailscale, or cloudflared (binds noVNC to 127.0.0.1)

Runtime and configuration:
  --init MODE               auto, systemd, supervisor, or manual (default: auto)
  --output FORMAT           text or json (for --install, --dry-run, --status, --doctor, --list-sessions)
  --config FILE             Load settings from KEY=VALUE file (see config.env.example)
  --save-config FILE        Save resolved settings to FILE after execution
  --save-secrets            Include plaintext passwords in --save-config output
  -y, --yes                 Non-interactive mode (use defaults, auto-generate missing secrets)
  --dry-run                 Print planned actions and settings without changing the system
  --purge                   With --uninstall: remove installed packages
  --remove-user             With --uninstall: delete the VNC system user and home directory

Configuration precedence (lowest to highest):
  defaults < --preset NAME < --config FILE < environment variables < CLI flags

Examples:
  sudo ./novnc-install.sh --install --yes --geometry 1920x1080 --generate-password
  sudo ./novnc-install.sh --install --config ./config.env --save-config ./used.env
  sudo ./novnc-install.sh --install --desktop mate --browser firefox --keyboard us,ru --timezone Europe/Berlin --yes
  sudo ./novnc-install.sh --install --domain vnc.example.com --self-signed --auth-user admin --dry-run
  sudo ./novnc-install.sh --status
EOF
}

is_truthy() {
  case "${1,,}" in
    1|true|yes|y|on) return 0 ;;
    *) return 1 ;;
  esac
}

normalize_bool() {
  case "${1,,}" in
    1|true|yes|y|on) echo "true"; return 0 ;;
    0|false|no|n|off) echo "false"; return 0 ;;
    *) return 1 ;;
  esac
}

is_allowed_config_key() {
  local target="$1"
  local k
  for k in "${ALLOWED_CONFIG_KEYS[@]}"; do
    [[ "$k" == "$target" ]] && return 0
  done
  return 1
}

load_config_file() {
  local file="$1"
  if [[ ! -r "$file" ]]; then
    echo "Error: Config file not readable: $file" >&2
    return 1
  fi
  local line key val lineno=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    # Skip blank lines and comments
    [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
    # Strip optional leading 'export '
    line="${line#export }"
    if [[ ! "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      echo "Error: Invalid syntax in $file at line $lineno: $line" >&2
      return 1
    fi
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    # Trim leading whitespace on value
    val="${val#"${val%%[![:space:]]*}"}"
    # Strip matching surrounding quotes
    if [[ "$val" =~ ^\"(.*)\"$ ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
      val="${BASH_REMATCH[1]}"
    else
      # Trim trailing whitespace on unquoted value
      val="${val%"${val##*[![:space:]]}"}"
    fi
    if ! is_allowed_config_key "$key"; then
      echo "Warning: Ignoring unknown config key '$key' in $file (line $lineno)." >&2
      continue
    fi
    printf -v "$key" '%s' "$val"
    if [[ "$key" == "NOVNC_BIND" && -n "$val" ]]; then
      BIND_EXPLICIT="true"
    fi
  done < "$file"
}

apply_env_overrides() {
  local k
  for k in "${!ENV_OVERRIDES[@]}"; do
    printf -v "$k" '%s' "${ENV_OVERRIDES[$k]}"
    if [[ "$k" == "NOVNC_BIND" && -n "${ENV_OVERRIDES[$k]}" ]]; then
      BIND_EXPLICIT="true"
    fi
  done
}

# Pre-scan for --preset and --config so precedence is: defaults < preset < config < env < CLI
pre_parse_config_flag() {
  local args=("$@")
  local i=0
  while (( i < ${#args[@]} )); do
    case "${args[$i]}" in
      --preset)
        if (( i + 1 >= ${#args[@]} )); then
          echo "Error: --preset requires a name." >&2
          exit 1
        fi
        PRESET="${args[$((i + 1))]}"
        i=$((i + 2))
        ;;
      --preset=*)
        PRESET="${args[$i]#--preset=}"
        i=$((i + 1))
        ;;
      --config)
        if (( i + 1 >= ${#args[@]} )); then
          echo "Error: --config requires a file path." >&2
          exit 1
        fi
        CONFIG_FILE="${args[$((i + 1))]}"
        i=$((i + 2))
        ;;
      --config=*)
        CONFIG_FILE="${args[$i]#--config=}"
        i=$((i + 1))
        ;;
      *)
        i=$((i + 1))
        ;;
    esac
  done
}

apply_preset() {
  local name="${1,,}"
  [[ -z "$name" ]] && return 0
  case "$name" in
    minimal-vps)
      DESKTOP_ENV="xfce4"
      VNC_GEOMETRY="1280x800"
      VNC_DEPTH="24"
      VNC_FPS="30"
      VNC_LOCALHOST="true"
      NOVNC_BIND="127.0.0.1"
      OPTIMIZE_SERVER="true"
      GENERATE_PASSWORD="true"
      TUNNEL_MODE="ssh"
      ;;
    dev-box)
      DESKTOP_ENV="xfce4"
      VNC_GEOMETRY="1920x1080"
      VNC_DEPTH="24"
      VNC_FPS="30"
      VNC_SUDO="true"
      INSTALL_BROWSER="firefox"
      KEYBOARD_LAYOUTS="us,ru"
      VNC_LOCALHOST="true"
      OPTIMIZE_SERVER="true"
      ;;
    secure-public)
      DESKTOP_ENV="xfce4"
      VNC_GEOMETRY="1440x900"
      VNC_DEPTH="24"
      VNC_FPS="30"
      VNC_LOCALHOST="true"
      NOVNC_BIND="127.0.0.1"
      ENABLE_CADDY="true"
      INSTALL_FAIL2BAN="true"
      CONFIGURE_UFW="true"
      OPTIMIZE_SERVER="true"
      ;;
    docker)
      DESKTOP_ENV="openbox"
      VNC_GEOMETRY="1280x800"
      VNC_DEPTH="24"
      VNC_FPS="20"
      INIT_MODE="supervisor"
      GENERATE_PASSWORD="true"
      CONFIGURE_UFW="false"
      INSTALL_FAIL2BAN="false"
      ;;
    *)
      echo "Error: Unknown preset '$name' (expected: minimal-vps, dev-box, secure-public, docker)." >&2
      return 1
      ;;
  esac
}

require_value() {
  if (( $# < 2 )) || [[ -z "$2" && "$1" != "--password" && "$1" != "--linux-password" && "$1" != "--auth-password" ]]; then
    echo "Error: Option $1 requires a value." >&2
    exit 1
  fi
}

parse_optional_bool() {
  local flag="$1"
  shift
  if (( $# >= 1 )) && [[ "${1,,}" =~ ^(true|false|1|0|yes|no|y|n|on|off)$ ]]; then
    normalize_bool "$1"
    return 0
  fi
  echo "true"
  return 1
}

parse_cli_args() {
  local val consumed
  while (( $# > 0 )); do
    case "$1" in
      -h|--help)
        print_help
        exit 0
        ;;
      --version)
        echo "novnc-install.sh v${SCRIPT_VERSION}"
        exit 0
        ;;
      --install) ACTION="install"; shift ;;
      --caddy)
        if (( $# >= 2 )) && [[ "${2,,}" =~ ^(true|false|1|0|yes|no|y|n|on|off)$ ]]; then
          ENABLE_CADDY="$(normalize_bool "$2")"
          shift 2
        else
          if [[ -z "$ACTION" ]]; then
            ACTION="caddy"
          else
            ENABLE_CADDY="true"
          fi
          shift
        fi
        ;;
      --fix-caddy) ACTION="fix-caddy"; shift ;;
      --reinstall-caddy) ACTION="reinstall-caddy"; shift ;;
      --list-sessions) ACTION="list-sessions"; shift ;;
      --add-session) ACTION="add-session"; shift ;;
      --remove-session) ACTION="remove-session"; shift ;;
      --set-geometry) require_value "$1" "${2:-}"; SET_GEOMETRY_VAL="$2"; ACTION="set-display"; shift 2 ;;
      --set-geometry=*) SET_GEOMETRY_VAL="${1#--set-geometry=}"; ACTION="set-display"; shift ;;
      --set-fps) require_value "$1" "${2:-}"; SET_FPS_VAL="$2"; ACTION="set-display"; shift 2 ;;
      --set-fps=*) SET_FPS_VAL="${1#--set-fps=}"; ACTION="set-display"; shift ;;
      --status) ACTION="status"; shift ;;
      --doctor|--check) ACTION="doctor"; shift ;;
      --update) ACTION="update"; shift ;;
      --restart) ACTION="restart"; shift ;;
      --change-password) ACTION="change-password"; shift ;;
      --uninstall) ACTION="uninstall"; shift ;;
      --preset) require_value "$1" "${2:-}"; shift 2 ;;
      --preset=*) shift ;;
      --output) require_value "$1" "${2:-}"; OUTPUT_FORMAT="${2,,}"; shift 2 ;;
      --output=*) OUTPUT_FORMAT="${1#--output=}"; OUTPUT_FORMAT="${OUTPUT_FORMAT,,}"; shift ;;
      --config) require_value "$1" "${2:-}"; shift 2 ;;
      --config=*) shift ;;
      --save-config) require_value "$1" "${2:-}"; SAVE_CONFIG_PATH="$2"; shift 2 ;;
      --save-config=*) SAVE_CONFIG_PATH="${1#--save-config=}"; shift ;;
      --save-secrets) SAVE_SECRETS="true"; shift ;;
      -y|--yes) NON_INTERACTIVE="true"; shift ;;
      --dry-run) DRY_RUN="true"; shift ;;
      --purge) PURGE_ON_UNINSTALL="true"; shift ;;
      --remove-user) REMOVE_USER_ON_UNINSTALL="true"; shift ;;

      --user) require_value "$1" "${2:-}"; VNC_USER="$2"; shift 2 ;;
      --user=*) VNC_USER="${1#--user=}"; shift ;;
      --password) require_value "$1" "${2:-}"; VNC_PASSWORD="$2"; shift 2 ;;
      --password=*) VNC_PASSWORD="${1#--password=}"; shift ;;
      --password-file) require_value "$1" "${2:-}"; VNC_PASSWORD_FILE="$2"; shift 2 ;;
      --password-file=*) VNC_PASSWORD_FILE="${1#--password-file=}"; shift ;;
      --generate-password) GENERATE_PASSWORD="true"; shift ;;
      --linux-password) require_value "$1" "${2:-}"; LINUX_PASSWORD="$2"; shift 2 ;;
      --linux-password=*) LINUX_PASSWORD="${1#--linux-password=}"; shift ;;
      --sudo)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          VNC_SUDO="$val"; shift 2
        else
          VNC_SUDO="$val"; shift
        fi
        ;;
      --sudo=*) VNC_SUDO="$(normalize_bool "${1#--sudo=}")" || { echo "Error: Invalid boolean for --sudo" >&2; exit 1; }; shift ;;

      --display) require_value "$1" "${2:-}"; VNC_DISPLAY="$2"; shift 2 ;;
      --display=*) VNC_DISPLAY="${1#--display=}"; shift ;;
      --vnc-port) require_value "$1" "${2:-}"; VNC_PORT="$2"; shift 2 ;;
      --vnc-port=*) VNC_PORT="${1#--vnc-port=}"; shift ;;
      --geometry) require_value "$1" "${2:-}"; VNC_GEOMETRY="$2"; shift 2 ;;
      --geometry=*) VNC_GEOMETRY="${1#--geometry=}"; shift ;;
      --depth) require_value "$1" "${2:-}"; VNC_DEPTH="$2"; shift 2 ;;
      --depth=*) VNC_DEPTH="${1#--depth=}"; shift ;;
      --fps) require_value "$1" "${2:-}"; VNC_FPS="$2"; shift 2 ;;
      --fps=*) VNC_FPS="${1#--fps=}"; shift ;;
      --vnc-localhost)
        require_value "$1" "${2:-}"
        VNC_LOCALHOST="$(normalize_bool "$2")" || { echo "Error: Invalid boolean for --vnc-localhost" >&2; exit 1; }
        shift 2
        ;;
      --vnc-localhost=*) VNC_LOCALHOST="$(normalize_bool "${1#--vnc-localhost=}")" || { echo "Error: Invalid boolean for --vnc-localhost" >&2; exit 1; }; shift ;;
      --clipboard)
        require_value "$1" "${2:-}"
        VNC_CLIPBOARD="$(normalize_bool "$2")" || { echo "Error: Invalid boolean for --clipboard" >&2; exit 1; }
        shift 2
        ;;
      --clipboard=*) VNC_CLIPBOARD="$(normalize_bool "${1#--clipboard=}")" || { echo "Error: Invalid boolean for --clipboard" >&2; exit 1; }; shift ;;

      --port) require_value "$1" "${2:-}"; NOVNC_PORT="$2"; shift 2 ;;
      --port=*) NOVNC_PORT="${1#--port=}"; shift ;;
      --bind) require_value "$1" "${2:-}"; NOVNC_BIND="$2"; BIND_EXPLICIT="true"; shift 2 ;;
      --bind=*) NOVNC_BIND="${1#--bind=}"; BIND_EXPLICIT="true"; shift ;;
      --novnc-version) require_value "$1" "${2:-}"; NOVNC_VERSION="$2"; shift 2 ;;
      --novnc-version=*) NOVNC_VERSION="${1#--novnc-version=}"; shift ;;
      --websockify-version) require_value "$1" "${2:-}"; WEBSOCKIFY_VERSION="$2"; shift 2 ;;
      --websockify-version=*) WEBSOCKIFY_VERSION="${1#--websockify-version=}"; shift ;;

      --desktop) require_value "$1" "${2:-}"; DESKTOP_ENV="${2,,}"; shift 2 ;;
      --desktop=*) DESKTOP_ENV="${1#--desktop=}"; DESKTOP_ENV="${DESKTOP_ENV,,}"; shift ;;
      --goodies)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          INSTALL_GOODIES="$val"; shift 2
        else
          INSTALL_GOODIES="$val"; shift
        fi
        ;;
      --goodies=*) INSTALL_GOODIES="$(normalize_bool "${1#--goodies=}")" || { echo "Error: Invalid boolean for --goodies" >&2; exit 1; }; shift ;;
      --browser) require_value "$1" "${2:-}"; INSTALL_BROWSER="${2,,}"; shift 2 ;;
      --browser=*) INSTALL_BROWSER="${1#--browser=}"; INSTALL_BROWSER="${INSTALL_BROWSER,,}"; shift ;;
      --audio)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          INSTALL_AUDIO="$val"; shift 2
        else
          INSTALL_AUDIO="$val"; shift
        fi
        ;;
      --audio=*) INSTALL_AUDIO="$(normalize_bool "${1#--audio=}")" || { echo "Error: Invalid boolean for --audio" >&2; exit 1; }; shift ;;

      --timezone) require_value "$1" "${2:-}"; TIMEZONE="$2"; shift 2 ;;
      --timezone=*) TIMEZONE="${1#--timezone=}"; shift ;;
      --keyboard) require_value "$1" "${2:-}"; KEYBOARD_LAYOUTS="$2"; shift 2 ;;
      --keyboard=*) KEYBOARD_LAYOUTS="${1#--keyboard=}"; shift ;;
      --keyboard-toggle) require_value "$1" "${2:-}"; KEYBOARD_TOGGLE="$2"; shift 2 ;;
      --keyboard-toggle=*) KEYBOARD_TOGGLE="${1#--keyboard-toggle=}"; shift ;;
      --locale) require_value "$1" "${2:-}"; SYSTEM_LOCALE="$2"; shift 2 ;;
      --locale=*) SYSTEM_LOCALE="${1#--locale=}"; shift ;;

      --domain) require_value "$1" "${2:-}"; PROXY_DOMAIN="$2"; ENABLE_CADDY="true"; shift 2 ;;
      --domain=*) PROXY_DOMAIN="${1#--domain=}"; ENABLE_CADDY="true"; shift ;;
      --email) require_value "$1" "${2:-}"; ACME_EMAIL="$2"; shift 2 ;;
      --email=*) ACME_EMAIL="${1#--email=}"; shift ;;
      --self-signed)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          SELF_SIGNED_TLS="$val"; shift 2
        else
          SELF_SIGNED_TLS="$val"; shift
        fi
        ;;
      --self-signed=*) SELF_SIGNED_TLS="$(normalize_bool "${1#--self-signed=}")" || { echo "Error: Invalid boolean for --self-signed" >&2; exit 1; }; shift ;;
      --auth-user) require_value "$1" "${2:-}"; AUTH_USER="$2"; shift 2 ;;
      --auth-user=*) AUTH_USER="${1#--auth-user=}"; shift ;;
      --auth-password) require_value "$1" "${2:-}"; AUTH_PASSWORD="$2"; shift 2 ;;
      --auth-password=*) AUTH_PASSWORD="${1#--auth-password=}"; shift ;;
      --allow-ip) require_value "$1" "${2:-}"; CADDY_ALLOW_IPS="$2"; shift 2 ;;
      --allow-ip=*) CADDY_ALLOW_IPS="${1#--allow-ip=}"; shift ;;
      --ufw)
        require_value "$1" "${2:-}"
        CONFIGURE_UFW="$(normalize_bool "$2")" || { echo "Error: Invalid boolean for --ufw" >&2; exit 1; }
        shift 2
        ;;
      --ufw=*) CONFIGURE_UFW="$(normalize_bool "${1#--ufw=}")" || { echo "Error: Invalid boolean for --ufw" >&2; exit 1; }; shift ;;
      --fail2ban)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          INSTALL_FAIL2BAN="$val"; shift 2
        else
          INSTALL_FAIL2BAN="$val"; shift
        fi
        ;;
      --fail2ban=*) INSTALL_FAIL2BAN="$(normalize_bool "${1#--fail2ban=}")" || { echo "Error: Invalid boolean for --fail2ban" >&2; exit 1; }; shift ;;
      --optimize)
        if val="$(parse_optional_bool "$1" "${2:-}")"; then
          OPTIMIZE_SERVER="$val"; shift 2
        else
          OPTIMIZE_SERVER="$val"; shift
        fi
        ;;
      --optimize=*) OPTIMIZE_SERVER="$(normalize_bool "${1#--optimize=}")" || { echo "Error: Invalid boolean for --optimize" >&2; exit 1; }; shift ;;
      --tunnel) require_value "$1" "${2:-}"; TUNNEL_MODE="${2,,}"; shift 2 ;;
      --tunnel=*) TUNNEL_MODE="${1#--tunnel=}"; TUNNEL_MODE="${TUNNEL_MODE,,}"; shift ;;
      --init) require_value "$1" "${2:-}"; INIT_MODE="${2,,}"; shift 2 ;;
      --init=*) INIT_MODE="${1#--init=}"; INIT_MODE="${INIT_MODE,,}"; shift ;;

      *)
        echo "Error: Unknown option: $1 (use --help for usage)" >&2
        exit 1
        ;;
    esac
  done
  consumed=0
  : "$consumed"
}

