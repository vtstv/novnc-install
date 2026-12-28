# novnc-install

Installer and lifecycle script for TigerVNC, a lightweight desktop environment, noVNC, and an optional Caddy reverse proxy on Debian, Ubuntu, and Kali Linux.

Supports interactive menus, CLI flags, environment variables, and configuration files. Works on standard systemd hosts and on plain containers using `supervisor`.

## Requirements

- Debian 12/13, Ubuntu 24.04/26.04, or Kali Linux (x86_64/arm64)
- Root or `sudo` privileges
- Internet access for `apt` packages and cloning `noVNC`/`websockify`

Tested on Ubuntu 24.04.5 LTS, Ubuntu 26.04.1 LTS, and Debian 13 (trixie) in Docker with `systemd`, on plain Ubuntu 26.04 without `systemd` (`supervisor`), and on a VMware Ubuntu 24.04.3 LTS server including reboot persistence and live desktop rendering.

## Quick start

Download the latest single-file release with `curl`:

```bash
curl -fsSLO https://github.com/vtstv/novnc-install/releases/latest/download/novnc-install.sh
chmod +x novnc-install.sh
sudo ./novnc-install.sh
```

Optionally verify the SHA-256 checksum before running:

```bash
curl -fsSLO https://github.com/vtstv/novnc-install/releases/latest/download/novnc-install.sh.sha256
sha256sum -c novnc-install.sh.sha256
```

Running without action flags opens the interactive menu. Any flags, environment variables, or `--config` values passed on startup are pre-filled as defaults.

## Non-interactive usage

Run a headless install with defaults and a random VNC password:

```bash
sudo ./novnc-install.sh --install --yes --geometry 1920x1080 --generate-password
```

Install with XFCE4, Russian/English keyboard switching, timezone, and a local Caddy HTTPS proxy with internal TLS and Basic Auth:

```bash
sudo ./novnc-install.sh --install --yes \
  --user dev --sudo \
  --geometry 1440x900 --depth 24 --fps 30 \
  --desktop xfce4 --browser firefox \
  --timezone Europe/Berlin --keyboard us,ru --locale en_US.UTF-8 \
  --domain vnc.local.test --self-signed --auth-user admin \
  --save-config ./used.env
```

Run a preset (`minimal-vps`, `dev-box`, `secure-public`, or `docker`):

```bash
sudo ./novnc-install.sh --install --preset minimal-vps --yes
sudo ./novnc-install.sh --install --preset dev-box --yes --output json
```

Run diagnostics, update noVNC/websockify, adjust display settings, or manage extra sessions:

```bash
sudo ./novnc-install.sh --doctor --user desktop
sudo ./novnc-install.sh --update --user desktop
sudo ./novnc-install.sh --set-geometry 1920x1080 --set-fps 25 --user desktop
sudo ./novnc-install.sh --list-sessions
sudo ./novnc-install.sh --add-session --user user2 --display :2 --port 6081 --yes
sudo ./novnc-install.sh --remove-session --display :2 --yes
```

Preview resolved settings without changing the system:

```bash
sudo ./novnc-install.sh --install --config ./config.env --dry-run
```

For the full list of flags, run:

```bash
./novnc-install.sh --help
```

## Configuration file

Copy [config.env.example](config.env.example) to `config.env`, adjust values, and run:

```bash
sudo ./novnc-install.sh --install --config ./config.env --yes
```

Precedence from lowest to highest:

1. Built-in defaults
2. `--preset NAME`
3. `--config FILE` (parsed as `KEY=VALUE` without executing shell code)
4. Environment variables
5. CLI flags

By default, `--save-config` omits plaintext passwords. Pass `--save-secrets` only if you want passwords written to the saved file (created with mode `600`).

## Main options

