#!/system/bin/sh
# post-fs-data.sh: sync crash-disabled state back to KernelSU module dir,
# handle user re-enable recovery, collect crash forensics, and mirror logs.
# Never blocks boot or performs long waits.

MODDIR="${0%/*}"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
DISABLE_MARKER="$STAGE_DIR/disabled"
DISABLE_SYNCED="$STAGE_DIR/disabled_synced"
LOAD_GUARD="$STAGE_DIR/load_in_progress"
INTERRUPTED_GUARD="$STAGE_DIR/last_interrupted_guard"
REENABLE_MARKER="$STAGE_DIR/reenable_pending_boot_id"
STAGE_CRASH_LOG="$STAGE_DIR/crash-evidence.log"
STAGE_PREV_CRASH_LOG="$STAGE_DIR/crash-evidence.prev.log"
MOD_CRASH_LOG="$MODDIR/crash-evidence.log"
MOD_PREV_CRASH_LOG="$MODDIR/crash-evidence.prev.log"
LOG_FILE="$MODDIR/post-fs-data.log"
PREV_LOG="$MODDIR/post-fs-data.prev.log"
KSUD="/data/adb/ksu/bin/ksud"

[ -f "$LOG_FILE" ] && mv -f "$LOG_FILE" "$PREV_LOG" 2>/dev/null

log_msg() {
    echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) gt7pro_scx[post-fs-data]: $*" >> "$LOG_FILE" 2>/dev/null
}

MOD_VERSION=""
if [ -f "$MODDIR/module.prop" ]; then
    MOD_VERSION="$(tr -d '\r' < "$MODDIR/module.prop" 2>/dev/null | sed -n 's/^version=//p' | head -n 1)"
fi

BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
log_msg "start moddir=$MODDIR version=${MOD_VERSION:-unknown} boot_id=${BOOT_ID:-unknown}"

[ -f "$STAGE_DIR/boot.log" ] && cp -f "$STAGE_DIR/boot.log" "$MODDIR/boot.log" 2>/dev/null
[ -f "$STAGE_DIR/boot.prev.log" ] && cp -f "$STAGE_DIR/boot.prev.log" "$MODDIR/boot.prev.log" 2>/dev/null

REENABLE_BOOT=0

read_conf_val() {
    CONF_VAL="$(tr -d '\r' < "$1" 2>/dev/null \
        | sed -n "s/^[[:space:]]*$2=[[:space:]]*//p" \
        | tail -n 1 \
        | sed -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]*$//')"
    case "$CONF_VAL" in
        \"*\") CONF_VAL="${CONF_VAL#\"}"; CONF_VAL="${CONF_VAL%\"}" ;;
        \'*\') CONF_VAL="${CONF_VAL#\'}"; CONF_VAL="${CONF_VAL%\'}" ;;
    esac
}

collect_and_mirror_crash_evidence() {
    _reason="$1"
    [ -f "$DISABLE_MARKER" ] && cp -f "$DISABLE_MARKER" "$MODDIR/disabled" 2>/dev/null && chmod 0644 "$MODDIR/disabled" 2>/dev/null
    [ -f "$INTERRUPTED_GUARD" ] && cp -f "$INTERRUPTED_GUARD" "$MODDIR/last_interrupted_guard" 2>/dev/null && chmod 0644 "$MODDIR/last_interrupted_guard" 2>/dev/null

    [ -f "$MOD_CRASH_LOG" ] && mv -f "$MOD_CRASH_LOG" "$MOD_PREV_CRASH_LOG" 2>/dev/null
    {
        if [ -f "$STAGE_CRASH_LOG" ]; then
            cat "$STAGE_CRASH_LOG" 2>/dev/null
            echo ""
        fi
        echo "=== gt7pro_scx[post-fs-data] crash forensics ==="
        echo "trigger=$_reason"
        echo "moddir=$MODDIR"
        echo "version=${MOD_VERSION:-unknown}"
        echo "boot_id=${BOOT_ID:-unknown}"
        echo "ro.boot.bootreason=$(getprop ro.boot.bootreason 2>/dev/null)"
        echo "sys.boot.reason=$(getprop sys.boot.reason 2>/dev/null)"
        if [ -f "$DISABLE_MARKER" ]; then
            echo "--- disabled ---"
            cat "$DISABLE_MARKER" 2>/dev/null
        fi
        if [ -f "$INTERRUPTED_GUARD" ]; then
            echo "--- last_interrupted_guard ---"
            cat "$INTERRUPTED_GUARD" 2>/dev/null
        fi
        _pstore_found=0
        for _pf in /sys/fs/pstore/console-ramoops*; do
            [ -r "$_pf" ] || continue
            _pstore_found=1
            echo "--- $_pf (tail 200) ---"
            tail -n 200 "$_pf" 2>/dev/null
        done
        if [ "$_pstore_found" -eq 0 ]; then
            echo "--- pstore: none ---"
        fi
    } > "$MOD_CRASH_LOG" 2>/dev/null
    chmod 0644 "$MOD_CRASH_LOG" 2>/dev/null
    [ -f "$STAGE_CRASH_LOG" ] && mv -f "$STAGE_CRASH_LOG" "$STAGE_PREV_CRASH_LOG" 2>/dev/null
    log_msg "mirrored crash evidence trigger=$_reason"
}

