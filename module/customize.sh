#!/system/bin/sh
# KernelSU 安装脚本：刷入时执行
if ! command -v ui_print >/dev/null 2>&1; then
  ui_print() { echo "$@"; }
fi

STATE_DIR=/data/adb/lsg_native
CONF=$STATE_DIR/config.conf

ui_print "*******************************"
ui_print " 锁屏手势·原生版 (KernelSU)"
ui_print " 纯原生双击息屏 · 无需 LSPosed"
ui_print "*******************************"

chmod 755 "$MODPATH/bin/lsg_daemon.sh" "$MODPATH/bin/lsg-ctl.sh" "$MODPATH/service.sh" "$MODPATH/action.sh" 2>/dev/null
chmod 644 "$MODPATH/config.default" "$MODPATH/module.prop" 2>/dev/null

mkdir -p "$STATE_DIR/run" 2>/dev/null

if [ ! -f "$CONF" ]; then
  cp "$MODPATH/config.default" "$CONF" 2>/dev/null
  chmod 600 "$CONF" 2>/dev/null
  ui_print "- 已写入默认配置: $CONF"
else
  ui_print "- 保留已有配置: $CONF"
fi

ui_print "- 安装完成，重启后自动生效"
ui_print "- 模块页点「执行」可切换开关并查看状态"
ui_print "- 命令行: su -c sh /data/adb/modules/lsg_native/bin/lsg-ctl.sh status"
