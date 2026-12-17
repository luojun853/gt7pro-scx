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
CRASH_LOG="$STAGE_DIR/crash-evidence.log"
PREV_CRASH_LOG="$STAGE_DIR/crash-evidence.prev.log"
CONF_FILE="$STAGE_DIR/profile.conf"
PROP_FILE="$STAGE_DIR/module.prop"
DMESG_FILTER='gt7pro_scx|hmbird|sched_walt|sched_assist|game_opt|scx'

SUPPORTED_KERNEL_RELEASES="6.6.118-android15-8-gb1422e39c313-abogki552867473-4k 6.6.118-android15-8-ge10635625ae9-abogki577807702-4k"

# Select the exact baseline tuple for the running kernel. The legacy OTA and
# the new OTA share one LKM ABI, but the build-id gate must be tuple-consistent.
select_baseline() {
    case "$1" in
        6.6.118-android15-8-gb1422e39c313-abogki552867473-4k)
            EXPECTED_WALT_BUILD_ID="863d09ca8f4e1e9d130c1835fc2f1bd1ec6b8300"
            EXPECTED_SA_BUILD_ID="187be373b480b4e1c76bea60b3e5d1d9629b498b"
            ;;
        6.6.118-android15-8-ge10635625ae9-abogki577807702-4k)
            EXPECTED_WALT_BUILD_ID="10795ad08d75549dfc5f4b2643920d7488f42b2b"
            EXPECTED_SA_BUILD_ID="24d5b8c5ad4380096ddc4cf670de997c24055660"
            ;;
        *)
            return 1
            ;;
    esac
    return 0
}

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

capture_crash_dmesg() {
    [ -f "$CRASH_LOG" ] && /system/bin/mv -f "$CRASH_LOG" "$PREV_CRASH_LOG" 2>/dev/null
    {
        echo "=== gt7pro_scx[early-init] crash evidence ==="
        echo "reason=$1"
        echo "boot_id=${BOOT_ID:-unknown}"
        echo "version=${MOD_VERSION:-unknown}"
        echo "kernel=${CURRENT_REL:-unknown}"
        echo "ko_sha256=${KO_SHA256:-unavailable}"
        echo "--- dmesg (filtered, tail 80) ---"
        /system/bin/dmesg 2>/dev/null | /system/bin/grep -E "$DMESG_FILTER" | /system/bin/tail -n 80
    } > "$CRASH_LOG" 2>/dev/null
    /system/bin/chmod 0644 "$CRASH_LOG" 2>/dev/null
    /system/bin/sync
}

# Read 20-byte SHA-1 GNU Build ID from 36-byte ELF note (12-byte Nhdr + "GNU\0" + 20-byte SHA-1)
read_mod_build_id() {
    _note="/sys/module/$1/notes/.note.gnu.build-id"
    MOD_BUILD_ID=""
    [ -r "$_note" ] || return 1
    _raw="$(/system/bin/od -v -An -tx1 "$_note" 2>/dev/null | /system/bin/tr -d ' \n\t\r' | /system/bin/tr 'A-F' 'a-f')"
    case "$_raw" in
        040000001400000003000000474e5500*)
            MOD_BUILD_ID="${_raw#040000001400000003000000474e5500}"
            ;;
        *)
            MOD_BUILD_ID="$_raw"
            ;;
    esac
    [ -n "$MOD_BUILD_ID" ]
}

BOOT_ID="$(/system/bin/cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
CURRENT_REL="$(/system/bin/uname -r 2>/dev/null)"
MOD_VERSION=""
if [ -f "$PROP_FILE" ]; then
    MOD_VERSION="$(/system/bin/tr -d '\r' < "$PROP_FILE" 2>/dev/null | /system/bin/sed -n 's/^version=//p' | /system/bin/head -n 1)"
fi
KO_SHA256=""
if [ -f "$KO_PATH" ]; then
    KO_SHA256="$(/system/bin/sha256sum "$KO_PATH" 2>/dev/null | /system/bin/sed -n 's/[[:space:]].*$//p' | /system/bin/head -n 1)"
