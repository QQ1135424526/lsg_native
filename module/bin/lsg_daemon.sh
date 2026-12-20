#!/system/bin/sh
# ============================================================
# 锁屏手势·原生版 (lsg_native) —— KernelSU 守护进程
# 纯 root 原生实现，不依赖 LSPosed / Xposed：
#   监听触摸屏 evdev 事件 -> 识别「锁屏空白处双击」-> 注入电源键息屏
# ============================================================

STATE_DIR=/data/adb/lsg_native
CONF=$STATE_DIR/config.conf
RUN_DIR=$STATE_DIR/run
LOG=$STATE_DIR/daemon.log
PIDFILE=$RUN_DIR/daemon.pid
FIFO=$RUN_DIR/events.fifo

BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=busybox

mkdir -p "$RUN_DIR" 2>/dev/null

log() {
  echo "$(date '+%m-%d %H:%M:%S' 2>/dev/null) $*" >> "$LOG" 2>/dev/null
}

# ---------- 读取配置 ----------
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"

ENABLED=${ENABLED:-1}
TOP_DP=${TOP_DP:-12}
BOTTOM_DP=${BOTTOM_DP:-24}
DOUBLE_TAP_MS=${DOUBLE_TAP_MS:-400}
TAP_MAX_MS=${TAP_MAX_MS:-260}
POS_TOL_DP=${POS_TOL_DP:-40}
MOVE_TOL_DP=${MOVE_TOL_DP:-12}
UDFPS_EXCLUDE=${UDFPS_EXCLUDE:-1}
UDFPS_REGION=${UDFPS_REGION:-}
TOUCH_DEV=${TOUCH_DEV:-}
POWER_DEV=${POWER_DEV:-}
WAKE_IGNORE_MS=${WAKE_IGNORE_MS:-800}
DEBUG=${DEBUG:-0}

[ "$ENABLED" = "1" ] || exit 0

# 数字兜底（防止配置写坏）
case "$TOP_DP" in ''|*[!0-9]*) TOP_DP=12 ;; esac
case "$BOTTOM_DP" in ''|*[!0-9]*) BOTTOM_DP=24 ;; esac
case "$DOUBLE_TAP_MS" in ''|*[!0-9]*) DOUBLE_TAP_MS=400 ;; esac
case "$TAP_MAX_MS" in ''|*[!0-9]*) TAP_MAX_MS=260 ;; esac
case "$POS_TOL_DP" in ''|*[!0-9]*) POS_TOL_DP=40 ;; esac
case "$MOVE_TOL_DP" in ''|*[!0-9]*) MOVE_TOL_DP=12 ;; esac
case "$WAKE_IGNORE_MS" in ''|*[!0-9]*) WAKE_IGNORE_MS=800 ;; esac

# ---------- 单实例检查 ----------
if [ -f "$PIDFILE" ]; then
  old=$(cat "$PIDFILE" 2>/dev/null)
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
    if tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null | $BB grep -q lsg_daemon; then
      exit 0
    fi
  fi
fi

# 日志瘦身
if [ -f "$LOG" ]; then
  sz=$($BB wc -c < "$LOG" 2>/dev/null)
  case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
  if [ "$sz" -gt 131072 ]; then
    $BB tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
fi

# ---------- 屏幕参数 ----------
eval "$(wm size 2>/dev/null | $BB awk '
  /Override size:/ { o=$3 }
  /Physical size:/ { p=$3 }
  END {
    s = (o != "" ? o : p)
    if (s == "") exit
    split(s, a, "x")
    printf "SCR_W=%s SCR_H=%s\n", a[1], a[2]
  }')"
eval "$(wm density 2>/dev/null | $BB awk '
  /Override density:/ { o=$3 }
  /Physical density:/ { p=$3 }
  END {
    d = (o != "" ? o : p)
    if (d == "") exit
    printf "DENSITY=%s\n", d
  }')"
[ -n "$SCR_W" ] || SCR_W=1220
[ -n "$SCR_H" ] || SCR_H=2656
[ -n "$DENSITY" ] || DENSITY=480

