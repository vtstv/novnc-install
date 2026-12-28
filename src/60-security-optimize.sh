# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

configure_ufw() {
  if ! is_truthy "$CONFIGURE_UFW"; then
    return 0
  fi
  if ! command -v ufw >/dev/null 2>&1; then
    echo "ufw is not installed; skipping local firewall rules."
    return 0
  fi
  if [[ "$NOVNC_BIND" != "127.0.0.1" && "$NOVNC_BIND" != "localhost" ]]; then
    ufw allow "${NOVNC_PORT}/tcp" >/dev/null || echo "Warning: Failed to add ufw rule for port $NOVNC_PORT."
  fi
  if ! is_truthy "$VNC_LOCALHOST"; then
    ufw allow "${VNC_PORT}/tcp" >/dev/null || echo "Warning: Failed to add ufw rule for port $VNC_PORT."
  fi
}

configure_optimizations() {
  if ! is_truthy "$OPTIMIZE_SERVER"; then
    return 0
  fi

  echo "Applying optional server and VNC optimizations..."

  # 1. Disable XFCE compositor and screen lockers inside VNC session for smoother rendering
  if [[ "$DESKTOP_ENV" == "xfce4" && -n "${VNC_HOME:-}" ]]; then
    local xfconf_dir="$VNC_HOME/.config/xfce4/xfconf/xfce-perchannel-xml"
    mkdir -p "$xfconf_dir"
    if [[ ! -f "$xfconf_dir/xfwm4.xml" ]]; then
      cat << 'EOF' > "$xfconf_dir/xfwm4.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
  </property>
</channel>
EOF
      chown -R "$VNC_USER:$VNC_USER" "$VNC_HOME/.config"
    fi

    local autostart_dir="$VNC_HOME/.config/autostart"
    mkdir -p "$autostart_dir"
    local entry
    for entry in xfce4-screensaver light-locker xfce4-power-manager blueman print-applet tracker-miner-fs-3; do
      cat << EOF > "$autostart_dir/${entry}.desktop"
[Desktop Entry]
Type=Application
Name=$entry
Hidden=true
EOF
    done
    chown -R "$VNC_USER:$VNC_USER" "$autostart_dir"
  fi

  # 2. Create a safe swapfile on low-memory hosts without existing swap
  local mem_mb free_mb active_swap swap_mb=0
  mem_mb="$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)"
  free_mb="$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
  active_swap="$(swapon --show --noheadings 2>/dev/null || true)"
  if [[ -z "$active_swap" && ! -f /swapfile && "$mem_mb" -le 8192 ]]; then
    if (( free_mb >= 8192 )); then
      swap_mb=2048
    elif (( free_mb >= 4096 )); then
      swap_mb=1024
    fi
    if (( swap_mb > 0 )); then
      echo "Creating ${swap_mb}M swapfile..."
      if (fallocate -l "${swap_mb}M" /swapfile || dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" status=none) &&
         chmod 600 /swapfile &&
         mkswap /swapfile >/dev/null &&
         swapon /swapfile; then
        grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
      else
        echo "Warning: Could not enable /swapfile (may not be supported on this filesystem/container)." >&2
        rm -f /swapfile
      fi
    else
      echo "Skipping swapfile creation (only ${free_mb}M free on /)."
    fi
  fi

  # 3. Kernel sysctl tuning (memory, inotify, TCP keepalive/buffers, BBR when supported)
  if [[ -w /proc/sys/vm/swappiness ]]; then
    mkdir -p /etc/sysctl.d
    {
      echo "vm.swappiness=10"
      echo "vm.vfs_cache_pressure=50"
      echo "vm.dirty_ratio=10"
      echo "vm.dirty_background_ratio=5"
      echo "fs.inotify.max_user_watches=524288"
      echo "net.ipv4.tcp_keepalive_time=60"
      echo "net.ipv4.tcp_keepalive_intvl=10"
      echo "net.ipv4.tcp_keepalive_probes=6"
      echo "net.core.rmem_max=16777216"
      echo "net.core.wmem_max=16777216"
      modprobe tcp_bbr >/dev/null 2>&1 || true
      if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]] &&
         grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
        echo "net.core.default_qdisc=fq"
        echo "net.ipv4.tcp_congestion_control=bbr"
      fi
    } > "$OPTIMIZE_SYSCTL"
    sysctl -p "$OPTIMIZE_SYSCTL" >/dev/null 2>&1 || echo "Warning: Some sysctl parameters could not be applied."
  fi

  # 4. Cap systemd journal size
  if has_systemd; then
    mkdir -p /etc/systemd/journald.conf.d
    cat << 'EOF' > "$OPTIMIZE_JOURNALD"
[Journal]
SystemMaxUse=200M
MaxRetentionSec=14day
EOF
    systemctl restart systemd-journald >/dev/null 2>&1 || true
  fi

  # 5. Hypervisor guest agent (only on real VMs, not containers)
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    local virt
    virt="$(systemd-detect-virt 2>/dev/null || echo none)"
    case "$virt" in
      vmware)
        echo "Detected VMware; ensuring open-vm-tools is installed..."
        apt_update_once && apt_install open-vm-tools || true
        ;;
      kvm|qemu)
        echo "Detected KVM/QEMU; ensuring qemu-guest-agent is installed..."
        apt_update_once && apt_install qemu-guest-agent || true
        ;;
    esac
  fi

  apt-get clean >/dev/null 2>&1 || true
}

configure_fail2ban() {
  if ! is_truthy "$INSTALL_FAIL2BAN"; then
    return 0
  fi
  echo "Installing and configuring fail2ban..."
  apt_update_once && apt_install fail2ban || {
    echo "Warning: Failed to install fail2ban." >&2
    return 0
  }
  mkdir -p /etc/fail2ban/jail.d
  local backend="auto"
  has_systemd && backend="systemd"
  : > "$FAIL2BAN_JAIL"
  if command -v sshd >/dev/null 2>&1; then
    cat << EOF >> "$FAIL2BAN_JAIL"
[sshd]
enabled = true
backend = $backend
EOF
  fi
  if [[ -f "$CADDYFILE" && -n "$AUTH_USER" ]]; then
    mkdir -p /etc/fail2ban/filter.d
    cat << 'EOF' > "$FAIL2BAN_CADDY_FILTER"
[Definition]
datepattern = "ts":{EPOCH}
failregex = ^.*"remote_ip":"<HOST>".*"Authorization":\["REDACTED"\].*"status":401.*$
ignoreregex = "uri":"/(?:app|core|vendor)/|"uri":"[^"?]*\.(?:css|js|svg|png|jpe?g|gif|ico|woff2?|ttf|oga|mp3|map|json)(?:\?[^"]*)?"
EOF
    cat << EOF >> "$FAIL2BAN_JAIL"
[caddy-auth]
enabled = true
backend = auto
port = http,https
filter = caddy-auth
logpath = $CADDY_LOG_FILE
ignoreip = 127.0.0.1/8 ::1
findtime = 5m
maxretry = 10
bantime = 15m
EOF
  fi
  if has_systemd; then
    systemctl enable fail2ban >/dev/null 2>&1 || true
    systemctl restart fail2ban >/dev/null 2>&1 || echo "Warning: fail2ban service failed to start."
  fi
}

