#!/usr/bin/env bash
set -Eeuo pipefail
SELF="$0"
ETC=/etc/auditbeat
DATA=/var/lib/auditbeat
LOG=/var/log/auditbeat
SHARE=/usr/share/auditbeat
UNIT=/etc/systemd/system/auditbeat.service
TMP=""
die(){ echo "[auditbeat][ERROR] $*" >&2; exit 1; }
log(){ echo "[auditbeat] $*"; }
cleanup(){ [[ -z "$TMP" || ! -d "$TMP" ]] || rm -rf -- "$TMP"; }
trap cleanup EXIT
usage(){
  cat <<'EOF'
Archinfra Auditbeat offline installer
  package.run help|version|verify|status
  package.run unpack [--dest DIR]
  package.run install [--auditd-mode auto|multicast|unicast] [--force-config] [--no-start]
  package.run uninstall [--purge]
auto selects multicast if auditd.service is active/enabled, otherwise unicast.
Multicast uses host auditd rules. Unicast makes Auditbeat own the kernel audit socket.
The installer never stops or disables host auditd automatically.
EOF
}
payload_line(){ awk '$0=="__PAYLOAD_BELOW__"{print NR+1;found=1;exit} END{if(!found)exit 1}' "$SELF"; }
extract(){
  local dest="$1" line
  mkdir -p "$dest"
  line="$(payload_line)" || die "payload marker missing"
  tail -n +"$line" "$SELF" | tar -xz -C "$dest"
}
value(){
  local found
  found="$(grep -Eo "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$1" | head -n 1 || true)"
  [[ -n "$found" ]] || return 1
  printf '%s\n' "$found" | sed -E 's/^[^:]*:[[:space:]]*"([^"]*)".*/\1/'
}
verify_payload(){
  local p="$1" v out
  [[ -x "$p/bin/auditbeat" && -s "$p/manifest.json" && -s "$p/share/upstream/LICENSE.txt" ]] || die "invalid package payload"
  v="$(value "$p/manifest.json" auditbeat_version)"
  out="$("$p/bin/auditbeat" version 2>&1 || true)"
  echo "$out" | grep -F "$v" >/dev/null || die "Auditbeat binary version mismatch"
}
require_root(){ [[ "$(id -u)" == 0 ]] || die "run as root"; }
host_arch(){ case "$(uname -m)" in x86_64) echo amd64 ;; aarch64) echo arm64 ;; *) echo unsupported ;; esac; }
temp_extract(){ TMP="$(mktemp -d /tmp/sec-agent-auditbeat.XXXXXX)"; extract "$TMP/payload"; verify_payload "$TMP/payload"; }