# KernelSU only executes post-fs-data.sh when the module is enabled ($MODDIR/disable absent).
# Split unsynced vs synced self-disable so user re-enable in KSU Manager is never re-disabled:
# - disabled exists & disabled_synced absent: early_load.sh self-disabled on this boot -> sync to KSU UI.
# - disabled exists & disabled_synced present: user re-enabled module in KSU Manager -> clear /metadata
#   markers and record this boot_id so service.sh skips verification until the next reboot loads the LKM.
if [ -f "$DISABLE_MARKER" ]; then
    if [ -f "$DISABLE_SYNCED" ]; then
        [ -f "$INTERRUPTED_GUARD" ] && cp -f "$INTERRUPTED_GUARD" "$MODDIR/last_interrupted_guard" 2>/dev/null && chmod 0644 "$MODDIR/last_interrupted_guard" 2>/dev/null
        rm -f "$DISABLE_MARKER" "$DISABLE_SYNCED" "$LOAD_GUARD" "$INTERRUPTED_GUARD" 2>/dev/null
        echo "${BOOT_ID:-unknown}" > "$REENABLE_MARKER" 2>/dev/null
        chmod 0644 "$REENABLE_MARKER" 2>/dev/null
        [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
        sync
        REENABLE_BOOT=1
        log_msg "RESULT=REENABLED_PENDING_REBOOT"
    else
        collect_and_mirror_crash_evidence "early_init_disabled"
        rm -f "$REENABLE_MARKER" 2>/dev/null
        if touch "$MODDIR/disable" 2>/dev/null; then
            chmod 0644 "$MODDIR/disable" 2>/dev/null
            touch "$DISABLE_SYNCED" 2>/dev/null
            chmod 0644 "$DISABLE_SYNCED" 2>/dev/null
        fi
        [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
        sync
        log_msg "RESULT=SYNCED_DISABLED"
        exit 0
    fi
else
    # If an interrupted guard exists without disabled marker, capture & mirror forensics once
    if [ -f "$INTERRUPTED_GUARD" ]; then
        collect_and_mirror_crash_evidence "interrupted_guard"
        rm -f "$INTERRUPTED_GUARD" 2>/dev/null
        sync
    fi
    # Clean up any orphaned sync/recovery markers from interrupted boots
    rm -f "$DISABLE_SYNCED" 2>/dev/null
    if [ -f "$REENABLE_MARKER" ]; then
        STALE_BOOT_ID="$(head -n 1 "$REENABLE_MARKER" 2>/dev/null)"
        if [ -z "$BOOT_ID" ] || [ "$STALE_BOOT_ID" != "$BOOT_ID" ]; then
            rm -f "$REENABLE_MARKER" 2>/dev/null
        else
            REENABLE_BOOT=1
        fi
    fi
fi

# Keep profile.conf and module.prop synchronized to /metadata stage for next boot
if [ -d "$STAGE_DIR" ]; then
    if [ -f "$MODDIR/profile.conf" ]; then
        cp -f "$MODDIR/profile.conf" "$STAGE_DIR/profile.conf" 2>/dev/null
        chmod 0644 "$STAGE_DIR/profile.conf" 2>/dev/null
    fi
    if [ -f "$MODDIR/module.prop" ]; then
        cp -f "$MODDIR/module.prop" "$STAGE_DIR/module.prop" 2>/dev/null
        chmod 0644 "$STAGE_DIR/module.prop" 2>/dev/null
    fi
fi

# Optional cloud-control prjname override before Zygote (off by default).
# Only apply on active normal boots (not disabled, not re-enable pending reboot).
if [ "$REENABLE_BOOT" = "0" ] && [ ! -f "$DISABLE_MARKER" ] && [ -f "$MODDIR/profile.conf" ]; then
    SPOOF_PRJNAME=0
    TARGET_PRJNAME="24851"
    read_conf_val "$MODDIR/profile.conf" "SPOOF_PRJNAME"
    case "$CONF_VAL" in
        0|1) SPOOF_PRJNAME="$CONF_VAL" ;;
        *)   SPOOF_PRJNAME=0 ;;
    esac
    read_conf_val "$MODDIR/profile.conf" "TARGET_PRJNAME"
    case "$CONF_VAL" in
        ""|*[!0-9A-Za-z._-]*) TARGET_PRJNAME="24851" ;;
        *) TARGET_PRJNAME="$CONF_VAL" ;;
    esac
    if [ "$SPOOF_PRJNAME" = "1" ] && [ -x "$KSUD" ]; then
        "$KSUD" resetprop ro.boot.prjname "$TARGET_PRJNAME" >/dev/null 2>&1
        log_msg "resetprop ro.boot.prjname=$TARGET_PRJNAME"
    fi
fi

exit 0
