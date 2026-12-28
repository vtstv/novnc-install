# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

save_config_file() {
  local out="$1"
  mkdir -p "$(dirname "$out")"
  {
    echo "# Saved by novnc-install.sh v${SCRIPT_VERSION}"
    echo "VNC_USER=\"$VNC_USER\""
    if [[ "$SAVE_SECRETS" == "true" ]]; then
      echo "VNC_PASSWORD=\"$VNC_PASSWORD\""
      echo "LINUX_PASSWORD=\"$LINUX_PASSWORD\""
      echo "AUTH_PASSWORD=\"$AUTH_PASSWORD\""
    else
      echo "# Passwords omitted (pass --save-secrets to include them)"
      echo "# VNC_PASSWORD=\"\""
    fi
    echo "VNC_SUDO=\"$VNC_SUDO\""
    echo "VNC_DISPLAY=\"$VNC_DISPLAY\""
    echo "VNC_PORT=\"$VNC_PORT\""
    echo "VNC_GEOMETRY=\"$VNC_GEOMETRY\""
    echo "VNC_DEPTH=\"$VNC_DEPTH\""
    echo "VNC_FPS=\"$VNC_FPS\""
    echo "VNC_LOCALHOST=\"$VNC_LOCALHOST\""
    echo "VNC_CLIPBOARD=\"$VNC_CLIPBOARD\""
    echo "NOVNC_PORT=\"$NOVNC_PORT\""
    echo "NOVNC_BIND=\"$NOVNC_BIND\""
    echo "NOVNC_VERSION=\"$NOVNC_VERSION\""
    echo "WEBSOCKIFY_VERSION=\"$WEBSOCKIFY_VERSION\""
    echo "DESKTOP_ENV=\"$DESKTOP_ENV\""
    echo "INSTALL_GOODIES=\"$INSTALL_GOODIES\""
    echo "INSTALL_BROWSER=\"$INSTALL_BROWSER\""
    echo "INSTALL_AUDIO=\"$INSTALL_AUDIO\""
    echo "TIMEZONE=\"$TIMEZONE\""
    echo "KEYBOARD_LAYOUTS=\"$KEYBOARD_LAYOUTS\""
    echo "KEYBOARD_TOGGLE=\"$KEYBOARD_TOGGLE\""
    echo "SYSTEM_LOCALE=\"$SYSTEM_LOCALE\""
    echo "ENABLE_CADDY=\"$ENABLE_CADDY\""
    echo "PROXY_DOMAIN=\"$PROXY_DOMAIN\""
    echo "ACME_EMAIL=\"$ACME_EMAIL\""
    echo "SELF_SIGNED_TLS=\"$SELF_SIGNED_TLS\""
    echo "AUTH_USER=\"$AUTH_USER\""
    echo "CADDY_ALLOW_IPS=\"$CADDY_ALLOW_IPS\""
    echo "CONFIGURE_UFW=\"$CONFIGURE_UFW\""
    echo "INSTALL_FAIL2BAN=\"$INSTALL_FAIL2BAN\""
    echo "OPTIMIZE_SERVER=\"$OPTIMIZE_SERVER\""
    echo "TUNNEL_MODE=\"$TUNNEL_MODE\""
    echo "INIT_MODE=\"$INIT_MODE\""
  } > "$out"
  chmod 600 "$out"
  echo "Configuration saved to $out (mode 600)."
}

