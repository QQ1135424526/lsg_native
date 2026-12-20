#!/system/bin/sh
# KernelSU 模块页「执行」按钮：一键切换开关并显示状态
BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=busybox
MODDIR=${0%/*}
$BB sh "$MODDIR/bin/lsg-ctl.sh" toggle