# ---------- 自动探测触摸屏 ----------
if [ -z "$TOUCH_DEV" ] || [ ! -e "$TOUCH_DEV" ]; then
  set -- $(getevent -pl 2>/dev/null | $BB awk '
    function flush() { if (dev != "" && hasx && direct) print dev, xmax, ymax }
    /^add device/ { flush(); dev=$4; sub(/:$/, "", dev); hasx=0; direct=0; xmax=0; ymax=0; next }
    /INPUT_PROP_DIRECT/ { direct=1 }
    /ABS_MT_POSITION_X/ { hasx=1; if (match($0, /max [0-9]+/)) xmax=substr($0, RSTART+4, RLENGTH-4) }
    /ABS_MT_POSITION_Y/ { if (match($0, /max [0-9]+/)) ymax=substr($0, RSTART+4, RLENGTH-4) }
    END { flush() }' | $BB head -n 1)
  TOUCH_DEV=$1
  ABS_X_MAX=$2
  ABS_Y_MAX=$3
else
  ABS_X_MAX=0
  ABS_Y_MAX=0
fi
[ -n "$TOUCH_DEV" ] || { log "startup: touchscreen not found, abort"; exit 1; }
[ -n "$ABS_X_MAX" ] && [ "$ABS_X_MAX" -gt 0 ] 2>/dev/null || ABS_X_MAX=121999
[ -n "$ABS_Y_MAX" ] && [ "$ABS_Y_MAX" -gt 0 ] 2>/dev/null || ABS_Y_MAX=265599

# ---------- 自动探测电源键设备 ----------
if [ -z "$POWER_DEV" ] || [ ! -e "$POWER_DEV" ]; then
  POWER_DEV=$(getevent -pl 2>/dev/null | $BB awk '
    function consider() { if (has && score > best) { best=score; bestdev=dev } }
    /^add device/ { consider(); dev=$4; sub(/:$/, "", dev); has=0; score=0; name=""; next }
    /name:/ {
      name=$0
      sub(/^[ \t]*name:[ \t]*"/, "", name)
      sub(/"[ \t]*$/, "", name)
    }
    /KEY_POWER/ {
      has=1
      if (name == "pmic_pwrkey") score=3
      else if (name == "gpio-keys") score=2
      else if (name ~ /pwrkey/) score=1
      else score=0
    }
    END { consider(); print bestdev }')
fi

# ---------- 防误触边距 / 容差（换算到原始触摸坐标）----------
# raw = px * ABS_MAX / SCR
TOP_RAW=$(( TOP_DP * DENSITY * ABS_X_MAX / (160 * SCR_W) ))
BOTTOM_RAW=$(( BOTTOM_DP * DENSITY * ABS_X_MAX / (160 * SCR_W) ))
MOVE_TOL_RAW=$(( MOVE_TOL_DP * DENSITY * ABS_X_MAX / (160 * SCR_W) ))
POS_TOL_RAW=$(( POS_TOL_DP * DENSITY * ABS_X_MAX / (160 * SCR_W) ))
[ "$MOVE_TOL_RAW" -ge 200 ] 2>/dev/null || MOVE_TOL_RAW=200
[ "$POS_TOL_RAW" -ge 400 ] 2>/dev/null || POS_TOL_RAW=400

# ---------- 屏下指纹区域（原始坐标圆：cx cy r）----------
FP_CX_RAW=0; FP_CY_RAW=0; FP_R_RAW=0
if [ "$UDFPS_EXCLUDE" = "1" ]; then
  FP_PX=""
  if [ -n "$UDFPS_REGION" ]; then
    FP_PX=$UDFPS_REGION
  else
    FP_PX=$(dumpsys window windows 2>/dev/null | $BB awk '
      /gxzw_touch/ { hit=1 }
      hit && /frame=\[/ {
        line=$0
        sub(/.*frame=\[/, "", line)
        sub(/\].*$/, "", line)
        n=split(line, a, /\]\[/)
        if (n < 2) exit
        split(a[1], p1, ","); split(a[2], p2, ",")
        cx=(p1[1]+p2[1])/2; cy=(p1[2]+p2[2])/2
        r=(p2[1]-p1[1])/2
        printf "%d %d %d\n", cx, cy, r
        exit
      }')
  fi
  if [ -z "$FP_PX" ]; then
    # 兜底：屏幕底部居中（本机实测 gxzw_touch = 496,1857 - 723,2084 @1220x2656）
    FP_PX="$(( SCR_W * 500 / 1000 )) $(( SCR_H * 742 / 1000 )) $(( SCR_W * 93 / 1000 ))"
  fi
  set -- $FP_PX
  FP_CX_RAW=$(( $1 * ABS_X_MAX / SCR_W ))
  FP_CY_RAW=$(( $2 * ABS_Y_MAX / SCR_H ))
  FP_R_RAW=$(( $3 * ABS_X_MAX / SCR_W ))
fi

# ---------- 事件状态 ----------
# 说明：触摸屏驱动会抑制「与上一次相同」的坐标事件，坐标靠事件流增量维护。
# 守护进程由开机服务拉起时驱动状态为 0/0，首次真实触摸必然上报 X/Y，因此初始为 0 即可。
x=0; y=0
cur_slot=0
down=0; released=0; multi=0; need_origin=0; tap_ignored=0
down_t=0; down_x=0; down_y=0
cand_t=0; cand_x=0; cand_y=0
cooldown_until=0
ignore_until=0
skip_first_tap=1

# ---------- 触发息屏 ----------
send_power() {
  if [ -n "$POWER_DEV" ] && [ -e "$POWER_DEV" ]; then
    sendevent "$POWER_DEV" 1 116 1 2>/dev/null
    sendevent "$POWER_DEV" 0 0 0 2>/dev/null
    $BB usleep 50000 2>/dev/null || sleep 0.05 2>/dev/null
    sendevent "$POWER_DEV" 1 116 0 2>/dev/null
    sendevent "$POWER_DEV" 0 0 0 2>/dev/null
  fi
  $BB usleep 350000 2>/dev/null || sleep 0.35 2>/dev/null
  case "$(dumpsys power 2>/dev/null | $BB grep -m1 'mWakefulness=')" in
    *Awake*)
      log "power inject had no effect, fallback to input keyevent 26"
      input keyevent 26 >/dev/null 2>&1
      ;;
  esac
}

try_sleep() {
  wnow=$($BB date +%s%3N 2>/dev/null)
  case "$wnow" in ''|*[!0-9]*) wnow=0 ;; esac
  if [ "$wnow" -gt 0 ] && [ "$wnow" -lt "$cooldown_until" ]; then return; fi

  # 1) 必须亮屏
  case "$(dumpsys power 2>/dev/null | $BB grep -m1 'mWakefulness=')" in
    *Awake*) ;;
    *) log "skip($1,$2): not awake"; return ;;
  esac

  # 1.5) 跟随系统设置「锁屏双击亮屏与息屏」开关（Settings.System: gesture_wakeup）
  #      官方实现 KeyguardCommonSettingsRepository.doubleTapToSleep 读取的就是这个键
  gw=$(settings get system gesture_wakeup 2>/dev/null | $BB tr -d '\r\n ')
  if [ "$gw" = "0" ]; then
    log "skip($1,$2): system gesture_wakeup is off"; return
  fi

  # 2) 必须停在锁屏，且未被全屏应用遮挡，且不在密码/图案输入界面
  dumpsys window 2>/dev/null > "$RUN_DIR/win.tmp"
  if ! $BB grep -q 'isKeyguardShowing=true' "$RUN_DIR/win.tmp"; then
    log "skip($1,$2): not keyguard"; return
  fi
  if $BB grep -q 'mKeyguardOccluded=true' "$RUN_DIR/win.tmp"; then
    log "skip($1,$2): keyguard occluded"; return
  fi
  if $BB grep -qE 'KeyguardBouncer|KeyguardPin|KeyguardPattern|KeyguardPassword' "$RUN_DIR/win.tmp"; then
    log "skip($1,$2): bouncer window"; return
  fi

  # 3) 密码/图案/指纹上滑后的凭证输入界面（bouncer）：HyperOS 4 中它没有独立窗口，
  #    只能从 SystemUI dump 的 mBouncerVisible 判断
  bv=$(dumpsys activity service com.android.systemui/.SystemUIService 2>/dev/null | $BB grep -m1 'mBouncerVisible=')
  case "$bv" in
    *mBouncerVisible=true*)
      log "skip($1,$2): bouncer showing"; return ;;
  esac

  if [ "$wnow" -gt 0 ]; then cooldown_until=$(( wnow + 1500 )); fi
  log "DOUBLE-TAP at raw($1,$2) -> sleep"
  send_power
}

# ---------- 单次点击判定 ----------
handle_tap() {
  up_t=$1
  # 刚被触摸唤醒（KEY_WAKEUP）后的忽略窗口：避免「双击亮屏」的第二次点击被误判为双击息屏
  if [ "$tap_ignored" = "1" ] || [ "$up_t" -lt "$ignore_until" ]; then
    [ "$DEBUG" = "1" ] && log "dbg ignore: wake window"
    cand_t=0; return
  fi
  # 守护进程启动后遇到的第一下触摸不作为双击候选（可能正处于用户操作中途）
  if [ "$skip_first_tap" = "1" ]; then
    skip_first_tap=0
    [ "$DEBUG" = "1" ] && log "dbg ignore: first tap after start"
    cand_t=0; return
  fi
  dur=$(( up_t - down_t ))
  [ "$DEBUG" = "1" ] && log "dbg tap down=($down_x,$down_y) up=($x,$y) dur=${dur}ms multi=$multi"
  if [ "$dur" -gt "$TAP_MAX_MS" ] || [ "$dur" -lt 0 ]; then
    [ "$DEBUG" = "1" ] && log "dbg reject: duration ${dur}ms"
    cand_t=0; return
  fi
  if [ "$multi" -eq 1 ]; then
    [ "$DEBUG" = "1" ] && log "dbg reject: multi-touch"
    cand_t=0; return
  fi
  dx=$(( x - down_x )); [ "$dx" -lt 0 ] && dx=$(( -dx ))
  dy=$(( y - down_y )); [ "$dy" -lt 0 ] && dy=$(( -dy ))
  if [ "$dx" -gt "$MOVE_TOL_RAW" ] || [ "$dy" -gt "$MOVE_TOL_RAW" ]; then
    [ "$DEBUG" = "1" ] && log "dbg reject: moved ${dx},${dy} > ${MOVE_TOL_RAW}"
    cand_t=0; return
  fi

  px=$down_x; py=$down_y
  # 顶部 / 底部防误触边距
  if [ "$py" -lt "$TOP_RAW" ] || [ "$py" -gt $(( ABS_Y_MAX - BOTTOM_RAW )) ]; then
    [ "$DEBUG" = "1" ] && log "dbg reject: margin y=${py} (top<${TOP_RAW}, bottom>${BOTTOM_RAW})"
    cand_t=0; return
  fi
  # 屏下指纹区域
  if [ "$FP_R_RAW" -gt 0 ]; then
    ddx=$(( px - FP_CX_RAW )); ddy=$(( py - FP_CY_RAW ))
    if [ $(( ddx * ddx + ddy * ddy )) -le $(( FP_R_RAW * FP_R_RAW )) ]; then
      [ "$DEBUG" = "1" ] && log "dbg reject: udfps area"
      cand_t=0; return
    fi
  fi

  # 与上一次有效点击配对
  if [ "$cand_t" -gt 0 ]; then
    gap=$(( down_t - cand_t ))
    pdx=$(( down_x - cand_x )); [ "$pdx" -lt 0 ] && pdx=$(( -pdx ))
    pdy=$(( down_y - cand_y )); [ "$pdy" -lt 0 ] && pdy=$(( -pdy ))
    [ "$DEBUG" = "1" ] && log "dbg pair? gap=${gap}ms posdiff=(${pdx},${pdy}) tol=${POS_TOL_RAW} dbl=${DOUBLE_TAP_MS}"
    if [ "$gap" -ge 0 ] && [ "$gap" -le "$DOUBLE_TAP_MS" ]; then
      if [ "$pdx" -le "$POS_TOL_RAW" ] && [ "$pdy" -le "$POS_TOL_RAW" ]; then
        cand_t=0
        try_sleep "$px" "$py"
        return
      fi
    fi
  fi
  cand_t=$down_t; cand_x=$down_x; cand_y=$down_y
}

# ---------- 启动事件流 ----------
$BB rm -f "$FIFO" 2>/dev/null
$BB mkfifo "$FIFO" 2>/dev/null || { log "startup: mkfifo failed"; exit 1; }
getevent -lt "$TOUCH_DEV" > "$FIFO" 2>/dev/null &
GE_PID=$!
echo "$GE_PID" > "$RUN_DIR/getevent.pid"
echo $$ > "$PIDFILE"

cleanup() {
  kill "$GE_PID" 2>/dev/null
  $BB rm -f "$FIFO" "$PIDFILE" "$RUN_DIR/getevent.pid" "$RUN_DIR/win.tmp" 2>/dev/null
  log "daemon stopped"
}
trap 'cleanup' EXIT
trap 'kill "$GE_PID" 2>/dev/null' TERM INT

log "daemon started pid=$$ touch=$TOUCH_DEV($ABS_X_MAX x $ABS_Y_MAX) power=$POWER_DEV screen=${SCR_W}x${SCR_H}@${DENSITY} top=${TOP_DP}dp bottom=${BOTTOM_DP}dp udfps=${FP_CX_RAW},${FP_CY_RAW},r${FP_R_RAW} dbl=${DOUBLE_TAP_MS}ms"

exec 3< "$FIFO"

while IFS= read -r line <&3; do
  set -- $line
  # 形如: [    1518.171382] EV_ABS       ABS_MT_TRACKING_ID   000000c9
  ts=${2%]}
  case "$ts" in
    *.*) ;;
    *) continue ;;
  esac
  sec=${ts%.*}; frac=${ts#*.}
  case "$sec" in ''|*[!0-9]*) continue ;; esac
  now=$(( sec * 1000 + (10#$frac) / 1000 ))

  case "$3" in
    EV_ABS)
      case "$4" in
        ABS_MT_SLOT) cur_slot=$(( 0x$5 )) ;;
        ABS_MT_TRACKING_ID)
          v=$(( 0x$5 ))
          if [ "$cur_slot" -eq 0 ]; then
            # 真实抬手时驱动上报 ffffffff(4294967295)，sendevent 注入时为 0
            if [ "$v" -ne 0 ] && [ "$v" -ne 4294967295 ]; then
              down=1; released=0; need_origin=1; down_t=$now
              tap_ignored=0
              [ "$now" -lt "$ignore_until" ] && tap_ignored=1
            else
              [ "$down" -eq 1 ] && released=1
            fi
          else
            [ "$v" -ne 0 ] && [ "$v" -ne 4294967295 ] && multi=1
          fi
          ;;
        ABS_MT_POSITION_X) [ "$cur_slot" -eq 0 ] && x=$(( 0x$5 )) ;;
        ABS_MT_POSITION_Y) [ "$cur_slot" -eq 0 ] && y=$(( 0x$5 )) ;;
      esac
      ;;
    EV_KEY)
      if [ "$4" = "BTN_TOUCH" ]; then
        if [ "$5" = "DOWN" ]; then
          down=1; released=0; need_origin=1; down_t=$now
          tap_ignored=0
          [ "$now" -lt "$ignore_until" ] && tap_ignored=1
        elif [ "$5" = "UP" ]; then
          [ "$down" -eq 1 ] && released=1
        fi
      elif [ "$4" = "KEY_WAKEUP" ]; then
        # 触摸把设备从息屏/AOD 唤醒：本次触摸及之后的短暂窗口内不参与双击判定
        if [ "$5" = "DOWN" ]; then
          ignore_until=$(( now + WAKE_IGNORE_MS ))
          cand_t=0
          [ "$DEBUG" = "1" ] && log "dbg KEY_WAKEUP -> ignore ${WAKE_IGNORE_MS}ms"
        fi
      fi
      ;;
    EV_SYN)
      if [ "$4" = "SYN_REPORT" ]; then
        if [ "$need_origin" -eq 1 ] && [ "$down" -eq 1 ]; then
          down_x=$x; down_y=$y; need_origin=0
        fi
        if [ "$released" -eq 1 ]; then
          if [ "$down" -eq 1 ]; then handle_tap "$now"; fi
          down=0; released=0; need_origin=0; multi=0; tap_ignored=0
        fi
      fi
      ;;
  esac
done

exit 0
