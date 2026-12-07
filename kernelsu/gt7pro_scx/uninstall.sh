#!/system/bin/sh
# uninstall.sh: clean up all staged /metadata files and refresh KernelSU initrc.

STAGE_DIR="/metadata/watchdog/ksu/gt7pro_scx"
KSUD="/data/adb/ksu/bin/ksud"

rm -rf "$STAGE_DIR" 2>/dev/null
[ -x "$KSUD" ] && "$KSUD" initrc refresh >/dev/null 2>&1
sync
exit 0
