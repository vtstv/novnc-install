# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

install_vnc_novnc() {
  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1

  echo "Detected OS: $(get_os_name)"
  echo "Init mode:   $resolved_init"

  prompt_install_details || return 1

  if [[ "$DRY_RUN" == "true" ]]; then
    print_dry_run_plan
    return 0
  fi

  ensure_vnc_user || return 1

  echo "Updating package index..."
  apt_update_once || { echo "Error: apt-get update failed." >&2; return 1; }

  local packages=(
    ca-certificates
    curl
    git
    python3
    python3-numpy
    tigervnc-standalone-server
    tigervnc-common
    tigervnc-tools
    dbus-x11
    xauth
    x11-xserver-utils
    fonts-dejavu-core
    fonts-liberation2
    librsvg2-common
    hicolor-icon-theme
  )
  read -ra _de_pkgs <<< "$(get_desktop_packages)"
  packages+=("${_de_pkgs[@]}")

  echo "Installing TigerVNC, $DESKTOP_ENV, and dependencies..."
  apt_install "${packages[@]}" || { echo "Error: Package installation failed." >&2; return 1; }

  configure_localization || return 1
  install_browser || return 1
  setup_tigervnc_config || return 1
  configure_optimizations || return 1
  install_novnc_files || return 1

  case "$resolved_init" in
    systemd)    setup_systemd_services || return 1 ;;
    supervisor) setup_supervisor_services || return 1 ;;
    manual)     echo "Manual init mode selected: skipping service registration." ;;
  esac

  configure_ufw

  if is_truthy "$ENABLE_CADDY"; then
    configure_caddy_reverse_proxy || return 1
  else
    configure_fail2ban
  fi

  if [[ -n "$SAVE_CONFIG_PATH" ]]; then
    save_config_file "$SAVE_CONFIG_PATH"
  fi

  local public_ip final_url
  public_ip="$(detect_public_ip)"
  if is_truthy "$ENABLE_CADDY" && [[ -n "$PROXY_DOMAIN" ]]; then
    final_url="https://$PROXY_DOMAIN/vnc.html?resize=remote&reconnect=true"
  elif [[ "$NOVNC_BIND" == "127.0.0.1" ]]; then
    final_url="http://localhost:${NOVNC_PORT}/vnc.html?resize=remote&reconnect=true"
  else
    final_url="http://${public_ip}:${NOVNC_PORT}/vnc.html?resize=remote&reconnect=true"
  fi

  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    emit_json_install_summary "$final_url" "$resolved_init"
    return 0
  fi

  echo "-----------------------------------------------------------------------------------------"
  echo "Installation complete!"
  echo "  OS:             $(get_os_name)"
  echo "  Init mode:      $resolved_init"
  [[ -n "$PRESET" ]] && echo "  Preset:         $PRESET"
  echo "  VNC user:       $VNC_USER (sudo=$VNC_SUDO)"
  [[ "$GENERATED_LINUX_PASSWORD" == "true" ]] && echo "  Linux password: $LINUX_PASSWORD (auto-generated)"
  [[ "$GENERATED_VNC_PASSWORD" == "true" ]] && echo "  VNC password:   $VNC_PASSWORD (auto-generated)"
  echo "  Desktop:        $DESKTOP_ENV (browser=$INSTALL_BROWSER)"
  echo "  Display:        $VNC_DISPLAY (${VNC_GEOMETRY}x${VNC_DEPTH}, ${VNC_FPS} fps, localhost=$VNC_LOCALHOST, port $VNC_PORT)"
  echo "  noVNC:          $NOVNC_VERSION (websockify $WEBSOCKIFY_VERSION) on ${NOVNC_BIND}:$NOVNC_PORT"
  if [[ -n "$TIMEZONE$KEYBOARD_LAYOUTS$SYSTEM_LOCALE" ]]; then
    echo "  Localization:   tz=${TIMEZONE:-unchanged} locale=${SYSTEM_LOCALE:-unchanged} keyboard=${KEYBOARD_LAYOUTS:-unchanged}"
  fi
  echo "  URL:            $final_url"
  if [[ "$TUNNEL_MODE" != "none" ]]; then
    print_tunnel_instructions "$NOVNC_PORT" "$VNC_USER" "$public_ip"
  elif [[ "$NOVNC_BIND" == "127.0.0.1" && -z "$PROXY_DOMAIN" ]]; then
    echo "  SSH tunnel:     ssh -L ${NOVNC_PORT}:127.0.0.1:${NOVNC_PORT} ${VNC_USER}@${public_ip}"
  fi
  if [[ "$resolved_init" == "supervisor" ]]; then
    echo "  Entrypoint:     $ENTRYPOINT_SCRIPT"
  fi
  echo ""
  print_reproduce_command
  echo "-----------------------------------------------------------------------------------------"
}

