#!/system/bin/sh
# KernelSU customize.sh - install-time device/kernel gate & /metadata staging

EXPECTED_MODEL="RMX5010"
SUPPORTED_KERNEL_RELEASES="6.6.118-android15-8-gb1422e39c313-abogki552867473-4k 6.6.118-android15-8-ge10635625ae9-abogki577807702-4k"

# Select the exact baseline tuple for the running kernel. Both the legacy OTA
# baseline and the new OTA baseline are supported with the same LKM ABI; every
# field must come from one tuple (never mix fields across baselines).
select_baseline() {
    case "$1" in
        6.6.118-android15-8-gb1422e39c313-abogki552867473-4k)
            BASELINE_ID="CP2A.260605.016/V.24a9dae_24041f_2235b3"
            EXPECTED_FINGERPRINT="realme/RMX5010/RE6018L1:17/CP2A.260605.016/V.24a9dae_24041f_2235b3:user/release-keys"
            EXPECTED_WALT_BUILD_ID="863d09ca8f4e1e9d130c1835fc2f1bd1ec6b8300"
            EXPECTED_SA_BUILD_ID="187be373b480b4e1c76bea60b3e5d1d9629b498b"
            ;;
        6.6.118-android15-8-ge10635625ae9-abogki577807702-4k)
            BASELINE_ID="CP2A.260605.016/V.4a5315c-22e06f4-22e06f7"
            EXPECTED_FINGERPRINT="realme/RMX5010/RE6018L1:17/CP2A.260605.016/V.4a5315c-22e06f4-22e06f7:user/release-keys"
            EXPECTED_WALT_BUILD_ID="10795ad08d75549dfc5f4b2643920d7488f42b2b"
            EXPECTED_SA_BUILD_ID="24d5b8c5ad4380096ddc4cf670de997c24055660"
            ;;
        *)
            return 1
            ;;
    esac
    return 0
}
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
KSUD="/data/adb/ksu/bin/ksud"

# Read 20-byte SHA-1 GNU Build ID from 36-byte ELF note (12-byte Nhdr + "GNU\0" + 20-byte SHA-1)
read_mod_build_id() {
    _note="/sys/module/$1/notes/.note.gnu.build-id"
    MOD_BUILD_ID=""
    [ -r "$_note" ] || return 1
    _raw="$(od -v -An -tx1 "$_note" 2>/dev/null | tr -d ' \n\t\r' | tr 'A-F' 'a-f')"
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

CURRENT_MODEL="$(getprop ro.product.model 2>/dev/null)"
CURRENT_REL="$(uname -r 2>/dev/null)"
CURRENT_FP="$(getprop ro.build.fingerprint 2>/dev/null)"

ui_print "- GT7 Pro SCX (HMBIRD_OGKI) Enabler"
ui_print "- Device : ${CURRENT_MODEL:-unknown}"
ui_print "- Kernel : ${CURRENT_REL:-unknown}"
ui_print "- Build  : ${CURRENT_FP:-unknown}"

if [ "$CURRENT_MODEL" != "$EXPECTED_MODEL" ]; then
    abort "! Refusing install: target device is $EXPECTED_MODEL, got ${CURRENT_MODEL:-unknown}"
fi

if ! select_baseline "$CURRENT_REL"; then
    abort "! Refusing install: unsupported kernel release ${CURRENT_REL:-unknown} (supported: $SUPPORTED_KERNEL_RELEASES)"
fi
ui_print "- Baseline : $BASELINE_ID"

if [ "$CURRENT_FP" != "$EXPECTED_FINGERPRINT" ]; then
    ui_print "! Warning: ro.build.fingerprint differs from baseline ($EXPECTED_FINGERPRINT)"
    ui_print "! Proceeding only if vendor KO ELF Build IDs match baseline exactly."
fi

if [ ! -d /sys/module/sched_walt ]; then
    abort "! Refusing install: required vendor module sched_walt is not loaded"
fi
read_mod_build_id sched_walt || true
WALT_BUILD_ID="$MOD_BUILD_ID"
ui_print "- sched_walt Build ID   : ${WALT_BUILD_ID:-unavailable}"
if [ "$WALT_BUILD_ID" != "$EXPECTED_WALT_BUILD_ID" ]; then
    abort "! Refusing install: sched_walt Build ID mismatch! Expected $EXPECTED_WALT_BUILD_ID, got ${WALT_BUILD_ID:-unavailable}"
fi

if [ ! -d /sys/module/oplus_bsp_sched_assist ]; then
    abort "! Refusing install: required vendor module oplus_bsp_sched_assist is not loaded"
fi
read_mod_build_id oplus_bsp_sched_assist || true
SA_BUILD_ID="$MOD_BUILD_ID"
ui_print "- sched_assist Build ID : ${SA_BUILD_ID:-unavailable}"
if [ "$SA_BUILD_ID" != "$EXPECTED_SA_BUILD_ID" ]; then
    abort "! Refusing install: oplus_bsp_sched_assist Build ID mismatch! Expected $EXPECTED_SA_BUILD_ID, got ${SA_BUILD_ID:-unavailable}"
fi

if [ ! -x "$KSUD" ]; then
    abort "! KernelSU ksud binary not found at $KSUD"
fi

# Verify stock DTBO (warn if already patched, module still safely handles idempotency)
if [ -d /proc/device-tree/soc/oplus,hmbird/version_type ]; then
    ui_print "! Notice: DTBO already contains /soc/oplus,hmbird/version_type; LKM will operate in no-op safe mode."
fi

# Set permissions inside module directory
set_perm "$MODPATH/early_load.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/gt7pro_scx.ko" 0 0 0644
set_perm "$MODPATH/module.prop" 0 0 0644
set_perm "$MODPATH/profile.conf" 0 0 0644
set_perm "$MODPATH/initrc/gt7pro_scx.rc" 0 0 0644

# Stage early-init payload onto /metadata (available before /data is mounted)
ui_print "- Staging early-init LKM payload into $STAGE_DIR"
mkdir -p "$STAGE_DIR" || abort "! Failed to create $STAGE_DIR"
rm -f "$STAGE_DIR/disabled" "$STAGE_DIR/disabled_synced" "$STAGE_DIR/reenable_pending_boot_id" "$STAGE_DIR/load_in_progress" "$STAGE_DIR/last_interrupted_guard"
cp -f "$MODPATH/gt7pro_scx.ko" "$STAGE_DIR/gt7pro_scx.ko" || abort "! Failed to stage gt7pro_scx.ko"
cp -f "$MODPATH/early_load.sh" "$STAGE_DIR/early_load.sh" || abort "! Failed to stage early_load.sh"
cp -f "$MODPATH/profile.conf" "$STAGE_DIR/profile.conf" || abort "! Failed to stage profile.conf"
cp -f "$MODPATH/module.prop" "$STAGE_DIR/module.prop" || abort "! Failed to stage module.prop"
chmod 0755 "$STAGE_DIR" "$STAGE_DIR/early_load.sh"
chmod 0644 "$STAGE_DIR/gt7pro_scx.ko" "$STAGE_DIR/profile.conf" "$STAGE_DIR/module.prop"

# Refresh KernelSU preinit modules.rc (note: ksud also refreshes after install finishes)
"$KSUD" initrc refresh >/dev/null 2>&1 || true
sync

ui_print "- Installed successfully. Reboot to activate HMBIRD_OGKI & scx governor."
