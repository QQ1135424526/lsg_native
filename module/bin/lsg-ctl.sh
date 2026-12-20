#!/system/bin/sh
# 锁屏手势·原生版 控制脚本
# 用法: lsg-ctl.sh status|on|off|toggle|restart|set KEY=VALUE...|log [行数]

BIN_DIR=${0%/*}
DAEMON=$BIN_DIR/lsg_daemon.sh
STATE_DIR=/data/adb/lsg_native
CONF=$STATE_DIR/config.conf
RUN_DIR=$STATE_DIR/run
LOG=$STATE_DIR/daemon.log
PIDFILE=$RUN_DIR/daemon.pid

BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=busybox

[ -f "$CONF" ] || $BB cp "$BIN_DIR/../config.default" "$CONF" 2>/dev/null

conf_get() {
  $BB sed -n "s/^$1=//p" "$CONF" 2>/dev/null | $BB head -n 1
}

conf_set() {
  k=$1; v=$2
  $BB awk -v k="$k" -v v="$v" '
    BEGIN { done=0 }
    index($0, k"=") == 1 { print k"="v; done=1; next }
    { print }
    END { if (!done) print k"="v }
  ' "$CONF" > "$CONF.tmp" 2>/dev/null && $BB mv "$CONF.tmp" "$CONF"
}

daemon_pid() {
  p=$($BB cat "$PIDFILE" 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
    echo "$p"
  fi
}

start_daemon() {
  if [ -n "$(daemon_pid)" ]; then return 0; fi
  $BB mkdir -p "$RUN_DIR" 2>/dev/null
  $BB nohup $BB sh "$DAEMON" >/dev/null 2>&1 &
  $BB sleep 1
  [ -n "$(daemon_pid)" ]
}

stop_daemon() {
  p=$($BB cat "$PIDFILE" 2>/dev/null)
  [ -n "$p" ] && kill "$p" 2>/dev/null
  g=$($BB cat "$RUN_DIR/getevent.pid" 2>/dev/null)
  [ -n "$g" ] && kill "$g" 2>/dev/null
  $BB sleep 0.6
  $BB rm -f "$PIDFILE" "$RUN_DIR/getevent.pid" "$RUN_DIR/events.fifo" 2>/dev/null
}

print_status() {
  e=$(conf_get ENABLED)
  p=$(daemon_pid)
  echo "=== 锁屏手势·原生版 ==="
  if [ "$e" = "1" ]; then
    if [ -n "$p" ]; then
      echo "开关: 已开启（守护进程运行中 pid=$p）"
    else
      echo "开关: 已开启（守护进程未运行）"
    fi
  else
    echo "开关: 已关闭"
  fi
  echo "防误触边距: 顶部 $(conf_get TOP_DP)dp / 底部 $(conf_get BOTTOM_DP)dp"
  echo "双击间隔上限: $(conf_get DOUBLE_TAP_MS)ms  单次点击上限: $(conf_get TAP_MAX_MS)ms"
  if [ "$(conf_get UDFPS_EXCLUDE)" = "1" ]; then
    echo "指纹区排除: 开"
  else
    echo "指纹区排除: 关"
  fi
  echo "最近日志:"
  $BB tail -n 3 "$LOG" 2>/dev/null | $BB sed 's/^/  /'
}

toggle() {
  e=$(conf_get ENABLED)
  if [ "$e" = "1" ]; then
    conf_set ENABLED 0
    stop_daemon
    echo "已关闭锁屏双击息屏"
  else
    conf_set ENABLED 1
    if start_daemon; then
      echo "已开启锁屏双击息屏"
    else
      echo "已开启，但守护进程启动失败，请查看日志: $LOG"
    fi
  fi
  echo
  print_status
}

cmd_set() {
  for kv in "$@"; do
    k=${kv%%=*}
    v=${kv#*=}
    case "$k" in
      ENABLED|TOP_DP|BOTTOM_DP|DOUBLE_TAP_MS|TAP_MAX_MS|POS_TOL_DP|MOVE_TOL_DP|UDFPS_EXCLUDE|UDFPS_REGION|TOUCH_DEV|POWER_DEV|WAKE_IGNORE_MS|DEBUG)
        conf_set "$k" "$v"
        echo "已设置 $k=$v"
        ;;
      *)
        echo "未知配置项: $k"
        return 1
        ;;
    esac
  done
  if [ "$(conf_get ENABLED)" = "1" ]; then
    stop_daemon
    start_daemon
  fi
}

usage() {
  echo "用法: lsg-ctl.sh status|on|off|toggle|restart|log [行数]"
  echo "      lsg-ctl.sh set KEY=VALUE [KEY=VALUE ...]"
  echo "可配置项: ENABLED TOP_DP BOTTOM_DP DOUBLE_TAP_MS TAP_MAX_MS POS_TOL_DP"
  echo "          MOVE_TOL_DP UDFPS_EXCLUDE UDFPS_REGION TOUCH_DEV POWER_DEV"
  echo "          WAKE_IGNORE_MS DEBUG"
}

case "$1" in
  status) print_status ;;
  on)
    conf_set ENABLED 1
    if start_daemon; then echo "已开启锁屏双击息屏"; else echo "守护进程启动失败，请查看日志: $LOG"; fi
    print_status
    ;;
  off)
    conf_set ENABLED 0
    stop_daemon
    echo "已关闭锁屏双击息屏"
    print_status
    ;;
  toggle) toggle ;;
  restart)
    stop_daemon
    if [ "$(conf_get ENABLED)" = "1" ]; then
      if start_daemon; then echo "已重启守护进程"; else echo "启动失败，请查看日志: $LOG"; fi
    else
      echo "当前为关闭状态，未启动"
    fi
    ;;
  set)
    shift
    cmd_set "$@"
    ;;
  log) $BB tail -n "${2:-20}" "$LOG" 2>/dev/null ;;
  *) usage ;;
esac
