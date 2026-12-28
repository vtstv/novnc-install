# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

run_doctor() {
  local vnc_port_eff="${VNC_PORT:-$((5900 + ${VNC_DISPLAY#:}))}"
  local novnc_port_eff="$NOVNC_PORT"
  local detected_port=""
  if detected_port="$(get_existing_novnc_port 2>/dev/null)"; then
    novnc_port_eff="$detected_port"
  fi

  local domain_eff
  domain_eff="$(get_existing_caddy_domain || true)"

  NOVNC_DOC_VNC_PORT="$vnc_port_eff" \
  NOVNC_DOC_PORT="$novnc_port_eff" \
  NOVNC_DOC_DISPLAY="$VNC_DISPLAY" \
  NOVNC_DOC_DOMAIN="$domain_eff" \
  NOVNC_DOC_FORMAT="$OUTPUT_FORMAT" \
  python3 - << 'PY'
import base64, hashlib, json, os, shutil, socket, subprocess, sys, urllib.request

checks = []
def add(name, ok, detail, critical=True):
    checks.append({"check": name, "status": "ok" if ok else ("fail" if critical else "warn"), "detail": detail})

vnc_port = int(os.environ["NOVNC_DOC_VNC_PORT"])
novnc_port = int(os.environ["NOVNC_DOC_PORT"])
disp = os.environ["NOVNC_DOC_DISPLAY"]
domain = os.environ["NOVNC_DOC_DOMAIN"]
fmt = os.environ["NOVNC_DOC_FORMAT"]

has_systemd = os.path.isdir("/run/systemd/system") and shutil.which("systemctl") is not None
if has_systemd:
    for svc in [f"tigervncserver@{disp}.service", "novnc.service"]:
        if os.path.exists(f"/etc/systemd/system/{svc}") or os.path.exists(f"/lib/systemd/system/{svc}") or os.path.exists(f"/usr/lib/systemd/system/{svc}") or svc.startswith("tigervncserver@"):
            r = subprocess.run(["systemctl", "is-active", svc], capture_output=True, text=True)
            st = r.stdout.strip() or "inactive"
            add(f"service:{svc}", st == "active", st)
    if domain:
        r = subprocess.run(["systemctl", "is-active", "caddy.service"], capture_output=True, text=True)
        add("service:caddy.service", r.stdout.strip() == "active", r.stdout.strip() or "inactive")
elif shutil.which("supervisorctl"):
    r = subprocess.run(["supervisorctl", "status"], capture_output=True, text=True)
    ok = "RUNNING" in r.stdout and "FATAL" not in r.stdout
    add("supervisor", ok, " | ".join(l.strip() for l in r.stdout.splitlines() if l.strip()))

# RFB banner check
try:
    with socket.create_connection(("127.0.0.1", vnc_port), timeout=5) as s:
        banner = s.recv(128).decode("ascii", errors="replace").strip()
        bl_bad = ("too many security failures" in banner.lower()) or ("blacklisted" in banner.lower())
        add("tcp_rfb", banner.startswith("RFB ") and not bl_bad, f"127.0.0.1:{vnc_port} -> {banner}")
except Exception as e:
    add("tcp_rfb", False, f"127.0.0.1:{vnc_port} -> {e}")

# HTTP check
try:
    with urllib.request.urlopen(f"http://127.0.0.1:{novnc_port}/", timeout=5) as resp:
        body = resp.read().decode("utf-8", errors="replace")
        add("novnc_http", resp.status == 200 and "noVNC" in body, f"HTTP {resp.status}")
except Exception as e:
    add("novnc_http", False, str(e))

# WebSocket 101 upgrade check
try:
    with socket.create_connection(("127.0.0.1", novnc_port), timeout=5) as s:
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET /websockify HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{novnc_port}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        ).encode("ascii")
        s.sendall(req)
        resp = s.recv(4096).decode("ascii", errors="replace")
        status_line = resp.splitlines()[0] if resp else ""
        add("novnc_ws", "101" in status_line, status_line)
except Exception as e:
    add("novnc_ws", False, str(e))

