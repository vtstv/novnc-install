# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

ensure_vnc_user() {
  if ! id -u "$VNC_USER" >/dev/null 2>&1; then
    echo "Creating user $VNC_USER..."
    if ! useradd -m -s /bin/bash "$VNC_USER"; then
      echo "Error: Failed to create user $VNC_USER." >&2
      return 1
    fi
    if [[ -n "$LINUX_PASSWORD" ]]; then
      printf '%s:%s\n' "$VNC_USER" "$LINUX_PASSWORD" | chpasswd || return 1
    elif [[ "$NON_INTERACTIVE" == "true" ]]; then
      if is_truthy "$VNC_SUDO"; then
        LINUX_PASSWORD="$(generate_random_password 16)"
        GENERATED_LINUX_PASSWORD="true"
        printf '%s:%s\n' "$VNC_USER" "$LINUX_PASSWORD" | chpasswd || return 1
      fi
    else
      read -r -p "Set a Linux login password for $VNC_USER now? (y/N): " input
      if [[ "${input,,}" == "y" ]]; then
        while ! passwd "$VNC_USER"; do
          echo "Password setup failed, try again."
        done
      fi
    fi
  elif [[ -n "$LINUX_PASSWORD" ]]; then
    printf '%s:%s\n' "$VNC_USER" "$LINUX_PASSWORD" | chpasswd || return 1
  fi

  if is_truthy "$VNC_SUDO"; then
    getent group sudo >/dev/null 2>&1 || groupadd sudo
    usermod -aG sudo "$VNC_USER"
  fi

  VNC_HOME="$(get_user_home "$VNC_USER")"
  if [[ -z "$VNC_HOME" || ! -d "$VNC_HOME" ]]; then
    echo "Error: Home directory for $VNC_USER not found." >&2
    return 1
  fi
}

configure_localization() {
  if [[ -n "$TIMEZONE" ]]; then
    echo "Setting timezone to $TIMEZONE..."
    if [[ ! -f "/usr/share/zoneinfo/$TIMEZONE" ]]; then
      apt_update_once && apt_install tzdata || return 1
    fi
    if [[ ! -f "/usr/share/zoneinfo/$TIMEZONE" ]]; then
      echo "Error: Unknown TIMEZONE '$TIMEZONE' (not found in /usr/share/zoneinfo)." >&2
      return 1
    fi
    if has_systemd && command -v timedatectl >/dev/null 2>&1; then
      timedatectl set-timezone "$TIMEZONE" >/dev/null 2>&1 || {
        ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
        echo "$TIMEZONE" > /etc/timezone
      }
    else
      ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
      echo "$TIMEZONE" > /etc/timezone
    fi
  fi

  if [[ -n "$SYSTEM_LOCALE" ]]; then
    echo "Configuring locale $SYSTEM_LOCALE..."
    apt_update_once && apt_install locales || return 1
    if grep -qE "^#?[[:space:]]*${SYSTEM_LOCALE}[[:space:]]+" /etc/locale.gen; then
      sed -i -E "s|^#?[[:space:]]*(${SYSTEM_LOCALE}[[:space:]]+.*)|\1|" /etc/locale.gen
    else
      echo "${SYSTEM_LOCALE} UTF-8" >> /etc/locale.gen
    fi
    locale-gen "$SYSTEM_LOCALE" || locale-gen
    printf 'LANG=%s\n' "$SYSTEM_LOCALE" > /etc/default/locale
  fi

  if [[ -n "$KEYBOARD_LAYOUTS" ]]; then
    echo "Configuring keyboard layouts: $KEYBOARD_LAYOUTS..."
    mkdir -p /etc/default
    local xkb_opts=""
    if [[ "$KEYBOARD_LAYOUTS" == *,* && -n "$KEYBOARD_TOGGLE" ]]; then
      xkb_opts="$KEYBOARD_TOGGLE"
    fi
    cat << EOF > /etc/default/keyboard
XKBMODEL="pc105"
XKBLAYOUT="$KEYBOARD_LAYOUTS"
XKBVARIANT=""
XKBOPTIONS="$xkb_opts"
BACKSPACE="guess"
EOF
  fi
}

install_browser() {
  case "$INSTALL_BROWSER" in
    none) return 0 ;;
    firefox)
      echo "Installing Firefox..."
      if ! is_apt_snap_stub "firefox-esr"; then
        apt_install firefox-esr
        return $?
      fi
      if ! is_apt_snap_stub "firefox"; then
        apt_install firefox
        return $?
      fi
      # Ubuntu ships Firefox as a snap stub; use Mozilla's official apt repository
      echo "Ubuntu firefox package is a snap stub; adding Mozilla apt repository..."
      install -d -m 0755 /etc/apt/keyrings
      if curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg -o /etc/apt/keyrings/packages.mozilla.org.asc; then
        echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
          > /etc/apt/sources.list.d/mozilla.list
        cat << 'EOF' > /etc/apt/preferences.d/mozilla