change_password() {
  local user_home
  user_home="$(get_user_home "$VNC_USER")"
  if [[ -z "$user_home" || ! -d "$user_home" ]]; then
    echo "Error: User $VNC_USER does not exist." >&2
    return 1
  fi
  if [[ -z "$VNC_PASSWORD" ]]; then
    if is_truthy "$GENERATE_PASSWORD" || [[ "$NON_INTERACTIVE" == "true" ]]; then
      VNC_PASSWORD="$(generate_random_password 8)"
      GENERATED_VNC_PASSWORD="true"
    else
      while true; do
        read -rs -p "New VNC password (6-8 chars): " VNC_PASSWORD
        echo ""
        (( ${#VNC_PASSWORD} >= 6 )) || { echo "Minimum 6 characters."; continue; }
        read -rs -p "Confirm new VNC password: " input
        echo ""
        [[ "$VNC_PASSWORD" == "$input" ]] && break
        echo "Passwords do not match."
      done
    fi
  fi
  local vnc_dir
  vnc_dir="$(get_tigervnc_config_dir "$user_home")"
  mkdir -p "$vnc_dir"
  local tmp_pass
  tmp_pass="$(mktemp)"
  printf '%s\n' "$VNC_PASSWORD" | run_as_user "$VNC_USER" vncpasswd -f > "$tmp_pass" || { rm -f "$tmp_pass"; return 1; }
  install -m 600 -o "$VNC_USER" -g "$VNC_USER" "$tmp_pass" "$vnc_dir/passwd"
  rm -f "$tmp_pass"
  echo "VNC password updated for $VNC_USER ($vnc_dir/passwd)."
  [[ "$GENERATED_VNC_PASSWORD" == "true" ]] && echo "New VNC password: $VNC_PASSWORD"

  if [[ -n "$LINUX_PASSWORD" ]]; then
    printf '%s:%s\n' "$VNC_USER" "$LINUX_PASSWORD" | chpasswd || return 1
    echo "Linux password updated for $VNC_USER."
  fi

  restart_services
}

restart_services() {
  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  if [[ "$resolved_init" == "systemd" ]]; then
    local unit
    for unit in $(systemctl list-units --plain --no-legend --state=loaded 'tigervncserver@*.service' 'novnc*.service' 2>/dev/null | awk '{print $1}'); do
      echo "Restarting $unit..."
      systemctl restart "$unit" || echo "Warning: Failed to restart $unit."
    done
    if [[ -f "$CADDYFILE" ]]; then
      echo "Reloading caddy.service..."
      systemctl reload caddy.service || systemctl restart caddy.service || true
    fi
  elif [[ "$resolved_init" == "supervisor" ]] && command -v supervisorctl >/dev/null 2>&1; then
    echo "Restarting supervisor programs..."
    supervisorctl restart all || true
  else
    echo "Manual init mode: restart VNC/noVNC processes manually."
  fi
}

uninstall_all() {
  if [[ "$NON_INTERACTIVE" != "true" ]]; then
    read -r -p "Remove TigerVNC/noVNC services and configuration for $VNC_USER? (y/N): " input
    [[ "${input,,}" == "y" ]] || { echo "Aborted."; return 0; }
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "DRY RUN: would remove services, $SUPERVISOR_CONF, noVNC files, VNC configs, and Caddyfile."
    return 0
  fi

  if has_systemd; then
    local unit
    for unit in $(systemctl list-units --plain --no-legend --state=loaded 'tigervncserver@*.service' 'novnc*.service' 2>/dev/null | awk '{print $1}'); do
      systemctl stop "$unit" >/dev/null 2>&1 || true
      systemctl disable "$unit" >/dev/null 2>&1 || true
    done
    rm -f /etc/systemd/system/novnc.service /etc/systemd/system/tigervncserver@.service
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi

  if command -v supervisorctl >/dev/null 2>&1 && [[ -f "$SUPERVISOR_CONF" ]]; then
    supervisorctl stop tigervnc novnc caddy >/dev/null 2>&1 || true
    rm -f "$SUPERVISOR_CONF" "$ENTRYPOINT_SCRIPT"
    supervisorctl reread >/dev/null 2>&1 || true
    supervisorctl update >/dev/null 2>&1 || true
  fi

  if [[ -f "$TIGERVNC_USERS_FILE" ]]; then
    sed -i "/^[[:space:]]*${VNC_DISPLAY}=/d" "$TIGERVNC_USERS_FILE"
  fi

  local user_home
  user_home="$(get_user_home "$VNC_USER" || true)"
  if [[ -n "$user_home" ]]; then
    rm -rf "$user_home/noVNC" "$user_home/.vnc" "$user_home/.config/tigervnc"
  fi

  if [[ -f "$CADDYFILE" ]]; then
    rm -f "$CADDYFILE" "$CADDY_LOG_FILE"
    if has_systemd && systemctl is-active --quiet caddy; then
      systemctl stop caddy >/dev/null 2>&1 || true
    fi
  fi

  rm -f "$FAIL2BAN_JAIL" "$FAIL2BAN_CADDY_FILTER" "$OPTIMIZE_SYSCTL" "$OPTIMIZE_JOURNALD"

  if is_truthy "$REMOVE_USER_ON_UNINSTALL" && id -u "$VNC_USER" >/dev/null 2>&1; then
    echo "Removing user $VNC_USER..."
    userdel -r "$VNC_USER" >/dev/null 2>&1 || true
  fi

  if is_truthy "$PURGE_ON_UNINSTALL"; then
    echo "Purging TigerVNC and noVNC helper packages..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get purge -y tigervnc-standalone-server tigervnc-common tigervnc-tools >/dev/null 2>&1 || true
    apt-get autoremove -y >/dev/null 2>&1 || true
  fi

  echo "Uninstall complete."
}

set_display_options() {
  local user_home
  user_home="$(get_user_home "$VNC_USER" || true)"
  if [[ -z "$user_home" || ! -d "$user_home" ]]; then
    echo "Error: User '$VNC_USER' does not exist." >&2
    return 1
  fi

  local vnc_dir
  vnc_dir="$(get_tigervnc_config_dir "$user_home")"
  local cfg_file="$vnc_dir/config"
  if [[ ! -f "$cfg_file" ]]; then
    echo "Error: TigerVNC config not found at $cfg_file." >&2
    return 1
  fi

  if [[ "$NON_INTERACTIVE" != "true" && -z "$SET_GEOMETRY_VAL" && -z "$SET_FPS_VAL" ]]; then
    read -r -p "New resolution (WxH, leave empty to keep current): " SET_GEOMETRY_VAL
    read -r -p "New max FPS (1-60, leave empty to keep current): " SET_FPS_VAL
  fi

  if [[ -z "$SET_GEOMETRY_VAL" && -z "$SET_FPS_VAL" ]]; then
    echo "No display changes specified."
    return 0
  fi

  if [[ -n "$SET_GEOMETRY_VAL" ]]; then
    if ! is_valid_geometry "$SET_GEOMETRY_VAL"; then
      echo "Error: Invalid geometry '$SET_GEOMETRY_VAL' (expected WxH)." >&2
      return 1
    fi
    if grep -q '^geometry=' "$cfg_file"; then
      sed -i "s|^geometry=.*|geometry=$SET_GEOMETRY_VAL|" "$cfg_file"
    else
      echo "geometry=$SET_GEOMETRY_VAL" >> "$cfg_file"
    fi
    echo "Updated geometry=$SET_GEOMETRY_VAL in $cfg_file."
  fi

  if [[ -n "$SET_FPS_VAL" ]]; then
    if ! is_valid_fps "$SET_FPS_VAL"; then
      echo "Error: Invalid FPS '$SET_FPS_VAL' (expected 1..60)." >&2
      return 1
    fi
    if grep -q '^FrameRate=' "$cfg_file"; then
      sed -i "s|^FrameRate=.*|FrameRate=$SET_FPS_VAL|" "$cfg_file"
    else
      echo "FrameRate=$SET_FPS_VAL" >> "$cfg_file"
    fi
    echo "Updated FrameRate=$SET_FPS_VAL in $cfg_file."
  fi

  chown "$VNC_USER:$VNC_USER" "$cfg_file"

  local disp
  disp="$(normalize_display "$VNC_DISPLAY" 2>/dev/null || echo ":1")"
  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  if [[ "$resolved_init" == "systemd" ]]; then
    systemctl restart "tigervncserver@${disp}.service" || return 1
    sleep 2
    systemctl is-active --quiet "tigervncserver@${disp}.service" || {
      echo "Error: tigervncserver@${disp}.service failed to restart." >&2
      return 1
    }
    echo "Restarted tigervncserver@${disp}.service."
  elif [[ "$resolved_init" == "supervisor" ]] && command -v supervisorctl >/dev/null 2>&1; then
    local dnum="${disp#:}"
    if supervisorctl status "tigervnc-${dnum}" >/dev/null 2>&1; then
      supervisorctl restart "tigervnc-${dnum}" || true
    else
      supervisorctl restart tigervnc || true
    fi
  fi
}

list_sessions() {
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    python3 - << 'PY'
import json, os, re, subprocess
sessions = []
users_file = "/etc/tigervnc/vncserver.users"
if os.path.isfile(users_file):
    with open(users_file) as f:
        for line in f:
            m = re.match(r"^\s*(:(\d+))\s*=\s*(\S+)\s*$", line)
            if not m:
                continue
            disp, num, user = m.group(1), int(m.group(2)), m.group(3)
            vnc_svc = f"tigervncserver@{disp}.service"
            state = subprocess.run(["systemctl", "is-active", vnc_svc], capture_output=True, text=True).stdout.strip()
            novnc_svc = "novnc.service" if num == 1 else f"novnc-{num}.service"
            if not os.path.exists(f"/etc/systemd/system/{novnc_svc}"):
                novnc_svc = "novnc.service" if os.path.exists("/etc/systemd/system/novnc.service") else None
            novnc_state = None
            novnc_port = None
            if novnc_svc:
                novnc_state = subprocess.run(["systemctl", "is-active", novnc_svc], capture_output=True, text=True).stdout.strip()
                exec_out = subprocess.run(["systemctl", "show", "-p", "ExecStart", "--value", novnc_svc], capture_output=True, text=True).stdout
                pm = re.search(r"--listen\s+(?:[^\s:;]+:)?(\d+)", exec_out)
                if pm:
                    novnc_port = int(pm.group(1))
            sessions.append({
                "display": disp,
                "user": user,
                "vnc_port": 5900 + num,
                "vnc_state": state,
                "novnc_service": novnc_svc,
                "novnc_port": novnc_port,
                "novnc_state": novnc_state,
            })
print(json.dumps({"sessions": sessions}, indent=2))
PY
    return 0
  fi

  echo "=== Configured VNC Sessions ==="
  if has_systemd && [[ -f "$TIGERVNC_USERS_FILE" ]]; then
    local found=0 line disp num user vstate nsvc nstate nport
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^[[:space:]]*(:([0-9]+))=([^[:space:]]+) ]] || continue
      found=1
      disp="${BASH_REMATCH[1]}"
      num="${BASH_REMATCH[2]}"
      user="${BASH_REMATCH[3]}"
      vstate="$(systemctl is-active "tigervncserver@${disp}.service" 2>/dev/null || echo inactive)"
      nsvc="novnc-${num}.service"
      [[ ! -f "/etc/systemd/system/$nsvc" ]] && nsvc="novnc.service"
      nstate="$(systemctl is-active "$nsvc" 2>/dev/null || echo unknown)"
      nport="$(grep -oE -- '--listen[[:space:]]+[^[:space:]]+' "/etc/systemd/system/$nsvc" 2>/dev/null | awk '{print $2}' | awk -F: '{print $NF}' | head -n 1 || true)"
      printf "  %-5s user=%-12s vnc=%-5s(%-8s)  novnc=%-5s(%-8s, %s)\n" \
        "$disp" "$user" "$((5900 + num))" "$vstate" "${nport:-?}" "$nstate" "$nsvc"
    done < "$TIGERVNC_USERS_FILE"
    (( found == 0 )) && echo "  No sessions found in $TIGERVNC_USERS_FILE."
  elif command -v supervisorctl >/dev/null 2>&1; then
    supervisorctl status 2>/dev/null || echo "  supervisor is not running."
  else
    echo "  No session manager detected."
  fi
}

add_session() {
  local input
  if [[ "$NON_INTERACTIVE" != "true" ]]; then
    read -r -p "Username for new session: " input
    [[ -n "$input" ]] && VNC_USER="$input"
    read -r -p "Display number (e.g. :2): " input
    [[ -n "$input" ]] && VNC_DISPLAY="$input"
    read -r -p "noVNC port for this session (e.g. 6081): " input
    [[ -n "$input" ]] && NOVNC_PORT="$input"
    read -r -p "Resolution (default: $VNC_GEOMETRY): " input
    [[ -n "$input" ]] && VNC_GEOMETRY="$input"
    read -r -p "Bind noVNC to 127.0.0.1 only? (y/N): " input
    [[ "${input,,}" == "y" ]] && NOVNC_BIND="127.0.0.1"
  fi

  if ! VNC_DISPLAY="$(normalize_display "$VNC_DISPLAY")"; then
    echo "Error: Invalid display '$VNC_DISPLAY'." >&2
    return 1
  fi
  local dnum="${VNC_DISPLAY#:}"
  VNC_PORT=$((5900 + dnum))

  if [[ -z "$VNC_PASSWORD" ]]; then
    if is_truthy "$GENERATE_PASSWORD" || [[ "$NON_INTERACTIVE" == "true" ]]; then
      VNC_PASSWORD="$(generate_random_password 8)"
      GENERATED_VNC_PASSWORD="true"
    else
      read -rs -p "VNC password (6-8 chars, empty to auto-generate): " VNC_PASSWORD
      echo ""
      if [[ -z "$VNC_PASSWORD" ]]; then
        VNC_PASSWORD="$(generate_random_password 8)"
        GENERATED_VNC_PASSWORD="true"
      fi
    fi
  fi

  validate_common_settings || return 1
  if [[ -f /etc/tigervnc/vncserver.users ]]; then
    local existing_disp
    existing_disp="$(awk -F= -v u="$VNC_USER" -v d="$VNC_DISPLAY" '
      /^[[:space:]]*#/ || NF<2 { next }
      $2 == u && $1 != d { print $1; exit }
    ' /etc/tigervnc/vncserver.users)"
    if [[ -n "$existing_disp" ]]; then
      echo "Error: User '$VNC_USER' is already assigned to display $existing_disp in /etc/tigervnc/vncserver.users." >&2
      echo "Each TigerVNC user shares one config/passwd file; use a separate Linux user (e.g. --user ${VNC_USER}2)." >&2
      return 1
    fi
  fi
  ensure_vnc_user || return 1
  setup_tigervnc_config || return 1
  configure_optimizations || return 1
  install_novnc_files || return 1

  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  if [[ "$resolved_init" == "systemd" ]]; then
    if [[ -x /usr/libexec/tigervncsession-start && -d /etc/tigervnc ]]; then
      touch "$TIGERVNC_USERS_FILE"
      sed -i "/^[[:space:]]*${VNC_DISPLAY}=/d" "$TIGERVNC_USERS_FILE"
      echo "${VNC_DISPLAY}=${VNC_USER}" >> "$TIGERVNC_USERS_FILE"
    fi
    run_as_user "$VNC_USER" vncserver -kill "$VNC_DISPLAY" >/dev/null 2>&1 || true
    systemctl daemon-reload
    systemctl enable "tigervncserver@${VNC_DISPLAY}.service"
    systemctl restart "tigervncserver@${VNC_DISPLAY}.service"
    sleep 2
    if ! systemctl is-active --quiet "tigervncserver@${VNC_DISPLAY}.service"; then
      echo "Error: tigervncserver@${VNC_DISPLAY}.service failed to start." >&2
      return 1
    fi

    local svc_name="novnc-${dnum}.service"
    local novnc_dir="$VNC_HOME/noVNC"
    local novnc_extra=""
    is_truthy "$OPTIMIZE_SERVER" && novnc_extra=" --heartbeat 30"
    cat << EOF > "/etc/systemd/system/$svc_name"
[Unit]
Description=noVNC Proxy for display ${VNC_DISPLAY} (${VNC_USER})
After=network.target tigervncserver@${VNC_DISPLAY}.service
Wants=tigervncserver@${VNC_DISPLAY}.service

[Service]
Type=simple
User=$VNC_USER
Group=$VNC_USER
WorkingDirectory=$novnc_dir
ExecStart=$novnc_dir/utils/novnc_proxy --vnc localhost:$VNC_PORT --listen ${NOVNC_BIND}:$NOVNC_PORT${novnc_extra}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "$svc_name"
    systemctl restart "$svc_name"
  elif [[ "$resolved_init" == "supervisor" ]]; then
    local novnc_dir="$VNC_HOME/noVNC"
    local novnc_extra=""
    is_truthy "$OPTIMIZE_SERVER" && novnc_extra=" --heartbeat 30"
    cat << EOF > "/etc/supervisor/conf.d/novnc-${dnum}.conf"
[program:tigervnc-${dnum}]
command=/usr/bin/vncserver -fg $VNC_DISPLAY
user=$VNC_USER
directory=$VNC_HOME
environment=HOME="$VNC_HOME",USER="$VNC_USER",LOGNAME="$VNC_USER"
priority=10
autorestart=true
startsecs=3
stopasgroup=true
killasgroup=true
stdout_logfile=/var/log/supervisor/tigervnc-${dnum}.log
stderr_logfile=/var/log/supervisor/tigervnc-${dnum}.err.log

[program:novnc-${dnum}]
command=$novnc_dir/utils/novnc_proxy --vnc localhost:$VNC_PORT --listen ${NOVNC_BIND}:$NOVNC_PORT${novnc_extra}
user=$VNC_USER
directory=$novnc_dir
priority=20
autorestart=true
startsecs=3
stopasgroup=true
killasgroup=true
stdout_logfile=/var/log/supervisor/novnc-${dnum}.log
stderr_logfile=/var/log/supervisor/novnc-${dnum}.err.log
EOF
    if supervisorctl status >/dev/null 2>&1; then
      supervisorctl reread >/dev/null
      supervisorctl update >/dev/null
    fi
  fi

  echo "Session $VNC_DISPLAY added for $VNC_USER (VNC $VNC_PORT, noVNC ${NOVNC_BIND}:$NOVNC_PORT)."
  [[ "$GENERATED_VNC_PASSWORD" == "true" ]] && echo "Generated VNC password: $VNC_PASSWORD"
  echo "URL: http://$(detect_public_ip):${NOVNC_PORT}/vnc.html?resize=remote&reconnect=true"
}

remove_session() {
  local disp="$VNC_DISPLAY"
  if [[ "$NON_INTERACTIVE" != "true" ]]; then
    list_sessions
    read -r -p "Display to remove (e.g. :2): " disp
  fi
  if ! disp="$(normalize_display "$disp")"; then
    echo "Error: Invalid display '$disp'." >&2
    return 1
  fi
  local dnum="${disp#:}"
  if has_systemd; then
    systemctl stop "tigervncserver@${disp}.service" >/dev/null 2>&1 || true
    systemctl disable "tigervncserver@${disp}.service" >/dev/null 2>&1 || true
    if [[ -f "/etc/systemd/system/novnc-${dnum}.service" ]]; then
      systemctl stop "novnc-${dnum}.service" >/dev/null 2>&1 || true
      systemctl disable "novnc-${dnum}.service" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/novnc-${dnum}.service"
    fi
    systemctl daemon-reload
  fi
  if [[ -f "/etc/supervisor/conf.d/novnc-${dnum}.conf" ]]; then
    supervisorctl stop "tigervnc-${dnum}" "novnc-${dnum}" >/dev/null 2>&1 || true
    rm -f "/etc/supervisor/conf.d/novnc-${dnum}.conf"
    supervisorctl reread >/dev/null 2>&1 || true
    supervisorctl update >/dev/null 2>&1 || true
  fi
  [[ -f "$TIGERVNC_USERS_FILE" ]] && sed -i "/^[[:space:]]*${disp}=/d" "$TIGERVNC_USERS_FILE"
  echo "Removed session $disp."
}

manage_sessions_menu() {
  while true; do
    echo ""
    echo "Session management:"
    echo "1) List sessions"
    echo "2) Add session"
    echo "3) Remove session"
    echo "4) Back"
    if ! read -r -p "Enter your choice: " sc; then
      return 0
    fi
    case "$sc" in
      1) list_sessions ;;
      2) add_session ;;
      3) remove_session ;;
      4) return 0 ;;
      *) echo "Invalid choice." ;;
    esac
  done
}

