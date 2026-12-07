#!/system/bin/sh
# service.sh: late boot verification, guard clearing, and optional prjname override.

MODDIR="${0%/*}"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
LOAD_GUARD="$STAGE_DIR/load_in_progress"
DISABLE_MARKER="$STAGE_DIR/disabled"
DISABLE_SYNCED="$STAGE_DIR/disabled_synced"
REENABLE_MARKER="$STAGE_DIR/reenable_pending_boot_id"
LOG_FILE="$MODDIR/service.log"
PREV_LOG="$MODDIR/service.prev.log"
KSUD="/data/adb/ksu/bin/ksud"

[ -f "$LOG_FILE" ] && mv -f "$LOG_FILE" "$PREV_LOG" 2>/dev/null

log_msg() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') gt7pro_scx[service]: $*" >> "$LOG_FILE" 2>/dev/null
}

self_disable() {
    rm -f "$REENABLE_MARKER" 2>/dev/null
    echo "reason=$1" > "$DISABLE_MARKER" 2>/dev/null
    chmod 0644 "$DISABLE_MARKER" 2>/dev/null
    if touch "$MODDIR/disable" 2>/dev/null; then
        chmod 0644 "$MODDIR/disable" 2>/dev/null
        touch "$DISABLE_SYNCED" 2>/dev/null
        chmod 0644 "$DISABLE_SYNCED" 2>/dev/null
    else
        rm -f "$DISABLE_SYNCED" 2>/dev/null
    fi
    [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
    sync
}

# Bounded wait for sys.boot_completed=1 (max 60s)
waited=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$waited" -lt 60 ]; do
    sleep 1
    waited=$((waited + 1))
done

BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
log_msg "verify start boot_id=${BOOT_ID:-unknown} waited=${waited}s"

# Copy early-init log for easy inspection
[ -f "$STAGE_DIR/boot.log" ] && cp -f "$STAGE_DIR/boot.log" "$MODDIR/boot.log" 2>/dev/null

if [ -f "$DISABLE_MARKER" ]; then
    log_msg "RESULT=DISABLED reason=$(cat "$DISABLE_MARKER" 2>/dev/null)"
    exit 0
fi

# If post-fs-data.sh cleared a prior self-disable on this boot (user re-enabled
# in KernelSU Manager), early_load.sh skipped insmod at early-init before
# post-fs-data ran. Skip verification on this boot so next reboot loads cleanly.
if [ -f "$REENABLE_MARKER" ]; then
    REENABLE_BOOT_ID="$(head -n 1 "$REENABLE_MARKER" 2>/dev/null)"
    rm -f "$REENABLE_MARKER" 2>/dev/null
    sync
    if [ -n "$BOOT_ID" ] && [ "$REENABLE_BOOT_ID" = "$BOOT_ID" ]; then
        log_msg "RESULT=REENABLED_PENDING_REBOOT"
        exit 0
    fi
    log_msg "cleared stale reenable marker marker_boot_id=${REENABLE_BOOT_ID:-empty}"
fi

# Verify boot guard belongs to current boot
if [ -f "$LOAD_GUARD" ]; then
    GUARD_BOOT_ID="$(sed -n 's/^boot_id=//p' "$LOAD_GUARD" 2>/dev/null | head -n 1)"
    if [ -n "$GUARD_BOOT_ID" ] && [ "$GUARD_BOOT_ID" != "$BOOT_ID" ]; then
        log_msg "RESULT=FAILED reason=guard_boot_id_mismatch guard=$GUARD_BOOT_ID cur=$BOOT_ID"
        self_disable "guard_boot_id_mismatch"
        exit 0
    fi
fi

# Multi-dimensional live verification
MOD_RESIDENT=0
PROC_OK=0
ES4G_OK=0
SCX_GOV_OK=0

[ -d /sys/module/gt7pro_scx ] && MOD_RESIDENT=1
[ -f /proc/hmbird_sched/scx_enable ] && PROC_OK=1
[ -d /proc/game_opt/es4g ] && ES4G_OK=1
grep -qw scx /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors 2>/dev/null && SCX_GOV_OK=1

DT_HITS="$(cat /sys/module/gt7pro_scx/parameters/dt_hits 2>/dev/null)"
PROC_CNT="$(cat /sys/module/gt7pro_scx/parameters/proc_entries_created 2>/dev/null)"
HRQ_CPUS="$(cat /sys/module/gt7pro_scx/parameters/hrq_cpus_patched 2>/dev/null)"
WALT_VER="$(cat /sys/module/gt7pro_scx/parameters/walt_ver_patched 2>/dev/null)"
SA_VER="$(cat /sys/module/gt7pro_scx/parameters/sa_ver_patched 2>/dev/null)"

log_msg "checks: resident=$MOD_RESIDENT proc=$PROC_OK es4g=$ES4G_OK scx_gov=$SCX_GOV_OK dt_hits=${DT_HITS:-na} proc_cnt=${PROC_CNT:-na} hrq=${HRQ_CPUS:-na} walt_ver=${WALT_VER:-na} sa_ver=${SA_VER:-na}"

if [ "$MOD_RESIDENT" -ne 1 ] || [ "$PROC_OK" -ne 1 ] || [ "$ES4G_OK" -ne 1 ] || [ "$SCX_GOV_OK" -ne 1 ]; then
    log_msg "RESULT=FAILED stage=service_verify"
    rm -f "$LOAD_GUARD" 2>/dev/null
    self_disable "service_verify_failed"
    exit 0
fi

# All checks passed: clear boot transaction guard
rm -f "$LOAD_GUARD" 2>/dev/null
sync

# Optional cloud-control prjname override (off by default)
SPOOF_PRJNAME=0
TARGET_PRJNAME="24851"
[ -f "$MODDIR/profile.conf" ] && . "$MODDIR/profile.conf" 2>/dev/null
if [ "$SPOOF_PRJNAME" = "1" ] && [ -x "$KSUD" ]; then
    "$KSUD" resetprop ro.boot.prjname "$TARGET_PRJNAME" 2>/dev/null
    log_msg "resetprop ro.boot.prjname=$TARGET_PRJNAME"
fi

log_msg "RESULT=ACTIVE"
exit 0
