#!/system/bin/sh
# service.sh: late boot verification and boot guard clearing.

MODDIR="${0%/*}"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
LOAD_GUARD="$STAGE_DIR/load_in_progress"
DISABLE_MARKER="$STAGE_DIR/disabled"
DISABLE_SYNCED="$STAGE_DIR/disabled_synced"
REENABLE_MARKER="$STAGE_DIR/reenable_pending_boot_id"
LOG_FILE="$MODDIR/service.log"
PREV_LOG="$MODDIR/service.prev.log"
CRASH_LOG="$MODDIR/crash-evidence.log"
PREV_CRASH_LOG="$MODDIR/crash-evidence.prev.log"
DMESG_FILTER='gt7pro_scx|hmbird|sched_walt|sched_assist|game_opt|scx'
KSUD="/data/adb/ksu/bin/ksud"

[ -f "$LOG_FILE" ] && mv -f "$LOG_FILE" "$PREV_LOG" 2>/dev/null

log_msg() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') gt7pro_scx[service]: $*" >> "$LOG_FILE" 2>/dev/null
}

self_disable() {
    rm -f "$REENABLE_MARKER" 2>/dev/null
    echo "reason=$1" > "$DISABLE_MARKER" 2>/dev/null
    chmod 0644 "$DISABLE_MARKER" 2>/dev/null
    cp -f "$DISABLE_MARKER" "$MODDIR/disabled" 2>/dev/null
    chmod 0644 "$MODDIR/disabled" 2>/dev/null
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

capture_crash_dmesg() {
    [ -f "$CRASH_LOG" ] && mv -f "$CRASH_LOG" "$PREV_CRASH_LOG" 2>/dev/null
    {
        echo "=== gt7pro_scx[service] crash evidence ==="
        echo "reason=$1"
        echo "moddir=$MODDIR"
        echo "version=${MOD_VERSION:-unknown}"
        echo "boot_id=${BOOT_ID:-unknown}"
        echo "ko_sha256=${KO_SHA256:-unavailable}"
        echo "--- dmesg (filtered, tail 80) ---"
        dmesg 2>/dev/null | grep -E "$DMESG_FILTER" | tail -n 80
    } > "$CRASH_LOG" 2>/dev/null
    chmod 0644 "$CRASH_LOG" 2>/dev/null
    sync
}

# Bounded wait for sys.boot_completed=1 (max 180s)
waited=0
BOOT_COMPLETED="$(getprop sys.boot_completed 2>/dev/null)"
while [ "$BOOT_COMPLETED" != "1" ] && [ "$waited" -lt 180 ]; do
    sleep 1
    waited=$((waited + 1))
    BOOT_COMPLETED="$(getprop sys.boot_completed 2>/dev/null)"
done

BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
MOD_VERSION=""
if [ -f "$MODDIR/module.prop" ]; then
    MOD_VERSION="$(tr -d '\r' < "$MODDIR/module.prop" 2>/dev/null | sed -n 's/^version=//p' | head -n 1)"
fi
KO_SHA256=""
if [ -f "$STAGE_DIR/gt7pro_scx.ko" ]; then
    KO_SHA256="$(sha256sum "$STAGE_DIR/gt7pro_scx.ko" 2>/dev/null | sed -n 's/[[:space:]].*$//p' | head -n 1)"
elif [ -f "$MODDIR/gt7pro_scx.ko" ]; then
    KO_SHA256="$(sha256sum "$MODDIR/gt7pro_scx.ko" 2>/dev/null | sed -n 's/[[:space:]].*$//p' | head -n 1)"
fi
log_msg "verify start moddir=$MODDIR version=${MOD_VERSION:-unknown} boot_id=${BOOT_ID:-unknown} boot_completed=${BOOT_COMPLETED:-empty} waited=${waited}s ko_sha256=${KO_SHA256:-unavailable}"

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

# Strictly verify boot transaction guard exists and belongs to current boot
if [ ! -f "$LOAD_GUARD" ]; then
    log_msg "RESULT=FAILED stage=guard_check reason=guard_missing cur=${BOOT_ID:-unknown}"
    capture_crash_dmesg "guard_missing"
    self_disable "guard_missing"
    exit 0
fi
GUARD_BOOT_ID="$(sed -n 's/^boot_id=//p' "$LOAD_GUARD" 2>/dev/null | head -n 1)"
if [ -z "$BOOT_ID" ] || [ -z "$GUARD_BOOT_ID" ] || [ "$GUARD_BOOT_ID" != "$BOOT_ID" ]; then
    log_msg "RESULT=FAILED stage=guard_check reason=guard_boot_id_mismatch guard=${GUARD_BOOT_ID:-empty} cur=${BOOT_ID:-unknown}"
    rm -f "$LOAD_GUARD" 2>/dev/null
    capture_crash_dmesg "guard_boot_id_mismatch"
    self_disable "guard_boot_id_mismatch"
    exit 0
fi

check_uint_ge() {
    case "$1" in
        ""|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge "$2" ]
}