# Caddy config check
if domain and shutil.which("caddy"):
    cmd = ["caddy", "validate", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
    if shutil.which("runuser") and subprocess.run(["id", "-u", "caddy"], capture_output=True).returncode == 0:
        cmd = ["runuser", "-u", "caddy", "--"] + cmd
    r = subprocess.run(cmd, capture_output=True, text=True)
    add("caddy_config", r.returncode == 0, "ok" if r.returncode == 0 else r.stderr.strip())

# Disk free check
du = shutil.disk_usage("/")
free_gb = du.free / (1024 ** 3)
add("disk_free", free_gb >= 2.0, f"{free_gb:.1f} GiB free on /", critical=False)

# Journal errors last hour
if has_systemd and shutil.which("journalctl"):
    r = subprocess.run(
        ["journalctl", "-u", f"tigervncserver@{disp}.service", "-u", "novnc.service", "-u", "caddy.service",
         "--since", "1 hour ago", "-p", "err", "--no-pager", "-q"],
        capture_output=True, text=True
    )
    err_lines = [l for l in r.stdout.splitlines() if l.strip()]
    add("journal_errors_1h", len(err_lines) == 0, f"{len(err_lines)} error line(s)", critical=False)

has_fail = any(c["status"] == "fail" for c in checks)
if fmt == "json":
    print(json.dumps({"ok": not has_fail, "checks": checks}, indent=2))
else:
    print("=== Doctor ===")
    for c in checks:
        print(f"  [{c['status'].upper():4s}] {c['check']}: {c['detail']}")
    print("Result:", "FAIL" if has_fail else "OK")
sys.exit(1 if has_fail else 0)
PY
}

show_status() {
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    local novnc_p="${NOVNC_PORT}"
    local dp=""
    dp="$(get_existing_novnc_port 2>/dev/null || true)"
    [[ -n "$dp" ]] && novnc_p="$dp"
    local dom
    dom="$(get_existing_caddy_domain || true)"
    local qs="resize=remote&reconnect=true"
    local url="http://127.0.0.1:${novnc_p}/vnc.html?${qs}"
    [[ -n "$dom" ]] && url="https://${dom}/vnc.html?${qs}"
    NOVNC_ST_OS="$(get_os_name)" \
    NOVNC_ST_INIT="$(resolve_init_mode 2>/dev/null || echo unknown)" \
    NOVNC_ST_VER="$SCRIPT_VERSION" \
    NOVNC_ST_DOMAIN="$dom" \
    NOVNC_ST_URL="$url" \
    NOVNC_ST_PORT="$novnc_p" \
    python3 - << 'PY'
import json, os, shutil, subprocess
svcs = {}
if os.path.isdir("/run/systemd/system") and shutil.which("systemctl"):
    r = subprocess.run(["systemctl", "list-units", "--plain", "--no-legend", "--state=loaded",
                        "tigervncserver@*.service", "novnc*.service", "caddy.service",
                        "fail2ban.service"], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        parts = line.split()
        if parts:
            st = subprocess.run(["systemctl", "is-active", parts[0]], capture_output=True, text=True).stdout.strip()
            svcs[parts[0]] = st
print(json.dumps({
    "version": os.environ["NOVNC_ST_VER"],
    "os": os.environ["NOVNC_ST_OS"],
    "init": os.environ["NOVNC_ST_INIT"],
    "domain": os.environ["NOVNC_ST_DOMAIN"] or None,
    "novnc_port": int(os.environ["NOVNC_ST_PORT"]),
    "url": os.environ["NOVNC_ST_URL"],
    "services": svcs,
}, indent=2))
PY
    return 0
  fi

  echo "=== System ==="
  echo "Script: novnc-install.sh v${SCRIPT_VERSION}"
  echo "OS:     $(get_os_name)"
  echo "Init:   $(resolve_init_mode 2>/dev/null || echo unknown)"
  if command -v Xtigervnc >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
    dpkg-query -W -f='TigerVNC ${Version}\n' tigervnc-standalone-server 2>/dev/null || true
  fi
  if command -v caddy >/dev/null 2>&1; then
    echo "Caddy:  $(caddy version 2>/dev/null | head -n 1 || true)"
  fi
  local user_home
  user_home="$(get_user_home "$VNC_USER" || true)"
  if [[ -n "$user_home" && -d "$user_home/noVNC/.git" ]]; then
    echo "noVNC:  $(run_as_user "$VNC_USER" git -C "$user_home/noVNC" describe --tags 2>/dev/null || echo unknown)"
  fi
  if [[ -n "$user_home" && -d "$user_home/noVNC/utils/websockify/.git" ]]; then
    echo "websockify: $(run_as_user "$VNC_USER" git -C "$user_home/noVNC/utils/websockify" describe --tags 2>/dev/null || echo unknown)"
  fi
  local dom novnc_p dp
  dom="$(get_existing_caddy_domain || true)"
  novnc_p="$NOVNC_PORT"
  dp="$(get_existing_novnc_port 2>/dev/null || true)"
  [[ -n "$dp" ]] && novnc_p="$dp"
  if [[ -n "$dom" ]]; then
    echo "URL:    https://${dom}/vnc.html?resize=remote&reconnect=true"
  else
    echo "URL:    http://localhost:${novnc_p}/vnc.html?resize=remote&reconnect=true"
  fi

  echo ""
  echo "=== Services ==="
  if has_systemd; then
    local unit
    for unit in $(systemctl list-units --plain --no-legend --state=loaded 'tigervncserver@*.service' 'novnc*.service' 'caddy.service' 'fail2ban.service' 2>/dev/null | awk '{print $1}'); do
      printf "  %-32s %s\n" "$unit" "$(systemctl is-active "$unit" 2>/dev/null || true)"
    done
  elif command -v supervisorctl >/dev/null 2>&1; then
    supervisorctl status 2>/dev/null || echo "  supervisor is not running."
  else
    echo "  No active init manager detected."
  fi

  echo ""
  echo "=== Listening Ports ==="
  if command -v ss >/dev/null 2>&1; then
    ss -tlnp 2>/dev/null | grep -E ':(59[0-9]{2}|60[0-9]{2}|80|443)\b' || echo "  No VNC/noVNC/Caddy ports listening."
  fi
}

install_menu() {
  while true; do
    echo ""
    echo "Install:"
    echo "1) Custom options ($DESKTOP_ENV, noVNC $NOVNC_VERSION)"
    echo "2) Preset (minimal-vps / dev-box / secure-public / docker)"
    echo "0) Back"
    if ! read -r -p "Enter your choice: " choice; then
      return 0
    fi
    case "$choice" in
      1) install_vnc_novnc; return $? ;;
      2) install_with_preset_menu; return $? ;;
      0) return 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