install_with_preset_menu() {
  echo ""
  echo "Select a preset:"
  echo "1) minimal-vps   (xfce4, 1280x800, 127.0.0.1:6080, SSH tunnel, --optimize)"
  echo "2) dev-box       (xfce4, 1920x1080, sudo, firefox, us/ru keyboard, --optimize)"
  echo "3) secure-public (xfce4, 1440x900, Caddy HTTPS + fail2ban + ufw, --optimize)"
  echo "4) docker        (openbox, 1280x800, supervisor, no ufw/fail2ban)"
  echo "5) Cancel"
  if ! read -r -p "Choose preset: " pc; then
    return 0
  fi
  case "$pc" in
    1) PRESET="minimal-vps" ;;
    2) PRESET="dev-box" ;;
    3) PRESET="secure-public" ;;
    4) PRESET="docker" ;;
    5) return 0 ;;
    *) echo "Invalid choice."; return 1 ;;
  esac
  apply_preset "$PRESET" || return 1
  if [[ "$PRESET" == "secure-public" ]]; then
    read -r -p "Domain name for Caddy (e.g. vnc.example.com): " PROXY_DOMAIN
    read -r -p "Use Caddy internal self-signed TLS instead of ACME? (y/N): " input
    [[ "${input,,}" == "y" ]] && SELF_SIGNED_TLS="true"
  fi
  install_vnc_novnc
}

update_novnc_stack() {
  local user_home
  user_home="$(get_user_home "$VNC_USER" || true)"
  if [[ -z "$user_home" || ! -d "$user_home/noVNC/.git" ]]; then
    echo "Error: noVNC installation not found for user '$VNC_USER'." >&2
    return 1
  fi
  VNC_HOME="$user_home"
  echo "Updating noVNC to $NOVNC_VERSION and websockify to $WEBSOCKIFY_VERSION..."
  install_novnc_files || return 1

  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  if [[ "$resolved_init" == "systemd" ]]; then
    local svc
    for svc in $(systemctl list-units --plain --no-legend --state=loaded 'novnc*.service' 2>/dev/null | awk '{print $1}'); do
      echo "Restarting $svc..."
      systemctl restart "$svc" || true
    done
  elif [[ "$resolved_init" == "supervisor" ]] && command -v supervisorctl >/dev/null 2>&1; then
    supervisorctl restart novnc || true
  fi

  echo "Update finished."
}

