#!/system/bin/sh
# post-fs-data.sh: sync crash-disabled state back to KernelSU module dir & mirror logs.
# Never blocks boot or performs long waits.

MODDIR="${0%/*}"
STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
KSUD="/data/adb/ksu/bin/ksud"

[ -f "$STAGE_DIR/boot.log" ] && cp -f "$STAGE_DIR/boot.log" "$MODDIR/boot.log" 2>/dev/null
[ -f "$STAGE_DIR/boot.prev.log" ] && cp -f "$STAGE_DIR/boot.prev.log" "$MODDIR/boot.prev.log" 2>/dev/null

# If early_load.sh self-disabled due to kernel mismatch or interrupted boot,
# propagate disable marker to KernelSU module so UI reflects disabled state.
if [ -f "$STAGE_DIR/disabled" ]; then
    touch "$MODDIR/disable"
    chmod 0644 "$MODDIR/disable" 2>/dev/null
    [ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
    sync
    exit 0
fi

# Keep profile.conf synchronized to /metadata stage for next boot
if [ -f "$MODDIR/profile.conf" ] && [ -d "$STAGE_DIR" ]; then
    cp -f "$MODDIR/profile.conf" "$STAGE_DIR/profile.conf" 2>/dev/null
    chmod 0644 "$STAGE_DIR/profile.conf" 2>/dev/null
fi

exit 0