ACTION=help
if (($#)); then ACTION="$1"; shift; fi
case "$ACTION" in
  help|-h|--help) usage ;;
  version)
    temp_extract
    echo "sec-agent-auditbeat $(value "$TMP/payload/manifest.json" package_version) ($(value "$TMP/payload/manifest.json" architecture))"
    "$TMP/payload/bin/auditbeat" version
    ;;
  verify) temp_extract; log "package payload verified"; cat "$TMP/payload/manifest.json" ;;
  unpack)
    DEST=./auditbeat-unpacked
    while (($#)); do case "$1" in --dest) [[ $# -ge 2 ]] || die "missing --dest"; DEST="$2"; shift 2 ;; *) die "unknown unpack option: $1" ;; esac; done
    extract "$DEST"; verify_payload "$DEST"; log "extracted to $DEST"
    ;;
  install)
    MODE=auto; FORCE=0; NO_START=0
    while (($#)); do
      case "$1" in
        --auditd-mode) [[ $# -ge 2 ]] || die "missing --auditd-mode"; MODE="$2"; shift 2 ;;
        --force-config) FORCE=1; shift ;;
        --no-start) NO_START=1; shift ;;
        *) die "unknown install option: $1" ;;
      esac
    done
    require_root
    command -v systemctl >/dev/null || die "systemd/systemctl is required"
    temp_extract
    P="$TMP/payload"
    [[ "$(value "$P/manifest.json" architecture)" == "$(host_arch)" ]] || die "package architecture mismatch"
    if [[ "$MODE" == auto ]]; then
      if systemctl is-active --quiet auditd.service 2>/dev/null || systemctl is-enabled --quiet auditd.service 2>/dev/null; then MODE=multicast; else MODE=unicast; fi
    fi
    [[ "$MODE" == multicast || "$MODE" == unicast ]] || die "invalid auditd mode"
    if [[ "$MODE" == unicast ]] && { systemctl is-active --quiet auditd.service 2>/dev/null || systemctl is-enabled --quiet auditd.service 2>/dev/null; }; then die "auditd.service is active/enabled; stop and disable it or use multicast"; fi
    if [[ "$MODE" == multicast ]] && ! systemctl is-active --quiet auditd.service 2>/dev/null; then echo "[auditbeat][WARN] auditd is not active; multicast mode does not load rules" >&2; fi

    # Check retained configuration before changing the installed binary or unit.
    if [[ -f "$ETC/auditbeat.yml" && "$FORCE" == 0 ]]; then
      OLD_MODE="$(cat "$ETC/auditbeat.mode" 2>/dev/null || true)"
      [[ -z "$OLD_MODE" || "$OLD_MODE" == "$MODE" ]] || die "existing config mode differs; review before using --force-config"
      if [[ "$(value "$P/manifest.json" distribution)" == oss ]]; then
        # Let Auditbeat normalize YAML (including quoted and inline mappings).
        # Never log the exported configuration, which could contain credentials.
        if ! "$P/bin/auditbeat" export config -c "$ETC/auditbeat.yml" \
          --path.home "$P" --path.config "$ETC" --path.data "$DATA" --path.logs "$TMP/logs" |
          awk '/^[[:space:]]*(-[[:space:]]+)?module:[[:space:]]+system[[:space:]]*$/ {found=1}
               END {if (found) {print "OSS does not include the system module." > "/dev/stderr"; exit 1}}'; then
          die "Cannot reuse $ETC/auditbeat.yml with OSS. Review the config, remove any system module or use the default distribution. --force-config replaces managed files."
        fi
      fi
    fi

    install -d -m 0755 /usr/bin "$ETC" "$ETC/audit.rules.d" "$DATA" "$LOG" "$SHARE" /usr/share/doc/sec-agent-auditbeat /usr/share/auditbeat/share/auditd /usr/share/auditbeat/examples
    install -m 0755 "$P/bin/auditbeat" /usr/bin/auditbeat
    install -m 0644 "$P/manifest.json" "$SHARE/manifest.json"
    [[ ! -f "$P/fields.yml" ]] || install -m 0644 "$P/fields.yml" "$SHARE/fields.yml"
    [[ ! -f "$P/auditbeat.reference.yml" ]] || install -m 0644 "$P/auditbeat.reference.yml" "$SHARE/auditbeat.reference.yml"
    install -m 0644 "$P/share/upstream/"* /usr/share/doc/sec-agent-auditbeat/
    install -m 0644 "$P/share/auditd/10-archinfra.rules" /usr/share/auditbeat/share/auditd/
    install -m 0644 "$P/examples/90-network-connect.conf.example" /usr/share/auditbeat/examples/
    install -m 0644 "$P/docs/INSTALL.md" /usr/share/doc/sec-agent-auditbeat/INSTALL.md

    if [[ -f "$ETC/auditbeat.yml" && "$FORCE" == 0 ]]; then
      log "preserving existing $ETC/auditbeat.yml"
    else
      if [[ -f "$ETC/auditbeat.yml" ]]; then cp -a "$ETC/auditbeat.yml" "$ETC/auditbeat.yml.bak.$(date +%Y%m%d%H%M%S)"; fi
      install -m 0640 "$P/config/auditbeat-$MODE.yml" "$ETC/auditbeat.yml"
      echo "$MODE" > "$ETC/auditbeat.mode"; chmod 0640 "$ETC/auditbeat.mode"
    fi
    if [[ ! -f "$ETC/auditbeat.env" ]]; then
      cat > "$ETC/auditbeat.env" <<'ENV'
AUDITBEAT_ES_HOST=http://127.0.0.1:9200
AUDITBEAT_ES_USERNAME=
AUDITBEAT_ES_PASSWORD=
AUDITBEAT_ENVIRONMENT=unknown
ENV
      chmod 0600 "$ETC/auditbeat.env"
    fi
    if [[ "$MODE" == unicast && ( ! -f "$ETC/audit.rules.d/10-archinfra-base.conf" || "$FORCE" == 1 ) ]]; then
      if [[ -f "$ETC/audit.rules.d/10-archinfra-base.conf" ]]; then cp -a "$ETC/audit.rules.d/10-archinfra-base.conf" "$ETC/audit.rules.d/10-archinfra-base.conf.bak.$(date +%Y%m%d%H%M%S)"; fi
      install -m 0640 "$P/config/audit.rules.d/10-archinfra-base.conf" "$ETC/audit.rules.d/10-archinfra-base.conf"
    fi
    chmod 0750 "$DATA" "$LOG"
    install -m 0644 "$P/systemd/auditbeat.service" "$UNIT"
    systemctl daemon-reload
    /usr/bin/auditbeat test config -e -c "$ETC/auditbeat.yml" --path.home "$SHARE" --path.config "$ETC" --path.data "$DATA" --path.logs "$LOG" || die "Auditbeat config validation failed"
    systemctl enable auditbeat.service
    if [[ "$NO_START" == 0 ]]; then
      systemctl restart auditbeat.service
      # Type=simple can report active before the modules finish initializing.
      START_PID="$(systemctl show -p MainPID --value auditbeat.service)"
      # Cover the upstream default random module startup delay of up to 10s.
      for ((i=0; i<12; i++)); do
        sleep 1
        [[ "$START_PID" =~ ^[1-9][0-9]*$ ]] &&
          systemctl is-active --quiet auditbeat.service &&
          [[ "$(systemctl show -p MainPID --value auditbeat.service)" == "$START_PID" ]] ||
          die "Auditbeat stopped or restarted during startup; inspect journalctl -u auditbeat"
      done
    fi
    log "installed in $MODE mode; config=$ETC/auditbeat.yml"
    ;;
  status)
    command -v systemctl >/dev/null || die "systemctl unavailable"
    systemctl --no-pager --full status auditbeat.service || true
    ;;
  uninstall)
    require_root
    command -v systemctl >/dev/null || die "systemctl unavailable"
    PURGE=0
    while (($#)); do case "$1" in --purge) PURGE=1; shift ;; *) die "unknown uninstall option: $1" ;; esac; done
    systemctl disable --now auditbeat.service 2>/dev/null || true
    rm -f "$UNIT" /usr/bin/auditbeat
    rm -rf /usr/share/auditbeat /usr/share/doc/sec-agent-auditbeat
    systemctl daemon-reload
    if [[ "$PURGE" == 1 ]]; then rm -rf "$ETC" "$DATA" "$LOG"; fi
    log "uninstalled; purge=$PURGE"
    ;;
  *) usage; die "unknown command: $ACTION" ;;
esac
exit 0
__PAYLOAD_BELOW__
