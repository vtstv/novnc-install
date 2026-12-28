# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

install_novnc_files() {
  local novnc_dir="$VNC_HOME/noVNC"
  local websockify_dir="$novnc_dir/utils/websockify"

  if [[ ! -d "$novnc_dir/.git" ]]; then
    echo "Cloning noVNC ($NOVNC_VERSION)..."
    run_as_user "$VNC_USER" git clone --depth 1 --branch "$NOVNC_VERSION" https://github.com/novnc/noVNC.git "$novnc_dir" || {
      echo "Error: Failed to clone noVNC $NOVNC_VERSION." >&2
      return 1
    }
  else
    echo "Updating existing noVNC checkout at $novnc_dir to $NOVNC_VERSION..."
    run_as_user "$VNC_USER" git -C "$novnc_dir" fetch --depth 1 origin tag "$NOVNC_VERSION" &&
      run_as_user "$VNC_USER" git -C "$novnc_dir" checkout -f "$NOVNC_VERSION" ||
      echo "Warning: Could not update existing noVNC repo; keeping current files."
  fi

  if [[ ! -d "$websockify_dir/.git" ]]; then
    echo "Cloning websockify ($WEBSOCKIFY_VERSION) into $websockify_dir..."
    run_as_user "$VNC_USER" git clone --depth 1 --branch "$WEBSOCKIFY_VERSION" https://github.com/novnc/websockify.git "$websockify_dir" || {
      echo "Error: Failed to clone websockify $WEBSOCKIFY_VERSION." >&2
      return 1
    }
  else
    echo "Updating existing websockify checkout at $websockify_dir to $WEBSOCKIFY_VERSION..."
    run_as_user "$VNC_USER" git -C "$websockify_dir" fetch --depth 1 origin tag "$WEBSOCKIFY_VERSION" &&
      run_as_user "$VNC_USER" git -C "$websockify_dir" checkout -f "$WEBSOCKIFY_VERSION" ||
      echo "Warning: Could not update existing websockify repo; keeping current files."
  fi

  ln -sf "$novnc_dir/vnc.html" "$novnc_dir/index.html"
  chown -h "$VNC_USER:$VNC_USER" "$novnc_dir/index.html"
}

setup_systemd_services() {
  local localhost_val="yes"
  is_truthy "$VNC_LOCALHOST" || localhost_val="no"

  local native_unit=""
  if [[ -f /usr/lib/systemd/system/tigervncserver@.service ]]; then
    native_unit="/usr/lib/systemd/system/tigervncserver@.service"
  elif [[ -f /lib/systemd/system/tigervncserver@.service ]]; then
    native_unit="/lib/systemd/system/tigervncserver@.service"
  fi

  if [[ -n "$native_unit" && -x /usr/libexec/tigervncsession-start && -d /etc/tigervnc ]]; then
    echo "Configuring distribution TigerVNC systemd service..."
    rm -f /etc/systemd/system/tigervncserver@.service
    touch "$TIGERVNC_USERS_FILE"
    sed -i "/^[[:space:]]*${VNC_DISPLAY}=/d" "$TIGERVNC_USERS_FILE"
    echo "${VNC_DISPLAY}=${VNC_USER}" >> "$TIGERVNC_USERS_FILE"
  else
    echo "Creating TigerVNC systemd template service..."
    cat << EOF > /etc/systemd/system/tigervncserver@.service
[Unit]
Description=TigerVNC Server on display %i
After=syslog.target network.target

[Service]
Type=forking
User=$VNC_USER
Group=$VNC_USER
WorkingDirectory=$VNC_HOME
Environment=HOME=$VNC_HOME
Environment=USER=$VNC_USER
ExecStartPre=-/usr/bin/vncserver -kill %i
ExecStart=/usr/bin/vncserver -depth $VNC_DEPTH -geometry $VNC_GEOMETRY -localhost $localhost_val %i
ExecStop=/usr/bin/vncserver -kill %i

[Install]
WantedBy=multi-user.target
EOF
  fi

  run_as_user "$VNC_USER" vncserver -kill "$VNC_DISPLAY" >/dev/null 2>&1 || true

  systemctl daemon-reload
  systemctl enable "tigervncserver@${VNC_DISPLAY}.service"
  if ! systemctl restart "tigervncserver@${VNC_DISPLAY}.service"; then
    echo "Error: Failed to start tigervncserver@${VNC_DISPLAY}.service." >&2
    systemctl status --no-pager "tigervncserver@${VNC_DISPLAY}.service" || true
    return 1
  fi
  sleep 2
  if ! systemctl is-active --quiet "tigervncserver@${VNC_DISPLAY}.service"; then
    echo "Error: tigervncserver@${VNC_DISPLAY}.service exited unexpectedly." >&2
    systemctl status --no-pager "tigervncserver@${VNC_DISPLAY}.service" || true
    return 1
  fi

  local novnc_dir="$VNC_HOME/noVNC"
  local novnc_extra=""
  if is_truthy "$OPTIMIZE_SERVER"; then
    novnc_extra=" --heartbeat 30"
  fi
  echo "Creating noVNC systemd service..."
  cat << EOF > /etc/systemd/system/novnc.service
[Unit]
Description=noVNC WebSocket Proxy Server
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
  systemctl enable novnc.service
  if ! systemctl restart novnc.service; then
    echo "Error: Failed to start novnc.service." >&2
    systemctl status --no-pager novnc.service || true
    return 1
  fi
}