| Area | Flags | Default |
| --- | --- | --- |
| Actions | `--install`, `--caddy`, `--fix-caddy`, `--reinstall-caddy`, `--list-sessions`, `--add-session`, `--remove-session`, `--set-geometry`, `--set-fps`, `--status`, `--doctor`/`--check`, `--update`, `--restart`, `--change-password`, `--uninstall` | Interactive menu |
| Presets | `--preset` (`minimal-vps`, `dev-box`, `secure-public`, `docker`) | None |
| User and auth | `--user`, `--password`, `--password-file`, `--generate-password`, `--linux-password`, `--sudo` | `vncuser`, sudo `false` |
| Display and VNC | `--display`, `--vnc-port`, `--geometry`, `--depth`, `--fps`, `--vnc-localhost`, `--clipboard` | `:1`, `1280x800`, `24`, `30`, localhost `true`, clipboard `true` |
| noVNC | `--port`, `--bind`, `--novnc-version`, `--websockify-version` | `6080`, `0.0.0.0` (`127.0.0.1` with Caddy/tunnel), `v1.7.0`, `v0.13.0` |
| Desktop and apps | `--desktop` (`xfce4`, `mate`, `lxqt`, `openbox`), `--goodies`, `--browser` (`none`, `firefox`, `chromium`), `--audio` | `xfce4`, `false`, `none`, `false` |
| Localization | `--timezone`, `--keyboard`, `--keyboard-toggle`, `--locale` | Unchanged |
| Caddy and HTTPS | `--caddy`, `--domain`, `--email`, `--self-signed`, `--auth-user`, `--auth-password`, `--allow-ip` | Disabled |
| Security and runtime | `--ufw`, `--fail2ban`, `--optimize`, `--tunnel` (`none`, `ssh`, `tailscale`, `cloudflared`), `--init` (`auto`, `systemd`, `supervisor`, `manual`), `--output` (`text`, `json`) | ufw `true`, fail2ban `false`, optimize `false`, tunnel `none`, init `auto`, output `text` |

## Example

Kali Linux running in AWS:

<img src="https://github.com/user-attachments/assets/895f3f5d-1def-42a8-a056-596769f37418" style="width:80%;">

## Notes

- TigerVNC 1.15+ (Debian 13, Ubuntu 26.04) stores per-user files in `~/.config/tigervnc`; older releases (Ubuntu 24.04) use `~/.vnc`. The script detects which path to use automatically and creates `~/.config` beforehand to avoid the migration failure in TigerVNC 1.15.
- On Ubuntu, `firefox` in `apt` is a snap transitional package. When `--browser firefox` is requested, the script configures Mozilla's official `apt` repository instead. For `chromium`, if only a snap stub is available in `apt`, the script skips it with a warning.
- Caddy handles automatic HTTPS (Let's Encrypt / ZeroSSL), certificate renewal, WebSocket proxying, compression (`zstd` / `gzip`), IP allowlists, and bcrypt HTTP Basic Auth (`basic_auth` on Caddy 2.8+, `basicauth` on older distro packages) without `certbot` or `cron`. On Debian/Ubuntu, the script installs Caddy from the official Cloudsmith repository and falls back to the distribution package if unavailable.
- Standard VNC authentication uses at most the first 8 characters of the password. Put noVNC behind Caddy with HTTPS, Basic Auth, or an IP allowlist, or access it through an SSH/Tailscale/Cloudflare tunnel.
- `--optimize` tunes the server and VNC session: disables XFCE compositing, sets `NO_AT_BRIDGE=1`, hides unnecessary autostart entries (`xfce4-screensaver`, `light-locker`, `xfce4-power-manager`, `blueman`, `print-applet`, `tracker-miner-fs-3`), adds `--heartbeat 30` to `novnc_proxy`, caps `journald` at 200 MB, creates a swapfile (1 GB or 2 GB) when RAM is 8 GB or less with enough free disk, applies `sysctl` tuning (`vm.swappiness=10`, `fs.inotify.max_user_watches=524288`, TCP keepalive/buffers, and BBR when supported), and installs `open-vm-tools` or `qemu-guest-agent` on VMware or KVM/QEMU.
- In non-systemd containers, `--init auto` selects `supervisor`, writes `/etc/supervisor/conf.d/novnc.conf`, and generates `/usr/local/bin/novnc-entrypoint.sh`.

## Development

Source code is split into modules under `src/`. The root `novnc-install.sh` is a lightweight launcher that loads `src/*.sh` when running directly from a clone. The standalone single-file `novnc-install.sh` is built into `dist/` (ignored by git) and attached to each GitHub Release with a SHA-256 checksum file.

Run directly from a clone:

```bash
git clone https://github.com/vtstv/novnc-install.git
cd novnc-install
chmod +x novnc-install.sh
sudo ./novnc-install.sh
```

Build the standalone release bundle:

```bash
chmod +x scripts/build.sh
./scripts/build.sh
./scripts/build.sh --check
```

## License

MIT. See [LICENSE](LICENSE).
