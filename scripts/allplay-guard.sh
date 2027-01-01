#!/bin/bash
# AllPlay guard: keep AllPlay wireless CarPlay alive across car sleep/wake and MCU reboot.
# Runs as PlaidBox L4 companion service "revive.allplay-guard" (auto-started/healed by
# PlaidBox on boot and S3 resume). Loop:
#   1. ensure /tmp/allplay-tesla deploy exists (extract from persistent tar after reboot)
#   2. keep phone pairing state on persistent /home storage (bind mount)
#   3. make sure "allplay" is linked in every runit run-mode dir (incl. PlaidBox shadows)
#   4. start allplay via restart_media.sh once system radios are ready and it is not running
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
APP_ID=revive.allplay-guard
SVC_DIR=/run/appstore/services/$APP_ID
LOG=/home/tesla/allplay-guard.log
BASE=/tmp/allplay-tesla
DEPLOY=/home/tesla/car-menu/allplay-tesla-deploy.tar.gz
PSTATE=/home/tesla/allplay-state/phone-state
SV=/run/allplay-tesla/sv/allplay
RSV=/run/runit/runsvdir

log() { echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null; }
trim_log() {
    local n
    n=$(wc -c < "$LOG" 2>/dev/null || echo 0)
    if [ "${n:-0}" -gt 200000 ]; then
        tail -400 "$LOG" > "$LOG.tmp" 2>/dev/null && cat "$LOG.tmp" > "$LOG" 2>/dev/null
        rm -f "$LOG.tmp"
    fi
}

ensure_deploy() {
    [ -x "$BASE/bin/allplay-rootd" ] && return 0
    [ -f "$DEPLOY" ] || { log "deploy tar missing: $DEPLOY"; return 1; }
    log "extracting $DEPLOY -> /tmp"
    ( cd /tmp && tar xzf "$DEPLOY" ) 2>>"$LOG"
    [ -x "$BASE/bin/allplay-rootd" ]
}

ensure_phone_state() {
    mkdir -p /home/tesla/allplay-state "$PSTATE" 2>/dev/null
    chown tesla:tesla /home/tesla/allplay-state "$PSTATE" 2>/dev/null
    chmod 700 "$PSTATE" 2>/dev/null
    [ -d "$BASE" ] || return 0
    mkdir -p "$BASE/phone-state" 2>/dev/null
    # First run: migrate existing /tmp pairing state to persistent storage
    if [ -z "$(ls -A "$PSTATE" 2>/dev/null)" ] && [ -n "$(ls -A "$BASE/phone-state" 2>/dev/null)" ]; then
        cp -a "$BASE/phone-state/." "$PSTATE/" 2>>"$LOG"
        chown -R tesla:tesla "$PSTATE" 2>/dev/null
        log "phone-state migrated to persistent storage"
    fi
    if ! grep -q " $BASE/phone-state " /proc/self/mountinfo 2>/dev/null; then
        mount --bind "$PSTATE" "$BASE/phone-state" 2>>"$LOG" || true
    fi
}

ensure_links() {
    local d cur
    if [ -d "$SV" ]; then
        # PlaidBox shadow modes: add allplay so runlevel switches (sentry/lowpower/...) keep it
        for d in /run/appstore/run-modes/*/; do
            [ -d "$d" ] || continue
            [ -L "$d/allplay" ] || [ -e "$d/allplay" ] || ln -sfn "$SV" "$d/allplay" 2>/dev/null
        done
    fi
    if [ -d /run/appstore/sv/plaidbox ]; then
        # AllPlay shadow modes: keep plaidbox so PlaidBox survives if AllPlay relinks
        for d in /run/allplay-tesla/run-modes/*/; do
            [ -d "$d" ] || continue
            [ -L "$d/plaidbox" ] || [ -e "$d/plaidbox" ] || ln -sfn /run/appstore/sv/plaidbox "$d/plaidbox" 2>/dev/null
        done
    fi
    # Fallback: current resolves to some other dir (e.g. stock /etc/sv/run-modes)
    cur=$(readlink -f "$RSV/current" 2>/dev/null)
    if [ -n "$cur" ] && [ -d "$cur" ] && [ -d "$SV" ] && [ ! -e "$cur/allplay" ] && [ ! -L "$cur/allplay" ]; then
        ln -sfn "$SV" "$cur/allplay" 2>/dev/null
    fi
}

service_running() {
    # Note: this firmware's pgrep -x does not match comm reliably; use runit status instead.
    if command -v sv >/dev/null 2>&1; then
        sv status "$SV" 2>/dev/null | grep -q '^run:'
    else
        grep -qx 'allplay-rootd' /proc/[0-9]*/comm 2>/dev/null
    fi
}

system_ready() {
    [ -e /sys/class/bluetooth/hci0 ] || return 1
    dbus-send --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus.NameHasOwner string:org.bluez 2>/dev/null | grep -q 'boolean true' || return 1
    dbus-send --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus.NameHasOwner string:fi.w1.wpa_supplicant1 2>/dev/null | grep -q 'boolean true' || return 1
    return 0
}

start_allplay() {
    log "allplay not running; starting via restart_media.sh"
    ( cd /tmp && timeout 120 sh "$BASE/restart_media.sh" ) >>"$LOG" 2>&1
    log "restart_media rc=$?"
}

mkdir -p "$SVC_DIR" 2>/dev/null
echo $$ > "$SVC_DIR/service.pid" 2>/dev/null
log "guard started pid=$$"
last_try=0
while true; do
    printf '{"app_id":"%s","pid":%d,"ts":%d}\n' "$APP_ID" "$$" "$(date +%s)" \
        > "$SVC_DIR/heartbeat.json.tmp.$$" 2>/dev/null \
        && mv -f "$SVC_DIR/heartbeat.json.tmp.$$" "$SVC_DIR/heartbeat.json" 2>/dev/null
    trim_log
    if ensure_deploy; then
        ensure_phone_state
        ensure_links
        if ! service_running; then
            now=$(date +%s)
            if [ $((now - last_try)) -ge 10 ] && system_ready; then
                last_try=$now
                start_allplay
                ensure_links
            fi
        fi
    fi
    sleep 2
done