write_supervisor_config() {
  local include_caddy="${1:-false}"
  local novnc_dir="$VNC_HOME/noVNC"
  local novnc_extra=""
  if is_truthy "$OPTIMIZE_SERVER"; then
    novnc_extra=" --heartbeat 30"
  fi
  mkdir -p /etc/supervisor/conf.d /var/log/supervisor

  cat << EOF > "$SUPERVISOR_CONF"
[program:tigervnc]
command=/usr/bin/vncserver -fg $VNC_DISPLAY
user=$VNC_USER
directory=$VNC_HOME
environment=HOME="$VNC_HOME",USER="$VNC_USER",LOGNAME="$VNC_USER"
priority=10
autorestart=true
startsecs=3
stopasgroup=true
killasgroup=true
stdout_logfile=/var/log/supervisor/tigervnc.log
stderr_logfile=/var/log/supervisor/tigervnc.err.log

[program:novnc]
command=$novnc_dir/utils/novnc_proxy --vnc localhost:$VNC_PORT --listen ${NOVNC_BIND}:$NOVNC_PORT${novnc_extra}
user=$VNC_USER
directory=$novnc_dir
priority=20
autorestart=true
startsecs=3
stopasgroup=true
killasgroup=true
stdout_logfile=/var/log/supervisor/novnc.log
stderr_logfile=/var/log/supervisor/novnc.err.log
EOF

  if [[ "$include_caddy" == "true" ]]; then
    cat << EOF >> "$SUPERVISOR_CONF"

[program:caddy]
command=/usr/bin/caddy run --config $CADDYFILE --adapter caddyfile
priority=30
autorestart=true
stdout_logfile=/var/log/supervisor/caddy.log
stderr_logfile=/var/log/supervisor/caddy.err.log
EOF
  fi

  cat << EOF > "$ENTRYPOINT_SCRIPT"
#!/usr/bin/env bash
set -e
mkdir -p /tmp/.X11-unix /var/log/supervisor /var/run
chmod 1777 /tmp/.X11-unix
rm -f /tmp/.X${VNC_DISPLAY#:}-lock "/tmp/.X11-unix/X${VNC_DISPLAY#:}"
exec /usr/bin/supervisord -n -c /etc/supervisor/supervisord.conf
EOF
  chmod 755 "$ENTRYPOINT_SCRIPT"
}

setup_supervisor_services() {
  echo "Installing supervisor (non-systemd runtime)..."
  apt_install supervisor || return 1

  mkdir -p /tmp/.X11-unix
  chmod 1777 /tmp/.X11-unix

  local include_caddy="false"
  if [[ -f "$CADDYFILE" ]]; then
    include_caddy="true"
  fi
  write_supervisor_config "$include_caddy"

  run_as_user "$VNC_USER" vncserver -kill "$VNC_DISPLAY" >/dev/null 2>&1 || true

  if supervisorctl status >/dev/null 2>&1; then
    supervisorctl reread >/dev/null
    supervisorctl update >/dev/null
    supervisorctl restart tigervnc novnc >/dev/null
  else
    nohup /usr/bin/supervisord -n -c /etc/supervisor/supervisord.conf \
      >/var/log/supervisor/supervisord.log 2>&1 &
    local i
    for (( i=0; i<20; i++ )); do
      supervisorctl status >/dev/null 2>&1 && break
      sleep 0.5
    done
  fi
  sleep 2
}