caddy_menu() {
  while true; do
    echo ""
    echo "Caddy reverse proxy & HTTPS:"
    echo "1) Configure (automatic HTTPS or internal TLS)"
    echo "2) Validate and reload Caddyfile"
    echo "3) Reinstall Caddyfile"
    echo "0) Back"
    if ! read -r -p "Enter your choice: " choice; then
      return 0
    fi
    case "$choice" in
      1) configure_caddy_reverse_proxy ;;
      2) fix_caddy_config ;;
      3) reinstall_caddy_reverse_proxy ;;
      0) return 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

sessions_settings_menu() {
  while true; do
    echo ""
    echo "Sessions & settings:"
    echo "1) List sessions"
    echo "2) Add session"
    echo "3) Remove session"
    echo "4) Change resolution or FPS"
    echo "5) Change VNC password"
    echo "0) Back"
    if ! read -r -p "Enter your choice: " choice; then
      return 0
    fi
    case "$choice" in
      1) list_sessions ;;
      2) add_session ;;
      3) remove_session ;;
      4) set_display_options ;;
      5) change_password ;;
      0) return 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

diagnostics_menu() {
  while true; do
    echo ""
    echo "Status & diagnostics:"
    echo "1) Service status"
    echo "2) Doctor (full checks)"
    echo "0) Back"
    if ! read -r -p "Enter your choice: " choice; then
      return 0
    fi
    case "$choice" in
      1) show_status ;;
      2) run_doctor ;;
      0) return 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

maintenance_menu() {
  while true; do
    echo ""
    echo "Maintenance:"
    echo "1) Update noVNC and websockify"
    echo "2) Restart services"
    echo "3) Uninstall"
    echo "0) Back"
    if ! read -r -p "Enter your choice: " choice; then
      return 0
    fi
    case "$choice" in
      1) update_novnc_stack ;;
      2) restart_services ;;
      3) uninstall_all ;;
      0) return 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

main_menu() {
  while true; do
    echo ""
    echo "novnc-install.sh v${SCRIPT_VERSION}"
    echo "1) Install (custom or preset)"
    echo "2) Caddy reverse proxy & HTTPS"
    echo "3) Sessions & settings"
    echo "4) Status & diagnostics"
    echo "5) Maintenance (update, restart, uninstall)"
    echo "0) Exit"
    if ! read -r -p "Enter your choice: " choice; then
      echo ""
      exit 0
    fi

    case "$choice" in
      1) install_menu ;;
      2) caddy_menu ;;
      3) sessions_settings_menu ;;
      4) diagnostics_menu ;;
      5) maintenance_menu ;;
      0) exit 0 ;;
      *) echo "Invalid choice, please try again." ;;
    esac
  done
}