print_reproduce_command() {
  local cmd="sudo ./novnc-install.sh --install --yes"
  cmd+=" --user $VNC_USER"
  cmd+=" --display $VNC_DISPLAY --geometry $VNC_GEOMETRY --depth $VNC_DEPTH --fps $VNC_FPS"
  cmd+=" --port $NOVNC_PORT --bind $NOVNC_BIND"
  cmd+=" --vnc-localhost $VNC_LOCALHOST --clipboard $VNC_CLIPBOARD"
  cmd+=" --desktop $DESKTOP_ENV"
  is_truthy "$VNC_SUDO" && cmd+=" --sudo"
  is_truthy "$INSTALL_GOODIES" && cmd+=" --goodies"
  [[ "$INSTALL_BROWSER" != "none" ]] && cmd+=" --browser $INSTALL_BROWSER"
  is_truthy "$INSTALL_AUDIO" && cmd+=" --audio"
  [[ -n "$TIMEZONE" ]] && cmd+=" --timezone $TIMEZONE"
  [[ -n "$KEYBOARD_LAYOUTS" ]] && cmd+=" --keyboard $KEYBOARD_LAYOUTS --keyboard-toggle $KEYBOARD_TOGGLE"
  [[ -n "$SYSTEM_LOCALE" ]] && cmd+=" --locale $SYSTEM_LOCALE"
  if is_truthy "$ENABLE_CADDY" && [[ -n "$PROXY_DOMAIN" ]]; then
    cmd+=" --domain $PROXY_DOMAIN"
    is_truthy "$SELF_SIGNED_TLS" && cmd+=" --self-signed"
    [[ -n "$AUTH_USER" ]] && cmd+=" --auth-user $AUTH_USER"
    [[ -n "$CADDY_ALLOW_IPS" ]] && cmd+=" --allow-ip $CADDY_ALLOW_IPS"
  fi
  is_truthy "$INSTALL_FAIL2BAN" && cmd+=" --fail2ban"
  is_truthy "$OPTIMIZE_SERVER" && cmd+=" --optimize"
  [[ "$TUNNEL_MODE" != "none" ]] && cmd+=" --tunnel $TUNNEL_MODE"
  [[ "$INIT_MODE" != "auto" ]] && cmd+=" --init $INIT_MODE"
  cmd+=" --generate-password"
  echo "Reproduce command:"
  echo "  $cmd"
}

print_tunnel_instructions() {
  local port="$1"
  local user="$2"
  local public_ip="$3"
  local qs="resize=remote&reconnect=true"
  case "$TUNNEL_MODE" in
    ssh)
      echo "  Tunnel (SSH):       ssh -L ${port}:127.0.0.1:${port} ${user}@${public_ip}"
      echo "  URL after tunnel:   http://localhost:${port}/vnc.html?${qs}"
      ;;
    tailscale)
      local ts_ip=""
      command -v tailscale >/dev/null 2>&1 && ts_ip="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
      echo "  Tunnel (Tailscale): tailscale serve --bg http://127.0.0.1:${port}"
      [[ -n "$ts_ip" ]] && echo "  Tailscale IP:       $ts_ip"
      ;;
    cloudflared)
      echo "  Tunnel (Cloudflare): cloudflared tunnel --url http://127.0.0.1:${port}"
      ;;
  esac
}