fi

log_msg "start boot_id=${BOOT_ID:-unknown} version=${MOD_VERSION:-unknown} kernel=${CURRENT_REL:-unknown} ko_sha256=${KO_SHA256:-unavailable}"

if [ -f "$DISABLE_MARKER" ]; then
    log_msg "RESULT=SKIPPED reason=disabled_marker_present"
    exit 0
fi

if ! select_baseline "$CURRENT_REL"; then
    log_msg "RESULT=FAILED stage=kernel_gate expected=$SUPPORTED_KERNEL_RELEASES actual=${CURRENT_REL:-unknown}"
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

# Verify Stage-1 vendor_boot prerequisites and exact ELF Build IDs (fail-closed on small OTA drift)
WALT_PRESENT=0
SA_PRESENT=0
[ -d /sys/module/sched_walt ] && WALT_PRESENT=1
[ -d /sys/module/oplus_bsp_sched_assist ] && SA_PRESENT=1
WALT_BUILD_ID=""
SA_BUILD_ID=""
if [ "$WALT_PRESENT" -eq 1 ]; then
    read_mod_build_id sched_walt && WALT_BUILD_ID="$MOD_BUILD_ID"
fi
if [ "$SA_PRESENT" -eq 1 ]; then
    read_mod_build_id oplus_bsp_sched_assist && SA_BUILD_ID="$MOD_BUILD_ID"
fi
log_msg "deps: sched_walt=${WALT_PRESENT}(${WALT_BUILD_ID:-na}) oplus_bsp_sched_assist=${SA_PRESENT}(${SA_BUILD_ID:-na})"

if [ "$WALT_PRESENT" -ne 1 ] || [ "$SA_PRESENT" -ne 1 ]; then
    log_msg "RESULT=FAILED stage=dep_gate reason=missing_vendor_module walt=$WALT_PRESENT sa=$SA_PRESENT"
    capture_crash_dmesg "missing_vendor_module"
    self_disable "missing_vendor_module"
    exit 0
fi

if [ "$WALT_BUILD_ID" != "$EXPECTED_WALT_BUILD_ID" ]; then
    log_msg "RESULT=FAILED stage=build_id_gate module=sched_walt expected=$EXPECTED_WALT_BUILD_ID actual=${WALT_BUILD_ID:-unavailable}"
    capture_crash_dmesg "walt_build_id_mismatch:${WALT_BUILD_ID:-unavailable}"
    self_disable "walt_build_id_mismatch:${WALT_BUILD_ID:-unavailable}"
    exit 0
fi

if [ "$SA_BUILD_ID" != "$EXPECTED_SA_BUILD_ID" ]; then
    log_msg "RESULT=FAILED stage=build_id_gate module=oplus_bsp_sched_assist expected=$EXPECTED_SA_BUILD_ID actual=${SA_BUILD_ID:-unavailable}"
    capture_crash_dmesg "sa_build_id_mismatch:${SA_BUILD_ID:-unavailable}"
    self_disable "sa_build_id_mismatch:${SA_BUILD_ID:-unavailable}"
    exit 0
fi

# Boot transaction guard: if a previous boot left load_in_progress behind,
# assume abnormal reboot / crash and self-disable to prevent bootloops.
if [ -f "$LOAD_GUARD" ]; then
    /system/bin/cp -f "$LOAD_GUARD" "$STAGE_DIR/last_interrupted_guard" 2>/dev/null
    /system/bin/chmod 0644 "$STAGE_DIR/last_interrupted_guard" 2>/dev/null
    /system/bin/rm -f "$LOAD_GUARD" 2>/dev/null
    log_msg "RESULT=SELF_DISABLED stage=boot_guard reason=previous_boot_interrupted"
    capture_crash_dmesg "previous_boot_interrupted"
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
    capture_crash_dmesg "insmod_failed_rc_${INSMOD_RC}"
    self_disable "insmod_failed_rc_${INSMOD_RC}"
    exit 0
fi

log_msg "RESULT=LOADED stage=early-init resident=1"
exit 0
