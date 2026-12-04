#!/system/bin/sh
ui_print "*************************************************"
ui_print "  全机型通用极客控充与系统工具箱 v2.0.0           "
ui_print "  C 事件驱动引擎 · 整数 PI 恒温 · 零侵入默认配置  "
ui_print "*************************************************"

CONF_DIR="/data/adb/universal_toolbox"
CONF_FILE="$CONF_DIR/config.conf"
CUSTOM_NODES="$CONF_DIR/custom_nodes.conf"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
ART_PKGS_FILE="$CONF_DIR/art_pkgs.list"
BOOTFIX_TASKS="$CONF_DIR/bootfix_tasks.conf"

mkdir -p "$CONF_DIR"
[ -f "$CONF_DIR/.chg_paused_owned" ] && [ ! -s "$CONF_DIR/.chg_paused_owned" ] && rm -f "$CONF_DIR/.chg_paused_owned" 2>/dev/null

DEFAULTS="CHARGE_LIMIT=0 CHARGE_RESUME_DELTA=3 CHARGE_VOLT_MV=0 CHARGE_BACKEND=auto THERMAL_GUARD=0 THERMAL_BYPASS_TEMP=0 GAME_BYPASS=0 BYPASS_FORCE=0 BYPASS_NOTIFY=0 SLOW_CHARGE_MA=0 OVERRIDE_FULL=0 ACTION_MODE=lock LOW_BAT_GUARD=0 BOOTFIX_ENABLE=1 REFRESH_MODE=keep ANIM_SCALE=keep HAPTIC_MODE=keep TCP_CC=keep TCP_TUNE=0 IO_SCHED=keep WIFI_NOSLEEP=0 DNS_MODE=keep DOZE_MODE=keep LOGD_SILENCE=0 WQ_POWER_EFF=0 TELEMETRY_KILL=0 GMS_DOZE=0 STEP_THERMAL_LIMIT=0 THERMAL_TARGET_TEMP=0 SLEEP_CHARGE_WIN=off"

if [ ! -f "$CONF_FILE" ]; then
  : > "$CONF_FILE"
  for kv in $DEFAULTS; do
    echo "$kv" >> "$CONF_FILE"
  done
  ui_print "- 已初始化 v2.0.0 零侵入默认配置"
else
  _ctmp="${CONF_FILE}.crlf.$$"
  tr -d '\r' < "$CONF_FILE" > "$_ctmp" 2>/dev/null && [ -s "$_ctmp" ] && mv -f "$_ctmp" "$CONF_FILE" 2>/dev/null || rm -f "$_ctmp" 2>/dev/null
  for kv in $DEFAULTS; do
    key="${kv%%=*}"
    grep -q "^${key}=" "$CONF_FILE" || echo "$kv" >> "$CONF_FILE"
  done
  ui_print "- 已保留现有配置并平滑升级至 v2.0.0"
fi

if [ ! -f "$CUSTOM_NODES" ]; then
  cat << 'EOF' > "$CUSTOM_NODES"
# 自定义控充节点覆盖配置（留空则走内置多厂商自动探针，也可在 WebUI 向导中可视化配置）
# PAUSE_NODE=/sys/class/power_supply/battery/input_suspend
# PAUSE_VAL=1
# RESUME_VAL=0
# PAUSE_IS_BYPASS=0
# SLOW_NODE=/sys/class/power_supply/battery/constant_charge_current_max
# VOLT_NODE=/sys/class/power_supply/battery/voltage_max
EOF
fi

[ -f "$GAME_PKGS_FILE" ] || printf '%s\n' com.miHoYo.Yuanshen com.miHoYo.hkrpg com.miHoYo.Nap com.kurogame.mingchao com.tencent.tmgp.sgame com.tencent.tmgp.pubgmhd com.tencent.lolm com.Hypergryph.Arknights > "$GAME_PKGS_FILE"
[ -f "$ART_PKGS_FILE" ] || printf '%s\n' com.tencent.mm com.tencent.mobileqq tv.danmaku.bili com.coolapk.market com.android.systemui > "$ART_PKGS_FILE"
[ -f "$BOOTFIX_TASKS" ] || printf '%s\n' "# 开机自愈任务清单（每行一条命令，# 为注释）" > "$BOOTFIX_TASKS"

set_perm_recursive "$MODPATH" 0 0 0755 0644
chmod 0755 "$MODPATH/service.sh" "$MODPATH/action.sh" "$MODPATH/uninstall.sh" "$MODPATH/scripts/toolbox.sh" "$MODPATH/scripts/charge_lib.sh"
[ -f "$MODPATH/bin/utb_chgd" ] && chmod 0755 "$MODPATH/bin/utb_chgd"

. "$MODPATH/scripts/charge_lib.sh"
_bes=$(list_charge_backends)
_sn=$(probe_slow_charge_node_ro)
_vn=$(probe_volt_node_ro)
ui_print "- 探测到控充后端: ${_bes:-无（可在 WebUI 自定义节点向导中配置）}"
ui_print "- 探测到限流节点: ${_sn:-当前内核无可写限流节点}"
ui_print "- 探测到限压节点: ${_vn:-当前内核无可写电压上限节点}"
if [ -x "$MODPATH/bin/utb_chgd" ] && "$MODPATH/bin/utb_chgd" --version >/dev/null 2>&1; then
  ui_print "- 守护引擎: $("$MODPATH/bin/utb_chgd" --version 2>/dev/null)（纯 C 零轮询事件驱动）"
else
  ui_print "- 守护引擎: Shell 自动回退模式（未检测到兼容的 ARM64 原生二进制）"
fi
ui_print "✅ 全机型通用极客工具箱 v2.0.0 安装完成！重启后生效。"