emit_json_install_summary() {
  local url="$1"
  local resolved_init="$2"
  NOVNC_JSON_OS="$(get_os_name)" \
  NOVNC_JSON_INIT="$resolved_init" \
  NOVNC_JSON_USER="$VNC_USER" \
  NOVNC_JSON_DISPLAY="$VNC_DISPLAY" \
  NOVNC_JSON_VNC_PORT="$VNC_PORT" \
  NOVNC_JSON_PORT="$NOVNC_PORT" \
  NOVNC_JSON_BIND="$NOVNC_BIND" \
  NOVNC_JSON_GEOMETRY="$VNC_GEOMETRY" \
  NOVNC_JSON_DEPTH="$VNC_DEPTH" \
  NOVNC_JSON_FPS="$VNC_FPS" \
  NOVNC_JSON_DESKTOP="$DESKTOP_ENV" \
  NOVNC_JSON_BROWSER="$INSTALL_BROWSER" \
  NOVNC_JSON_URL="$url" \
  NOVNC_JSON_VNC_PASS="$( [[ "$GENERATED_VNC_PASSWORD" == "true" ]] && echo "$VNC_PASSWORD" || echo "" )" \
  NOVNC_JSON_LINUX_PASS="$( [[ "$GENERATED_LINUX_PASSWORD" == "true" ]] && echo "$LINUX_PASSWORD" || echo "" )" \
  NOVNC_JSON_AUTH_PASS="$( [[ "$GENERATED_AUTH_PASSWORD" == "true" ]] && echo "$AUTH_PASSWORD" || echo "" )" \
  NOVNC_JSON_PRESET="$PRESET" \
  NOVNC_JSON_TUNNEL="$TUNNEL_MODE" \
  NOVNC_JSON_DRY_RUN="$DRY_RUN" \
  python3 - << 'PY'
import json, os
data = {
    "status": "dry-run" if os.environ["NOVNC_JSON_DRY_RUN"] == "true" else "ok",
    "os": os.environ["NOVNC_JSON_OS"],
    "init": os.environ["NOVNC_JSON_INIT"],
    "preset": os.environ["NOVNC_JSON_PRESET"] or None,
    "user": os.environ["NOVNC_JSON_USER"],
    "display": os.environ["NOVNC_JSON_DISPLAY"],
    "vnc_port": int(os.environ["NOVNC_JSON_VNC_PORT"]),
    "novnc_port": int(os.environ["NOVNC_JSON_PORT"]),
    "novnc_bind": os.environ["NOVNC_JSON_BIND"],
    "geometry": os.environ["NOVNC_JSON_GEOMETRY"],
    "depth": int(os.environ["NOVNC_JSON_DEPTH"]),
    "fps": int(os.environ["NOVNC_JSON_FPS"]),
    "desktop": os.environ["NOVNC_JSON_DESKTOP"],
    "browser": os.environ["NOVNC_JSON_BROWSER"],
    "tunnel": os.environ["NOVNC_JSON_TUNNEL"],
    "url": os.environ["NOVNC_JSON_URL"],
}
for k, envk in [
    ("generated_vnc_password", "NOVNC_JSON_VNC_PASS"),
    ("generated_linux_password", "NOVNC_JSON_LINUX_PASS"),
    ("generated_auth_password", "NOVNC_JSON_AUTH_PASS"),
]:
    if os.environ[envk]:
        data[k] = os.environ[envk]
print(json.dumps(data, indent=2))
PY
}

print_dry_run_plan() {
  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  local vnc_port_eff="${VNC_PORT:-$((5900 + ${VNC_DISPLAY#:}))}"
  VNC_PORT="$vnc_port_eff"
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    local url="http://${NOVNC_BIND}:${NOVNC_PORT}/vnc.html?resize=remote&reconnect=true"
    is_truthy "$ENABLE_CADDY" && [[ -n "$PROXY_DOMAIN" ]] && url="https://${PROXY_DOMAIN}/vnc.html?resize=remote&reconnect=true"
    emit_json_install_summary "$url" "$resolved_init"
    return 0
  fi
  local desktop_pkgs
  desktop_pkgs="$(get_desktop_packages)"
  echo "=== DRY RUN (no changes will be made) ==="
  echo "Action:            ${ACTION:-menu}"
  [[ -n "$PRESET" ]] && echo "Preset:            $PRESET"
  echo "OS:                $(get_os_name)"
  echo "Init mode:         $resolved_init (requested: $INIT_MODE)"
  echo "VNC user:          $VNC_USER (sudo=$VNC_SUDO)"
  echo "VNC password:      $(if [[ -n "$VNC_PASSWORD" ]]; then echo '<provided>'; elif is_truthy "$GENERATE_PASSWORD" || [[ "$NON_INTERACTIVE" == "true" ]]; then echo '<auto-generated>'; else echo '<prompt>'; fi)"
  echo "Display / VNC:     $VNC_DISPLAY (port $vnc_port_eff, ${VNC_GEOMETRY}x${VNC_DEPTH}, ${VNC_FPS} fps, localhost=$VNC_LOCALHOST, clipboard=$VNC_CLIPBOARD)"
  echo "noVNC:             $NOVNC_VERSION / websockify $WEBSOCKIFY_VERSION on ${NOVNC_BIND}:$NOVNC_PORT"
  echo "Desktop packages:  $desktop_pkgs"
  echo "Browser:           $INSTALL_BROWSER"
  echo "Localization:      tz=${TIMEZONE:-<unchanged>} locale=${SYSTEM_LOCALE:-<unchanged>} keyboard=${KEYBOARD_LAYOUTS:-<unchanged>}"
  echo "Caddy proxy:       enabled=$ENABLE_CADDY domain=${PROXY_DOMAIN:-<none>} self_signed=$SELF_SIGNED_TLS auth_user=${AUTH_USER:-<none>} allow_ip=${CADDY_ALLOW_IPS:-<any>}"
  echo "Tunnel mode:       $TUNNEL_MODE"
  echo "Security:          ufw=$CONFIGURE_UFW fail2ban=$INSTALL_FAIL2BAN optimize=$OPTIMIZE_SERVER"
  if [[ -n "$SAVE_CONFIG_PATH" ]]; then
    echo "Save config:       $SAVE_CONFIG_PATH (secrets=$SAVE_SECRETS)"
  fi
  echo ""
  print_reproduce_command
}

