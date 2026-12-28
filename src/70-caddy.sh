# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

install_caddy() {
  if command -v caddy >/dev/null 2>&1; then
    if caddy_uses_basic_auth_underscore; then
      return 0
    fi
  fi
  echo "Installing Caddy from official repository..."
  apt_update_once || return 1
  apt_install debian-keyring debian-archive-keyring apt-transport-https curl gnupg >/dev/null 2>&1 || true
  if curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg &&
     curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list; then
    chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
    APT_UPDATED="false"
    if apt_update_once && apt_install caddy; then
      return 0
    fi
  fi
  echo "Warning: Official Caddy repo unavailable; falling back to distribution caddy package." >&2
  apt_update_once && apt_install caddy
}

write_caddyfile() {
  local domain="$1"
  local novnc_port="$2"
  local auth_block="$3"
  local allow_block="$4"
  local tls_block=""
  local global_lines=""
  local global_block=""
  local log_block=""

  if [[ "$domain" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    global_lines+="    default_sni $domain"$'\n'
  fi

  if is_truthy "$SELF_SIGNED_TLS"; then
    global_lines+="    skip_install_trust"$'\n'
    tls_block=$'\n    tls internal'
  else
    local email="${ACME_EMAIL:-admin@$domain}"
    global_lines+="    email $email"$'\n'
  fi

  if [[ -n "$global_lines" ]]; then
    global_block="{
${global_lines}}

"
  fi

  if is_truthy "$INSTALL_FAIL2BAN" && [[ -n "$AUTH_USER" ]]; then
    mkdir -p "$(dirname "$CADDY_LOG_FILE")"
    touch "$CADDY_LOG_FILE"
    if id -u caddy >/dev/null 2>&1; then
      chown caddy:caddy "$(dirname "$CADDY_LOG_FILE")" "$CADDY_LOG_FILE"
    fi
    chmod 640 "$CADDY_LOG_FILE"
    log_block="
    log {
        output file $CADDY_LOG_FILE {
            roll_size 10mb
            roll_keep 5
        }
    }"
  fi

  mkdir -p "$(dirname "$CADDYFILE")"
  cat << EOF > "$CADDYFILE"
${global_block}${domain} {${tls_block}
    encode zstd gzip

    header {
        X-Content-Type-Options "nosniff"
        Referrer-Policy "same-origin"
        -Server
    }
${allow_block}${auth_block}${log_block}
    reverse_proxy 127.0.0.1:$novnc_port
}
EOF
  if command -v caddy >/dev/null 2>&1; then
    caddy fmt --overwrite "$CADDYFILE" >/dev/null 2>&1 || true
  fi
  if id -u caddy >/dev/null 2>&1; then
    chown root:caddy "$CADDYFILE"
    chmod 640 "$CADDYFILE"
  else
    chmod 640 "$CADDYFILE"
  fi
}

validate_caddyfile() {
  if id -u caddy >/dev/null 2>&1 && command -v runuser >/dev/null 2>&1; then
    runuser -u caddy -- caddy validate --config "$CADDYFILE" --adapter caddyfile
  else
    caddy validate --config "$CADDYFILE" --adapter caddyfile
  fi
}

configure_caddy_reverse_proxy() {
  local input=""
  local existing_port=""
  if existing_port="$(get_existing_novnc_port)"; then
    if [[ -z "${ENV_OVERRIDES[NOVNC_PORT]:-}" && "$ACTION" != "install" ]]; then
      NOVNC_PORT="$existing_port"
    fi
  fi
  if ! is_valid_port "$NOVNC_PORT"; then
    NOVNC_PORT="6080"
  fi

  if [[ "$NON_INTERACTIVE" != "true" && -z "$PROXY_DOMAIN" ]]; then
    local default_domain
    default_domain="$(get_existing_caddy_domain || true)"
    while true; do
      if [[ -n "$default_domain" ]]; then
        read -r -p "Domain name for Caddy (default: $default_domain): " input
        PROXY_DOMAIN="${input:-$default_domain}"
      else
        read -r -p "Domain name for Caddy (e.g., vnc.example.com): " PROXY_DOMAIN
      fi
      is_valid_domain "$PROXY_DOMAIN" && break
      echo "Invalid domain name."
    done
  fi
  if [[ -z "$PROXY_DOMAIN" ]] || ! is_valid_domain "$PROXY_DOMAIN"; then
    echo "Error: Valid PROXY_DOMAIN (--domain) is required for Caddy setup." >&2
    return 1
  fi

  if [[ "$NON_INTERACTIVE" != "true" && -z "$AUTH_USER" ]]; then
    read -r -p "Enable HTTP Basic Authentication in Caddy? (y/N): " input
    if [[ "${input,,}" == "y" ]]; then
      read -r -p "Basic Auth username: " AUTH_USER
    fi
  fi

  if [[ -n "$AUTH_USER" && -z "$AUTH_PASSWORD" ]]; then
    if [[ "$NON_INTERACTIVE" == "true" ]]; then
      AUTH_PASSWORD="$(generate_random_password 16)"
      GENERATED_AUTH_PASSWORD="true"
    else
      while true; do
        read -rs -p "Basic Auth password (empty to auto-generate): " AUTH_PASSWORD
        echo ""
        if [[ -z "$AUTH_PASSWORD" ]]; then
          AUTH_PASSWORD="$(generate_random_password 16)"
          GENERATED_AUTH_PASSWORD="true"
          break
        fi
        read -rs -p "Confirm Basic Auth password: " input
        echo ""
        [[ "$AUTH_PASSWORD" == "$input" ]] && break
        echo "Passwords do not match."
      done
    fi
  fi

  if [[ "$NON_INTERACTIVE" != "true" && -z "$ACME_EMAIL" ]] && ! is_truthy "$SELF_SIGNED_TLS"; then
    read -r -p "Email for ACME HTTPS certificate notifications (default: admin@$PROXY_DOMAIN): " input
    ACME_EMAIL="${input:-admin@$PROXY_DOMAIN}"
  fi

  install_caddy || {
    echo "Error: Failed to install Caddy." >&2
    return 1
  }

  local auth_block=""
  if [[ -n "$AUTH_USER" ]]; then
    local directive="basic_auth"
    caddy_uses_basic_auth_underscore || directive="basicauth"
    local auth_hash
    if caddy hash-password --help 2>&1 | grep -q -- '--bcrypt-cost'; then
      auth_hash="$(printf '%s\n' "$AUTH_PASSWORD" | caddy hash-password --algorithm bcrypt --bcrypt-cost 10)" || {
        echo "Error: Failed to hash Caddy Basic Auth password." >&2
        return 1
      }
    else
      auth_hash="$(printf '%s\n' "$AUTH_PASSWORD" | caddy hash-password)" || {
        echo "Error: Failed to hash Caddy Basic Auth password." >&2
        return 1
      }
    fi
    auth_block="
    $directive {
        $AUTH_USER $auth_hash
    }"
  fi

  local allow_block=""
  if [[ -n "$CADDY_ALLOW_IPS" ]]; then
    local cidrs_spaced=""
    local entry
    IFS=',' read -ra _cidrs <<< "$CADDY_ALLOW_IPS"
    for entry in "${_cidrs[@]}"; do
      entry="${entry#"${entry%%[![:space:]]*}"}"
      entry="${entry%"${entry##*[![:space:]]}"}"
      [[ -n "$entry" ]] && cidrs_spaced+=" $entry"
    done
    if [[ -n "$cidrs_spaced" ]]; then
      allow_block="
    @blocked not remote_ip${cidrs_spaced}
    respond @blocked \"Forbidden\" 403"
    fi
  fi

  echo "Writing Caddyfile for $PROXY_DOMAIN -> 127.0.0.1:$NOVNC_PORT..."
  write_caddyfile "$PROXY_DOMAIN" "$NOVNC_PORT" "$auth_block" "$allow_block"

  if ! validate_caddyfile; then
    echo "Error: Caddyfile validation failed." >&2
    return 1
  fi

  local resolved_init
  resolved_init="$(resolve_init_mode)" || return 1
  if [[ "$resolved_init" == "systemd" ]]; then
    systemctl enable caddy
    if systemctl is-active --quiet caddy; then
      systemctl reload caddy || systemctl restart caddy
    else
      systemctl start caddy
    fi
  elif [[ "$resolved_init" == "supervisor" ]]; then
    VNC_HOME="$(get_user_home "$VNC_USER")"
    if [[ -n "$VNC_HOME" ]]; then
      write_supervisor_config "true"
      if supervisorctl status >/dev/null 2>&1; then
        supervisorctl reread >/dev/null
        supervisorctl update >/dev/null
        supervisorctl restart caddy >/dev/null 2>&1 || true
      fi
    fi
  fi

  if is_truthy "$CONFIGURE_UFW" && command -v ufw >/dev/null 2>&1; then
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow 443/tcp >/dev/null 2>&1 || true
    ufw allow 443/udp >/dev/null 2>&1 || true
  fi

  configure_fail2ban

  echo "-----------------------------------------------------------------------------------------"
  echo "Caddy reverse proxy configured!"
  echo "  URL:          https://$PROXY_DOMAIN/vnc.html?resize=remote&reconnect=true"
  echo "  TLS:          $(if is_truthy "$SELF_SIGNED_TLS"; then echo 'internal (self-signed)'; else echo 'automatic ACME (Let'\''s Encrypt / ZeroSSL)'; fi)"
  if [[ -n "$AUTH_USER" ]]; then
    echo "  Basic Auth:   $AUTH_USER"
    [[ "$GENERATED_AUTH_PASSWORD" == "true" ]] && echo "  Auth pass:    $AUTH_PASSWORD (auto-generated)"
  fi
  [[ -n "$CADDY_ALLOW_IPS" ]] && echo "  IP allowlist: $CADDY_ALLOW_IPS"
  echo "-----------------------------------------------------------------------------------------"
}

fix_caddy_config() {
  echo "Validating and reloading Caddyfile..."
  if [[ ! -f "$CADDYFILE" ]]; then
    echo "Error: $CADDYFILE does not exist. Run --caddy first." >&2
    return 1
  fi
  if ! validate_caddyfile; then
    echo "Error: Caddyfile validation failed." >&2
    return 1
  fi
  if has_systemd; then
    if systemctl is-active --quiet caddy; then
      systemctl reload caddy || systemctl restart caddy
    else
      systemctl start caddy
    fi
  elif command -v caddy >/dev/null 2>&1; then
    caddy reload --config "$CADDYFILE" --adapter caddyfile >/dev/null 2>&1 || true
  fi
  echo "Caddyfile validation and reload successful."
}

reinstall_caddy_reverse_proxy() {
  local target_domain="${PROXY_DOMAIN:-$(get_existing_caddy_domain || true)}"
  if [[ "$NON_INTERACTIVE" != "true" && -z "$PROXY_DOMAIN" ]]; then
    read -r -p "Domain to remove and reconfigure (default: ${target_domain:-none}): " input
    target_domain="${input:-$target_domain}"
  fi
  if has_systemd && systemctl is-active --quiet caddy; then
    systemctl stop caddy
  fi
  rm -f "$CADDYFILE"
  [[ -n "$target_domain" ]] && PROXY_DOMAIN="$target_domain"
  configure_caddy_reverse_proxy
}

