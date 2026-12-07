#!/system/bin/sh
# post-fs-data.sh: sync crash-disabled state back to KernelSU module dir,
# handle user re-enable recovery, and mirror logs.
# Never blocks boot or performs long waits.

MODDIR="${0%/*}"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
DISABLE_MARKER="$STAGE_DIR/disabled"
DISABLE_SYNCED="$STAGE_DIR/disabled_synced"
LOAD_GUARD="$STAGE_DIR/load_in_progress"
REENABLE_MARKER="$STAGE_DIR/reenable_pending_boot_id"
KSUD="/data/adb/ksu/bin/ksud"

[ -f "$STAGE_DIR/boot.log" ] && cp -f "$STAGE_DIR/boot.log" "$MODDIR/boot.log" 2>/dev/null
[ -f "$STAGE_DIR/boot.prev.log" ] && cp -f "$STAGE_DIR/boot.prev.log" "$MODDIR/boot.prev.log" 2>/dev/null

BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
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

# KernelSU only executes post-fs-data.sh when the module is enabled ($MODDIR/disable absent).
# Split unsynced vs synced self-disable so user re-enable in KSU Manager is never re-disabled:
# - disabled exists & disabled_synced absent: early_load.sh self-disabled on this boot -> sync to KSU UI.
# - disabled exists & disabled_synced present: user re-enabled module in KSU Manager -> clear /metadata
#   markers and record this boot_id so service.sh skips verification until the next reboot loads the LKM.
if [ -f "$DISABLE_MARKER" ]; then
    if [ -f "$DISABLE_SYNCED" ]; then
        rm -f "$DISABLE_MARKER" "$DISABLE_SYNCED" "$LOAD_GUARD" 2>/dev/null
        echo "${BOOT_ID:-unknown}" > "$REENABLE_MARKER" 2>/dev/null
        chmod 0644 "$REENABLE_MARKER" 2>/dev/null
        [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
        sync
        REENABLE_BOOT=1
    else
        rm -f "$REENABLE_MARKER" 2>/dev/null
        if touch "$MODDIR/disable" 2>/dev/null; then
            chmod 0644 "$MODDIR/disable" 2>/dev/null
            touch "$DISABLE_SYNCED" 2>/dev/null
            chmod 0644 "$DISABLE_SYNCED" 2>/dev/null
        fi
        [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
        sync
        exit 0
    fi
else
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

# Keep profile.conf synchronized to /metadata stage for next boot
if [ -f "$MODDIR/profile.conf" ] && [ -d "$STAGE_DIR" ]; then
    cp -f "$MODDIR/profile.conf" "$STAGE_DIR/profile.conf" 2>/dev/null
    chmod 0644 "$STAGE_DIR/profile.conf" 2>/dev/null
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
    fi
fi

exit 0