# Multi-dimensional live verification
MOD_RESIDENT=0
PROC_OK=0
ES4G_OK=0
SCX_GOV_OK=0
DTBO_NATIVE=0

[ -d /sys/module/gt7pro_scx ] && MOD_RESIDENT=1
[ -f /proc/hmbird_sched/scx_enable ] && PROC_OK=1
[ -d /proc/game_opt/es4g ] && ES4G_OK=1
[ -d /proc/device-tree/soc/oplus,hmbird/version_type ] && DTBO_NATIVE=1

POLICY_COUNT=0
POLICY_FAIL=0
POLICY_GOVS=""
for _pdir in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_pdir" ] || continue
    POLICY_COUNT=$((POLICY_COUNT + 1))
    _pname="${_pdir##*/}"
    _cur_gov="$(cat "$_pdir/scaling_governor" 2>/dev/null)"
    if [ -z "$POLICY_GOVS" ]; then
        POLICY_GOVS="${_pname}=${_cur_gov:-na}"
    else
        POLICY_GOVS="${POLICY_GOVS},${_pname}=${_cur_gov:-na}"
    fi
    if ! grep -qw scx "$_pdir/scaling_available_governors" 2>/dev/null; then
        POLICY_FAIL=$((POLICY_FAIL + 1))
    fi
done
if [ "$POLICY_COUNT" -ge 1 ] && [ "$POLICY_FAIL" -eq 0 ]; then
    SCX_GOV_OK=1
fi

SCX_ENABLE="$(cat /proc/hmbird_sched/scx_enable 2>/dev/null)"
DT_HITS="$(cat /sys/module/gt7pro_scx/parameters/dt_hits 2>/dev/null)"
PROC_CNT="$(cat /sys/module/gt7pro_scx/parameters/proc_entries_created 2>/dev/null)"
ST_INITED="$(cat /sys/module/gt7pro_scx/parameters/shadow_tick_inited 2>/dev/null)"
WALT_OPS="$(cat /sys/module/gt7pro_scx/parameters/walt_ops_patched 2>/dev/null)"
SA_OPS="$(cat /sys/module/gt7pro_scx/parameters/sa_ops_patched 2>/dev/null)"
HRQ_CPUS="$(cat /sys/module/gt7pro_scx/parameters/hrq_cpus_patched 2>/dev/null)"
WALT_VER="$(cat /sys/module/gt7pro_scx/parameters/walt_ver_patched 2>/dev/null)"
SA_VER="$(cat /sys/module/gt7pro_scx/parameters/sa_ver_patched 2>/dev/null)"

PATCH_OK=1
if [ "$DTBO_NATIVE" -eq 0 ]; then
    # Stock DTBO: enforce full patch-counter acceptance
    if [ "$PROC_CNT" != "38" ]; then PATCH_OK=0; fi
    if [ "$ST_INITED" != "Y" ]; then PATCH_OK=0; fi
    if [ "$WALT_OPS" != "Y" ]; then PATCH_OK=0; fi
    if [ "$SA_OPS" != "Y" ]; then PATCH_OK=0; fi
    if ! check_uint_ge "$HRQ_CPUS" 1; then PATCH_OK=0; fi
    if ! check_uint_ge "$WALT_VER" 1; then PATCH_OK=0; fi
    if ! check_uint_ge "$SA_VER" 1; then PATCH_OK=0; fi
    if ! check_uint_ge "$DT_HITS" 1; then PATCH_OK=0; fi
fi

log_msg "checks: dtbo_native=$DTBO_NATIVE resident=$MOD_RESIDENT proc=$PROC_OK es4g=$ES4G_OK scx_gov=$SCX_GOV_OK patch_ok=$PATCH_OK scx_enable=${SCX_ENABLE:-na} policies=${POLICY_COUNT}(fail=${POLICY_FAIL}) govs=${POLICY_GOVS:-na}"
log_msg "params: dt_hits=${DT_HITS:-na} proc_cnt=${PROC_CNT:-na} st_init=${ST_INITED:-na} walt_ops=${WALT_OPS:-na} sa_ops=${SA_OPS:-na} hrq=${HRQ_CPUS:-na} walt_ver=${WALT_VER:-na} sa_ver=${SA_VER:-na}"

if [ "$MOD_RESIDENT" -ne 1 ] || [ "$PROC_OK" -ne 1 ] || [ "$ES4G_OK" -ne 1 ] || [ "$SCX_GOV_OK" -ne 1 ] || [ "$PATCH_OK" -ne 1 ]; then
    log_msg "RESULT=FAILED stage=service_verify"
    rm -f "$LOAD_GUARD" 2>/dev/null
    capture_crash_dmesg "service_verify_failed"
    self_disable "service_verify_failed"
    exit 0
fi

# All checks passed: clear boot transaction guard
rm -f "$LOAD_GUARD" 2>/dev/null
sync

log_msg "RESULT=ACTIVE"
exit 0