prompt_install_details() {
  local input

  if [[ "$NON_INTERACTIVE" == "true" ]]; then
    if [[ -z "$VNC_PASSWORD" ]]; then
      VNC_PASSWORD="$(generate_random_password 8)"
      GENERATED_VNC_PASSWORD="true"
    fi
    if is_truthy "$ENABLE_CADDY" && [[ -n "$AUTH_USER" && -z "$AUTH_PASSWORD" ]]; then
      AUTH_PASSWORD="$(generate_random_password 16)"
      GENERATED_AUTH_PASSWORD="true"
    fi
    validate_common_settings || return 1
    return 0
  fi

  while true; do
    read -r -p "VNC username (default: $VNC_USER): " input
    VNC_USER="${input:-$VNC_USER}"
    is_valid_username "$VNC_USER" && break
    echo "Invalid username."
  done

  if [[ -z "$VNC_PASSWORD" ]]; then
    if is_truthy "$GENERATE_PASSWORD"; then
      VNC_PASSWORD="$(generate_random_password 8)"
      GENERATED_VNC_PASSWORD="true"
    else
      while true; do
        read -rs -p "VNC password (6-8 chars, empty to auto-generate): " VNC_PASSWORD
        echo ""
        if [[ -z "$VNC_PASSWORD" ]]; then
          VNC_PASSWORD="$(generate_random_password 8)"
          GENERATED_VNC_PASSWORD="true"
          break
        fi
        if (( ${#VNC_PASSWORD} < 6 )); then
          echo "Password must be at least 6 characters."
          continue
        fi
        if (( ${#VNC_PASSWORD} > 8 )); then
          echo "Note: Standard VNC authentication only uses the first 8 characters."
        fi
        read -rs -p "Confirm VNC password: " input
        echo ""
        if [[ "$VNC_PASSWORD" != "$input" ]]; then
          echo "Passwords do not match."
          continue
        fi
        break
      done
    fi
  fi

  read -r -p "Grant sudo access to $VNC_USER? (default: $VNC_SUDO) [y/n]: " input
  if [[ -n "$input" ]]; then
    VNC_SUDO="$(normalize_bool "$input" 2>/dev/null || echo "$VNC_SUDO")"
  fi

  while true; do
    read -r -p "Desktop environment (xfce4/mate/lxqt/openbox, default: $DESKTOP_ENV): " input
    DESKTOP_ENV="${input:-$DESKTOP_ENV}"
    DESKTOP_ENV="${DESKTOP_ENV,,}"
    is_valid_desktop "$DESKTOP_ENV" && break
    echo "Choose one of: xfce4, mate, lxqt, openbox."
  done

  if [[ "$DESKTOP_ENV" == "xfce4" ]]; then
    read -r -p "Install xfce4-goodies? (default: $INSTALL_GOODIES) [y/n]: " input
    if [[ -n "$input" ]]; then
      INSTALL_GOODIES="$(normalize_bool "$input" 2>/dev/null || echo "$INSTALL_GOODIES")"
    fi
  fi

  while true; do
    read -r -p "Install browser (none/firefox/chromium, default: $INSTALL_BROWSER): " input
    INSTALL_BROWSER="${input:-$INSTALL_BROWSER}"
    INSTALL_BROWSER="${INSTALL_BROWSER,,}"
    is_valid_browser "$INSTALL_BROWSER" && break
    echo "Choose one of: none, firefox, chromium."
  done

  local existing_port=""
  if existing_port="$(get_existing_novnc_port)" && [[ -z "${ENV_OVERRIDES[NOVNC_PORT]:-}" ]]; then
    NOVNC_PORT="$existing_port"
  fi
  while true; do
    read -r -p "noVNC port (default: $NOVNC_PORT): " input
    NOVNC_PORT="${input:-$NOVNC_PORT}"
    is_valid_port "$NOVNC_PORT" && break
    echo "Invalid port (1-65535)."
  done

  while true; do
    read -r -p "VNC display number (default: $VNC_DISPLAY): " input
    input="${input:-$VNC_DISPLAY}"
    if VNC_DISPLAY="$(normalize_display "$input")"; then
      break
    fi
    echo "Invalid display (use :1..:99)."
  done
  VNC_PORT=$((5900 + ${VNC_DISPLAY#:}))

  while true; do
    read -r -p "Screen resolution (default: $VNC_GEOMETRY): " input
    VNC_GEOMETRY="${input:-$VNC_GEOMETRY}"
    is_valid_geometry "$VNC_GEOMETRY" && break
    echo "Invalid resolution (expected WIDTHxHEIGHT)."
  done

  while true; do
    read -r -p "Color depth 16/24/32 (default: $VNC_DEPTH): " input
    VNC_DEPTH="${input:-$VNC_DEPTH}"
    is_valid_depth "$VNC_DEPTH" && break
    echo "Choose 16, 24, or 32."
  done

  while true; do
    read -r -p "Max FPS 1-60 (default: $VNC_FPS): " input
    VNC_FPS="${input:-$VNC_FPS}"
    is_valid_fps "$VNC_FPS" && break
    echo "Enter an integer between 1 and 60."
  done

  read -r -p "Bind VNC only to localhost (recommended)? (default: $VNC_LOCALHOST) [y/n]: " input
  if [[ -n "$input" ]]; then
    VNC_LOCALHOST="$(normalize_bool "$input" 2>/dev/null || echo "$VNC_LOCALHOST")"
  fi

  read -r -p "noVNC bind address (default: $NOVNC_BIND; use 127.0.0.1 behind Caddy): " input
  if [[ -n "$input" ]]; then
    NOVNC_BIND="$input"
    BIND_EXPLICIT="true"
  fi

  read -r -p "Timezone (optional, e.g. Europe/Berlin; current: ${TIMEZONE:-unchanged}): " input
  TIMEZONE="${input:-$TIMEZONE}"

  read -r -p "Keyboard layouts (optional, e.g. us,ru; current: ${KEYBOARD_LAYOUTS:-unchanged}): " input
  KEYBOARD_LAYOUTS="${input:-$KEYBOARD_LAYOUTS}"

  read -r -p "System locale (optional, e.g. en_US.UTF-8; current: ${SYSTEM_LOCALE:-unchanged}): " input
  SYSTEM_LOCALE="${input:-$SYSTEM_LOCALE}"

  read -r -p "Apply server/VNC optimizations (swap, sysctl/BBR, journald, disable XFCE compositor)? (default: $OPTIMIZE_SERVER) [y/n]: " input
  if [[ -n "$input" ]]; then
    OPTIMIZE_SERVER="$(normalize_bool "$input" 2>/dev/null || echo "$OPTIMIZE_SERVER")"
  fi

  read -r -p "Configure Caddy reverse proxy after install? (default: $ENABLE_CADDY) [y/n]: " input
  if [[ -n "$input" ]]; then
    ENABLE_CADDY="$(normalize_bool "$input" 2>/dev/null || echo "$ENABLE_CADDY")"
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

  validate_common_settings || return 1
}

