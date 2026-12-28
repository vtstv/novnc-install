# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT

main() {
  # Parse --help / --version before requiring root
  local arg
  for arg in "$@"; do
    if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
      print_help
      exit 0
    fi
    if [[ "$arg" == "--version" ]]; then
      echo "novnc-install.sh v${SCRIPT_VERSION}"
      exit 0
    fi
  done

  pre_parse_config_flag "$@"
  if [[ -n "$PRESET" ]]; then
    apply_preset "$PRESET" || exit 1
  fi
  if [[ -n "$CONFIG_FILE" ]]; then
    load_config_file "$CONFIG_FILE" || exit 1
  fi
  apply_env_overrides
  parse_cli_args "$@"

  if [[ "$DRY_RUN" == "true" ]]; then
    validate_common_settings || exit 1
    print_dry_run_plan
    exit 0
  fi

  require_root

  case "$ACTION" in
    "")               main_menu ;;
    install)          install_vnc_novnc ;;
    caddy)            configure_caddy_reverse_proxy ;;
    fix-caddy)        fix_caddy_config ;;
    reinstall-caddy)  reinstall_caddy_reverse_proxy ;;
    list-sessions)    list_sessions ;;
    add-session)      add_session ;;
    remove-session)   remove_session ;;
    set-display)      set_display_options ;;
    status)           show_status ;;
    doctor)           run_doctor ;;
    update)           update_novnc_stack ;;
    restart)          restart_services ;;
    change-password)  change_password ;;
    uninstall)        uninstall_all ;;
    *)
      echo "Error: Unknown action '$ACTION'." >&2
      exit 1
      ;;
  esac
}

main "$@"
