#!/system/bin/sh
# KernelSU late_start service：开机后拉起守护进程（带简单守护）
MODDIR=${0%/*}
BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=busybox
CONF=/data/adb/lsg_native/config.conf

(
  # 等待开机完成，避免与开机阶段的解锁/触摸流程冲突
  i=0
  while [ "$i" -lt 90 ]; do
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
    $BB sleep 1
    i=$(( i + 1 ))
  done
  $BB sleep 3

  while true; do
    grep -q '^ENABLED=1' "$CONF" 2>/dev/null || break
    $BB sh "$MODDIR/bin/lsg_daemon.sh"
    # 守护进程异常退出且仍处于开启状态时，稍后自动拉起
    grep -q '^ENABLED=1' "$CONF" 2>/dev/null || break
    $BB sleep 10
  done
) >/dev/null 2>&1 &