Package: *
Pin: origin packages.mozilla.org
Pin-Priority: 1000
EOF
        APT_UPDATED="false"
        apt_update_once && apt_install firefox
      else
        echo "Warning: Could not configure Mozilla apt repository; skipping Firefox." >&2
      fi
      ;;
    chromium)
      echo "Installing Chromium..."
      if ! is_apt_snap_stub "chromium"; then
        apt_install chromium
        return $?
      fi
      if ! is_apt_snap_stub "chromium-browser"; then
        apt_install chromium-browser
        return $?
      fi
      echo "Warning: Only a snap stub for Chromium is available in apt on this distro; skipping Chromium." >&2
      ;;
  esac
}

setup_tigervnc_config() {
  local vnc_dir
  vnc_dir="$(get_tigervnc_config_dir "$VNC_HOME")"
  local parent_dir
  parent_dir="$(dirname "$vnc_dir")"
  if [[ "$parent_dir" != "$VNC_HOME" && ! -d "$parent_dir" ]]; then
    mkdir -p "$parent_dir"
    chown "$VNC_USER:$VNC_USER" "$parent_dir"
  fi
  mkdir -p "$vnc_dir"
  chown "$VNC_USER:$VNC_USER" "$vnc_dir"
  chmod 700 "$vnc_dir"

  echo "Setting up VNC password..."
  local tmp_pass
  tmp_pass="$(mktemp)"
  if ! printf '%s\n' "$VNC_PASSWORD" | run_as_user "$VNC_USER" vncpasswd -f > "$tmp_pass"; then
    rm -f "$tmp_pass"
    echo "Error: Failed to generate VNC password file." >&2
    return 1
  fi
  install -m 600 -o "$VNC_USER" -g "$VNC_USER" "$tmp_pass" "$vnc_dir/passwd"
  rm -f "$tmp_pass"

  local localhost_val="yes"
  is_truthy "$VNC_LOCALHOST" || localhost_val="no"

  local cut_val="1"
  is_truthy "$VNC_CLIPBOARD" || cut_val="0"

  local blacklist_line=""
  [[ "$localhost_val" == "yes" ]] && blacklist_line=$'\nUseBlacklist=0'

  echo "Writing TigerVNC config ($vnc_dir/config)..."
  cat << EOF > "$vnc_dir/config"
geometry=$VNC_GEOMETRY
depth=$VNC_DEPTH
localhost=$localhost_val
rfbport=$VNC_PORT
FrameRate=$VNC_FPS
AcceptCutText=$cut_val
SendCutText=$cut_val${blacklist_line}
EOF
  chown "$VNC_USER:$VNC_USER" "$vnc_dir/config"
  chmod 644 "$vnc_dir/config"

  local de_exec
  de_exec="$(get_desktop_exec_line)"

  local xkb_line=""
  if [[ -n "$KEYBOARD_LAYOUTS" ]]; then
    local xkb_opts=""
    if [[ "$KEYBOARD_LAYOUTS" == *,* && -n "$KEYBOARD_TOGGLE" ]]; then
      xkb_opts=" -option $KEYBOARD_TOGGLE"
    fi
    xkb_line="command -v setxkbmap >/dev/null 2>&1 && setxkbmap -layout $KEYBOARD_LAYOUTS$xkb_opts &"
  fi

  local locale_line=""
  if [[ -n "$SYSTEM_LOCALE" ]]; then
    locale_line="export LANG=$SYSTEM_LOCALE"
  fi

  local dpms_line=""
  local optimize_env_line=""
  if is_truthy "$OPTIMIZE_SERVER"; then
    dpms_line="command -v xset >/dev/null 2>&1 && xset s off -dpms s noblank &"
    optimize_env_line="export NO_AT_BRIDGE=1"
  fi

  echo "Writing VNC startup script ($vnc_dir/xstartup)..."
  cat << EOF > "$vnc_dir/xstartup"
#!/bin/bash
[ -f "\$HOME/.Xresources" ] && xrdb "\$HOME/.Xresources"
export XKL_XMODMAP_DISABLE=1
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
${optimize_env_line}
${locale_line}
${xkb_line}
${dpms_line}
${de_exec}
EOF
  chown "$VNC_USER:$VNC_USER" "$vnc_dir/xstartup"
  chmod 755 "$vnc_dir/xstartup"
}

