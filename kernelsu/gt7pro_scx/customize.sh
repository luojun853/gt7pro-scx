#!/system/bin/sh
# KernelSU customize.sh - install-time device/kernel gate & /metadata staging

EXPECTED_MODEL="RMX5010"
EXPECTED_KERNEL_RELEASE="6.6.118-android15-8-gb1422e39c313-abogki552867473-4k"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
KSUD="/data/adb/ksu/bin/ksud"

CURRENT_MODEL="$(getprop ro.product.model 2>/dev/null)"
CURRENT_REL="$(uname -r 2>/dev/null)"

ui_print "- GT7 Pro SCX (HMBIRD_OGKI) Enabler"
ui_print "- Device : ${CURRENT_MODEL:-unknown}"
ui_print "- Kernel : ${CURRENT_REL:-unknown}"

if [ "$CURRENT_MODEL" != "$EXPECTED_MODEL" ]; then
    abort "! Refusing install: target device is $EXPECTED_MODEL, got ${CURRENT_MODEL:-unknown}"
fi

if [ "$CURRENT_REL" != "$EXPECTED_KERNEL_RELEASE" ]; then
    abort "! Refusing install: kernel release mismatch! Expected $EXPECTED_KERNEL_RELEASE, got ${CURRENT_REL:-unknown}"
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
set_perm "$MODPATH/profile.conf" 0 0 0644
set_perm "$MODPATH/initrc/gt7pro_scx.rc" 0 0 0644

# Stage early-init payload onto /metadata (available before /data is mounted)
ui_print "- Staging early-init LKM payload into $STAGE_DIR"
mkdir -p "$STAGE_DIR" || abort "! Failed to create $STAGE_DIR"
rm -f "$STAGE_DIR/disabled" "$STAGE_DIR/disabled_synced" "$STAGE_DIR/reenable_pending_boot_id" "$STAGE_DIR/load_in_progress" "$STAGE_DIR/last_interrupted_guard"
cp -f "$MODPATH/gt7pro_scx.ko" "$STAGE_DIR/gt7pro_scx.ko" || abort "! Failed to stage gt7pro_scx.ko"
cp -f "$MODPATH/early_load.sh" "$STAGE_DIR/early_load.sh" || abort "! Failed to stage early_load.sh"
cp -f "$MODPATH/profile.conf" "$STAGE_DIR/profile.conf" || abort "! Failed to stage profile.conf"
chmod 0755 "$STAGE_DIR" "$STAGE_DIR/early_load.sh"
chmod 0644 "$STAGE_DIR/gt7pro_scx.ko" "$STAGE_DIR/profile.conf"

# Refresh KernelSU preinit modules.rc (note: ksud also refreshes after install finishes)
"$KSUD" initrc refresh >/dev/null 2>&1 || true
sync

ui_print "- Installed successfully. Reboot to activate HMBIRD_OGKI & scx governor."
