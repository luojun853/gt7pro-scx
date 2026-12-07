#!/system/bin/sh
# Runs synchronously during `on early-init` (before vendor.modprobe) via KernelSU initrc.
# Only /system, /vendor, and /metadata are mounted here (/data is NOT yet mounted).

STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
KO_PATH="$STAGE_DIR/gt7pro_scx.ko"
LOAD_GUARD="$STAGE_DIR/load_in_progress"
DISABLE_MARKER="$STAGE_DIR/disabled"
DISABLE_SYNCED="$STAGE_DIR/disabled_synced"
REENABLE_MARKER="$STAGE_DIR/reenable_pending_boot_id"
LOG_FILE="$STAGE_DIR/boot.log"
PREV_LOG="$STAGE_DIR/boot.prev.log"
CONF_FILE="$STAGE_DIR/profile.conf"

EXPECTED_KERNEL_RELEASE="6.6.118-android15-8-gb1422e39c313-abogki552867473-4k"

# Rotate log (keep current + previous only)
[ -f "$LOG_FILE" ] && /system/bin/mv -f "$LOG_FILE" "$PREV_LOG" 2>/dev/null

log_msg() {
    echo "gt7pro_scx[early-init]: $*"
    echo "gt7pro_scx[early-init]: $*" >> "$LOG_FILE" 2>/dev/null
}

self_disable() {
    /system/bin/rm -f "$DISABLE_SYNCED" "$REENABLE_MARKER" 2>/dev/null
    echo "reason=$1" > "$DISABLE_MARKER" 2>/dev/null
    /system/bin/chmod 0644 "$DISABLE_MARKER" 2>/dev/null
    /system/bin/sync
}

BOOT_ID="$(/system/bin/cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
CURRENT_REL="$(/system/bin/uname -r 2>/dev/null)"

log_msg "start boot_id=${BOOT_ID:-unknown} kernel=${CURRENT_REL:-unknown}"

if [ -f "$DISABLE_MARKER" ]; then
    log_msg "RESULT=SKIPPED reason=disabled_marker_present"
    exit 0
fi

if [ "$CURRENT_REL" != "$EXPECTED_KERNEL_RELEASE" ]; then
    log_msg "RESULT=FAILED stage=kernel_gate expected=$EXPECTED_KERNEL_RELEASE actual=${CURRENT_REL:-unknown}"
    self_disable "kernel_mismatch:${CURRENT_REL:-unknown}"
    exit 0
fi

if [ ! -f "$KO_PATH" ]; then
    log_msg "RESULT=FAILED stage=missing_ko path=$KO_PATH"
    self_disable "missing_ko"
    exit 0
fi

if [ -d /sys/module/gt7pro_scx ]; then
    log_msg "RESULT=ALREADY_LOADED"
    exit 0
fi

# Boot transaction guard: if a previous boot left load_in_progress behind,
# assume abnormal reboot / crash and self-disable to prevent bootloops.
if [ -f "$LOAD_GUARD" ]; then
    /system/bin/cp -f "$LOAD_GUARD" "$STAGE_DIR/last_interrupted_guard" 2>/dev/null
    /system/bin/rm -f "$LOAD_GUARD" 2>/dev/null
    log_msg "RESULT=SELF_DISABLED stage=boot_guard reason=previous_boot_interrupted"
    self_disable "previous_boot_interrupted"
    exit 0
fi

OBSERVE=0
if [ -f "$CONF_FILE" ]; then
    OBSERVE_RAW="$(/system/bin/tr -d '\r' < "$CONF_FILE" 2>/dev/null \
        | /system/bin/sed -n 's/^[[:space:]]*OBSERVE=[[:space:]]*//p' \
        | /system/bin/tail -n 1 \
        | /system/bin/sed -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]*$//')"
    case "$OBSERVE_RAW" in
        \"*\") OBSERVE_RAW="${OBSERVE_RAW#\"}"; OBSERVE_RAW="${OBSERVE_RAW%\"}" ;;
        \'*\') OBSERVE_RAW="${OBSERVE_RAW#\'}"; OBSERVE_RAW="${OBSERVE_RAW%\'}" ;;
    esac
    case "$OBSERVE_RAW" in
        0|1) OBSERVE="$OBSERVE_RAW" ;;
        *)   OBSERVE=0 ;;
    esac
fi

# Persist boot transaction guard BEFORE insmod
{
    echo "boot_id=${BOOT_ID:-unavailable}"
    echo "stage=early-init"
    echo "kernel=${CURRENT_REL:-unknown}"
} > "$LOAD_GUARD" 2>/dev/null
if [ $? -ne 0 ] || [ ! -f "$LOAD_GUARD" ]; then
    log_msg "RESULT=FAILED stage=guard_write_failed"
    exit 0
fi
/system/bin/sync

# Load LKM before vendor.modprobe runs
INSMOD_OUT="$(/system/bin/insmod "$KO_PATH" enabled=1 observe="${OBSERVE:-0}" 2>&1)"
INSMOD_RC=$?
if [ "$INSMOD_RC" -ne 0 ] || [ ! -d /sys/module/gt7pro_scx ]; then
    log_msg "RESULT=FAILED stage=insmod rc=$INSMOD_RC out=${INSMOD_OUT:-none}"
    /system/bin/rm -f "$LOAD_GUARD" 2>/dev/null
    self_disable "insmod_failed_rc_${INSMOD_RC}"
    exit 0
fi

log_msg "RESULT=LOADED stage=early-init resident=1"
exit 0
