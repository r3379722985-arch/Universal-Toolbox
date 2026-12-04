#!/system/bin/sh
MODDIR="${0%/*}"
. "$MODDIR/scripts/charge_lib.sh"

CONF_DIR="/data/adb/universal_toolbox"
CONF_FILE="$CONF_DIR/config.conf"
TOOLBOX="$MODDIR/scripts/toolbox.sh"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
PID_FILE="$CONF_DIR/daemon.pid"

mkdir -p "$CONF_DIR" 2>/dev/null
if [ -f "$PID_FILE" ]; then
  _oldp=$(cat "$PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_oldp" ] && [ "$_oldp" != "$$" ] && kill -0 "$_oldp" 2>/dev/null; then
    _ouid=$(awk '/^Uid:/ {print $2}' "/proc/$_oldp/status" 2>/dev/null)
    _oexe=$(readlink "/proc/$_oldp/exe" 2>/dev/null || true)
    _ocmd=$(tr '\0' ' ' < "/proc/$_oldp/cmdline" 2>/dev/null || true)
    _match_old=0
    if [ -z "$_ouid" ] || [ "$_ouid" = "$(id -u 2>/dev/null || echo 0)" ]; then
      case "$_oexe" in "$MODDIR/bin/utb_chgd"|"$MODDIR/bin/utb_chgd (deleted)"|/data/adb/modules/universal_toolbox/bin/utb_chgd*) _match_old=1 ;; esac
      case " $_ocmd " in *" $MODDIR/service.sh "*|*" /data/adb/modules/universal_toolbox/service.sh "*|*" $MODDIR/bin/utb_chgd "*|*" /data/adb/modules/universal_toolbox/bin/utb_chgd "*) _match_old=1 ;; esac
    fi
    if [ "$_match_old" = "1" ]; then
      kill "$_oldp" 2>/dev/null
      sleep 1
      kill -0 "$_oldp" 2>/dev/null && kill -9 "$_oldp" 2>/dev/null
    fi
  fi
fi
echo "$$" > "$PID_FILE" 2>/dev/null
_SH_HW_LOCKED=0
trap '[ "$_SH_HW_LOCKED" = "1" ] && release_hw_lock; [ "$(cat "$PID_FILE" 2>/dev/null)" = "$$" ] && rm -f "$PID_FILE" 2>/dev/null' EXIT
trap '[ "$_SH_HW_LOCKED" = "1" ] && release_hw_lock; exit 0' INT TERM HUP

_bw=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_bw" -lt 180 ]; do
  sleep 2
  _bw=$((_bw + 2))
done
[ "$_bw" -ge 180 ] && log_charge_event "BOOT_WARN" "sys.boot_completed timeout (180s), continuing"
sleep 10

[ -f "$CONF_FILE" ] && . "$CONF_FILE"
: "${BOOTFIX_ENABLE:=1}"
[ "$BOOTFIX_ENABLE" = "1" ] && [ -f "$CONF_DIR/bootfix_tasks.conf" ] && sh "$TOOLBOX" run_bootfix >/dev/null 2>&1
if acquire_hw_lock; then _SH_HW_LOCKED=1; probe_slow_charge_node >/dev/null 2>&1; probe_volt_node >/dev/null 2>&1; release_hw_lock; _SH_HW_LOCKED=0; fi

if [ -f "$CONF_FILE" ]; then
  . "$CONF_FILE"
  _skip_boot_ref=0
  if [ -f "$CONF_DIR/.low_bat_refresh_owned" ] && [ "${LOW_BAT_GUARD:-0}" = "1" ] && [ "$(is_cable_attached)" = "0" ] && [ "$(read_num /sys/class/power_supply/battery/capacity)" -lt 25 ]; then
    _skip_boot_ref=1
  fi
  [ "$_skip_boot_ref" = "0" ] && [ -n "$REFRESH_MODE" ] && [ "$REFRESH_MODE" != "keep" ] && sh "$TOOLBOX" set_refresh "$REFRESH_MODE" >/dev/null 2>&1
  [ -n "$ANIM_SCALE" ] && [ "$ANIM_SCALE" != "keep" ] && sh "$TOOLBOX" set_anim "$ANIM_SCALE" >/dev/null 2>&1
  [ -n "$HAPTIC_MODE" ] && [ "$HAPTIC_MODE" != "keep" ] && sh "$TOOLBOX" set_haptic "$HAPTIC_MODE" >/dev/null 2>&1
  [ "$TELEMETRY_KILL" = "1" ] && sh "$TOOLBOX" set_telemetry_kill 1 >/dev/null 2>&1
  [ -n "$TCP_CC" ] && [ "$TCP_CC" != "keep" ] && sh "$TOOLBOX" set_tcp_cc "$TCP_CC" >/dev/null 2>&1
  [ "$TCP_TUNE" = "1" ] && sh "$TOOLBOX" set_tcp_tune 1 >/dev/null 2>&1
  [ -n "$IO_SCHED" ] && [ "$IO_SCHED" != "keep" ] && sh "$TOOLBOX" set_io_sched "$IO_SCHED" >/dev/null 2>&1
  [ "$WIFI_NOSLEEP" = "1" ] && sh "$TOOLBOX" set_wifi_nosleep 1 >/dev/null 2>&1
  [ -n "$DNS_MODE" ] && [ "$DNS_MODE" != "keep" ] && sh "$TOOLBOX" set_dns "$DNS_MODE" >/dev/null 2>&1
  if ! is_module_active "Frosty"; then
    [ "$GMS_DOZE" = "1" ] && sh "$TOOLBOX" set_gms_doze 1 >/dev/null 2>&1
    [ -n "$DOZE_MODE" ] && [ "$DOZE_MODE" != "keep" ] && sh "$TOOLBOX" set_doze_mode "$DOZE_MODE" >/dev/null 2>&1
    [ "$LOGD_SILENCE" = "1" ] && sh "$TOOLBOX" set_logd 1 >/dev/null 2>&1
    [ "$WQ_POWER_EFF" = "1" ] && sh "$TOOLBOX" set_wq_eff 1 >/dev/null 2>&1
  fi
  if [ -f "$CONF_DIR/.low_bat_refresh_owned" ]; then
    _bcap=$(read_num /sys/class/power_supply/battery/capacity)
    _saved_lbr=$(read_str "$CONF_DIR/.low_bat_refresh_owned")
    if [ "$(is_cable_attached)" = "1" ] || [ "$_bcap" -ge 25 ] || [ "${LOW_BAT_GUARD:-0}" != "1" ]; then
      _tgt_ref="$_saved_lbr"
      [ -n "$REFRESH_MODE" ] && [ "$REFRESH_MODE" != "keep" ] && _tgt_ref="$REFRESH_MODE"
      case "$_tgt_ref" in
        60|120) sh "$TOOLBOX" _apply_refresh_raw "$_tgt_ref" >/dev/null 2>&1 && rm -f "$CONF_DIR/.low_bat_refresh_owned" 2>/dev/null ;;
        *) sh "$TOOLBOX" _apply_refresh_raw auto >/dev/null 2>&1 && rm -f "$CONF_DIR/.low_bat_refresh_owned" 2>/dev/null ;;
      esac
    else
      SAVED_REFRESH="${_saved_lbr:-${REFRESH_MODE:-keep}}"
      sh "$TOOLBOX" _apply_refresh_raw 60 >/dev/null 2>&1 && LOW_BAT_ACTIVE=1
    fi
  fi
fi

post_bypass_notify() {
  [ "${BYPASS_NOTIFY:-0}" = "1" ] || return 0
  if [ "$1" = "1" ]; then
    cmd notification post -t "通用控充保护已介入" "universal_chg_tag" "$2" </dev/null >/dev/null 2>&1
  else
    cmd notification post -t "通用控充已恢复正常充电" "universal_chg_tag" "$2" </dev/null >/dev/null 2>&1
  fi
}

format_pause_desc() {
  _f_be="$1"; _f_ctx="$2"
  load_custom_nodes
  case "$_f_be" in
    bypass|mtk_bypass|proc_bypass) echo "${_f_ctx}：硬件旁路直供 (${_f_be})" ;;
    custom)
      if [ "$CUSTOM_PAUSE_IS_BYPASS" = "1" ]; then
        echo "${_f_ctx}：自定义硬件旁路直供 (custom)"
      else
        echo "${_f_ctx}：自定义节点暂停充电 (custom)"
      fi ;;
    night_charging) echo "${_f_ctx}：夜间停充保护 (${_f_be})" ;;
    *) echo "${_f_ctx}：暂停充电（${_f_be}，实际旁路或电池供电取决于内核驱动）" ;;
  esac
}

is_game_foreground() {
  [ -s "$GAME_PKGS_FILE" ] || { echo 0; return; }
  top_win=$(dumpsys window displays </dev/null 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -n 2)
  [ -z "$top_win" ] && top_win=$(dumpsys window </dev/null 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -n 2)
  [ -z "$top_win" ] && { echo 0; return; }
  _tw_tok=$(printf ' %s ' "$top_win" | tr -c 'a-zA-Z0-9._-' ' ')
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(printf '%s' "$pkg" | tr -d '\r')
    case "$pkg" in ""|\#*) continue ;; esac
    case "$_tw_tok" in *" ${pkg} "*) echo 1; return ;; esac
  done < "$GAME_PKGS_FILE"
  echo 0
}

# 导出本地时区 POSIX TZ，避免静态 musl 二进制与 Shell 回退按 UTC 误判睡眠充电窗口
unichg_export_tz

# v2.0.0：单 PID 原地 exec 切换至零依赖纯 C 事件驱动守护；二进制缺失或架构不匹配时无缝回退 Shell 守护
NATIVE_CHGD="$MODDIR/bin/utb_chgd"
if [ -x "$NATIVE_CHGD" ] && "$NATIVE_CHGD" --version >/dev/null 2>&1; then
  trap - EXIT INT TERM HUP
  exec "$NATIVE_CHGD" --conf-dir "$CONF_DIR" --toolbox "$TOOLBOX"
fi

log_charge_event "START" "service.sh shell fallback daemon"
PAUSED=0; PAUSE_CAUSE=""; UNPLUG_STREAK=0; : "${LOW_BAT_ACTIVE:=0}" "${SAVED_REFRESH:=}"

restore_low_bat_refresh_sh() {
  _rlb_f="$CONF_DIR/.low_bat_refresh_owned"
  [ -r "$_rlb_f" ] && _rlb_s=$(read_str "$_rlb_f") || _rlb_s="$SAVED_REFRESH"
  _rlb_tgt="auto"
  case "$_rlb_s" in
    60|120) _rlb_tgt="$_rlb_s" ;;
    *) case "$REFRESH_MODE" in 60|120) _rlb_tgt="$REFRESH_MODE" ;; esac ;;
  esac
  if sh "$TOOLBOX" _apply_refresh_raw "$_rlb_tgt" >/dev/null 2>&1; then
    rm -f "$_rlb_f" 2>/dev/null
    LOW_BAT_ACTIVE=0
  fi
}

shell_daemon_tick() {
  NEXT_SLEEP=15
  if is_charge_test_locked; then
    NEXT_SLEEP=2; return 0
  fi
  CHARGE_LIMIT=0; CHARGE_RESUME_DELTA=3; CHARGE_VOLT_MV=0; CHARGE_BACKEND=auto; THERMAL_GUARD=0; THERMAL_BYPASS_TEMP=0
  GAME_BYPASS=0; BYPASS_FORCE=0; BYPASS_NOTIFY=0; SLOW_CHARGE_MA=0
  OVERRIDE_FULL=0; LOW_BAT_GUARD=0; REFRESH_MODE=keep; STEP_THERMAL_LIMIT=0; THERMAL_TARGET_TEMP=0; SLEEP_CHARGE_WIN=off
  [ -f "$CONF_FILE" ] && . "$CONF_FILE"

  if [ "$(is_cable_attached)" = "0" ]; then
    UNPLUG_STREAK=$((UNPLUG_STREAK + 1))
    if [ "$UNPLUG_STREAK" -ge 2 ]; then
      changed=0
      [ "$OVERRIDE_FULL" = "1" ] && { atomic_set_conf_key "$CONF_FILE" "OVERRIDE_FULL" "0"; changed=1; }
      [ "$BYPASS_FORCE" = "1" ] && { atomic_set_conf_key "$CONF_FILE" "BYPASS_FORCE" "0"; changed=1; }
      [ -f "$CONF_DIR/.orig_charge_limit" ] && apply_slow_charge_ma 0 >/dev/null 2>&1
      [ -f "$CONF_DIR/.orig_volt_limit" ] && apply_charge_volt_mv 0 >/dev/null 2>&1
      if [ "$PAUSED" = "1" ] || [ "$changed" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
        if resume_all_charging; then
          [ "$PAUSED" = "1" ] && { post_bypass_notify 0 "已物理拔线，恢复默认充电策略"; log_charge_event "RESUME" "unplugged"; }
          PAUSED=0; PAUSE_CAUSE=""
        fi
      fi
      if [ ! -f "$CONF_DIR/.orig_charge_limit" ]; then
        if [ -f "$CONF_DIR/.sleep_slow_owned" ] || [ -f "$CONF_DIR/.step_therm_level" ] || [ -f "$CONF_DIR/.active_slow_ma" ]; then
          rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
        fi
      fi
      if [ "$LOW_BAT_GUARD" = "1" ]; then
        cap=$(read_num /sys/class/power_supply/battery/capacity)
        if [ "$cap" -gt 0 ] && [ "$cap" -le 20 ] && [ "$LOW_BAT_ACTIVE" = "0" ]; then
          SAVED_REFRESH="$REFRESH_MODE"
          if sh "$TOOLBOX" _apply_refresh_raw 60 >/dev/null 2>&1; then
            printf '%s\n' "${SAVED_REFRESH:-keep}" > "$CONF_DIR/.low_bat_refresh_owned" 2>/dev/null
            LOW_BAT_ACTIVE=1
          fi
        elif [ "$cap" -ge 25 ] && { [ "$LOW_BAT_ACTIVE" = "1" ] || [ -f "$CONF_DIR/.low_bat_refresh_owned" ]; }; then
          restore_low_bat_refresh_sh
        fi
      elif [ "$LOW_BAT_ACTIVE" = "1" ] || [ -f "$CONF_DIR/.low_bat_refresh_owned" ]; then
        restore_low_bat_refresh_sh
      fi
      [ "$(is_screen_on)" = "0" ] && NEXT_SLEEP=60 || NEXT_SLEEP=20
    else
      NEXT_SLEEP=3
    fi
    return 0
  fi

  UNPLUG_STREAK=0
  if [ "$LOW_BAT_ACTIVE" = "1" ] || [ -f "$CONF_DIR/.low_bat_refresh_owned" ]; then
    restore_low_bat_refresh_sh
  fi

  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp=$(read_num /sys/class/power_supply/battery/temp)
  if [ "${CHARGE_VOLT_MV:-0}" -ge 3900 ] 2>/dev/null && [ "$OVERRIDE_FULL" != "1" ]; then apply_charge_volt_mv "$CHARGE_VOLT_MV" >/dev/null 2>&1; elif [ -f "$CONF_DIR/.orig_volt_limit" ]; then apply_charge_volt_mv 0 >/dev/null 2>&1; fi
  apply_smart_slow_charge "$SLOW_CHARGE_MA" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$cap" "$temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"

  # P36b: 插线低电 ≤ 15% 强制防关机红线（保留 43℃ 紧急电池安全温控）
  if [ "$cap" -gt 0 ] && [ "$cap" -le 15 ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
      if pause_charging_with "$be" && [ "$(is_charge_paused_owned)" = "1" ]; then
        [ "$PAUSED" = "0" ] && post_bypass_notify 1 "电池达到 43℃ 紧急温控暂停"
        PAUSED=1; PAUSE_CAUSE="thermal"
      fi
    else
      [ "$BYPASS_FORCE" = "1" ] && atomic_set_conf_key "$CONF_FILE" "BYPASS_FORCE" "0"
      if [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
        if resume_all_charging; then
          post_bypass_notify 0 "电量仅 ${cap}%，触发防关机红线已放行充电"
          PAUSED=0; PAUSE_CAUSE=""
        fi
      fi
    fi
    NEXT_SLEEP=10; return 0
  fi

  if [ "$BYPASS_FORCE" = "1" ]; then
    be=$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")
    if pause_charging_with "$be" && [ "$(is_charge_paused_owned)" = "1" ]; then
      [ "$PAUSED" = "0" ] && post_bypass_notify 1 "$(format_pause_desc "$be" "手动停充")"
      PAUSED=1; PAUSE_CAUSE="force"
    fi
    NEXT_SLEEP=6; return 0
  fi

  if [ "$OVERRIDE_FULL" = "1" ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
      if pause_charging_with "$be" && [ "$(is_charge_paused_owned)" = "1" ]; then
        [ "$PAUSED" = "0" ] && post_bypass_notify 1 "电池达到 43℃ 紧急温控暂停"
        PAUSED=1; PAUSE_CAUSE="thermal"
      fi
    elif [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
      if resume_all_charging; then
        [ "$PAUSED" = "1" ] && { post_bypass_notify 0 "临时充满放行中"; log_charge_event "RESUME" "override_full"; }
        PAUSED=0; PAUSE_CAUSE=""
      fi
    fi
    NEXT_SLEEP=10; return 0
  fi

  has_policy=0
  [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && has_policy=1
  [ "$THERMAL_GUARD" = "1" ] && has_policy=1
  [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && has_policy=1
  [ "$GAME_BYPASS" = "1" ] && has_policy=1

  if [ "$PAUSED" = "1" ] && [ ! -s "$CHG_PAUSE_OWNED" ]; then
    PAUSED=0; PAUSE_CAUSE=""
  elif [ "$PAUSED" = "0" ] && [ -s "$CHG_PAUSE_OWNED" ]; then
    PAUSED=1
    if [ -z "$PAUSE_CAUSE" ]; then
      if [ "$BYPASS_FORCE" = "1" ]; then PAUSE_CAUSE="force"
      elif [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null; then PAUSE_CAUSE="limit"
      fi
    fi
  fi
  if [ "$has_policy" = "1" ]; then
    scr_on=$(is_screen_on)
    need_pause=0; new_reason=""; purpose="limit"; new_cause=""
    if [ "$GAME_BYPASS" = "1" ] && [ "$scr_on" = "1" ] && [ "$(is_game_foreground)" = "1" ]; then
      need_pause=1; new_reason="前台游戏 (${cap}%)"; purpose="bypass"; new_cause="game"
    elif [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $((THERMAL_BYPASS_TEMP * 10)) ]; then
      need_pause=1; new_reason="电池达到 ${THERMAL_BYPASS_TEMP}℃ 高温保护"; purpose="bypass"; new_cause="tb"
    elif [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 420 ]; then
      need_pause=1; new_reason="电池 ≥ 42℃ 紧急高温"; new_cause="thermal"
    elif [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge "$CHARGE_LIMIT" ]; then
      need_pause=1; new_reason="已达 ${CHARGE_LIMIT}% 充电上限"; new_cause="limit"
    fi

    if [ "$need_pause" = "1" ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "$purpose")
      if pause_charging_with "$be" && [ "$(is_charge_paused_owned)" = "1" ]; then
        [ "$PAUSED" = "0" ] && { post_bypass_notify 1 "$(format_pause_desc "$be" "$new_reason")"; log_charge_event "PAUSE" "${new_cause} (${be}, ${cap}%)"; }
        PAUSED=1; PAUSE_CAUSE="$new_cause"
      fi
    elif [ "$PAUSED" = "1" ]; then
      can_resume=1
      case "$PAUSE_CAUSE" in
        limit)
          _crd="${CHARGE_RESUME_DELTA:-3}"; case "$_crd" in [1-9]|1[0-9]|20) ;; *) _crd=3 ;; esac
          [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -gt $((CHARGE_LIMIT - _crd)) ] && can_resume=0 ;;
        thermal)
          [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -gt 390 ] && can_resume=0 ;;
        tb)
          [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -gt $(( (THERMAL_BYPASS_TEMP - 2) * 10 )) ] && can_resume=0 ;;
        game|force|"")
          can_resume=1 ;;
      esac
      if [ "$can_resume" = "1" ]; then
        if resume_all_charging; then
          post_bypass_notify 0 "保护条件已解除，恢复正常充电"
          log_charge_event "RESUME" "policy cleared"
          PAUSED=0; PAUSE_CAUSE=""
        fi
      else
        _kp="limit"; [ "$PAUSE_CAUSE" = "tb" ] && _kp="bypass"
        pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "$_kp")"
      fi
    fi
    near_thr=0
    [ "$GAME_BYPASS" = "1" ] && [ "$scr_on" = "1" ] && near_thr=1
    [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge $((CHARGE_LIMIT - 8)) ] && near_thr=1
    [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $(( (THERMAL_BYPASS_TEMP - 2) * 10 )) ] && near_thr=1
    [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 390 ] && near_thr=1
    { [ "$STEP_THERMAL_LIMIT" = "1" ] || [ "${THERMAL_TARGET_TEMP:-0}" -gt 0 ] 2>/dev/null; } && [ "$temp" -ge 340 ] && near_thr=1
    [ "$PAUSED" = "1" ] && [ "$PAUSE_CAUSE" != "limit" ] && near_thr=1
    if [ "$PAUSED" = "1" ] && [ "$PAUSE_CAUSE" = "limit" ] && [ "$scr_on" = "0" ]; then
      NEXT_SLEEP=20
    elif [ "$near_thr" = "1" ]; then
      [ "$scr_on" = "0" ] && NEXT_SLEEP=12 || NEXT_SLEEP=6
    else
      [ "$scr_on" = "0" ] && NEXT_SLEEP=30 || NEXT_SLEEP=15
    fi
  else
    if ! is_charge_test_locked; then
      if [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
        resume_all_charging && { PAUSED=0; PAUSE_CAUSE=""; }
      fi
    fi
    if { [ "$STEP_THERMAL_LIMIT" = "1" ] || [ "${THERMAL_TARGET_TEMP:-0}" -gt 0 ] 2>/dev/null; } && [ "$temp" -ge 340 ]; then NEXT_SLEEP=10; else NEXT_SLEEP=20; fi
  fi

}

while true; do
  if acquire_hw_lock; then
    _SH_HW_LOCKED=1
    shell_daemon_tick
    release_hw_lock
    _SH_HW_LOCKED=0
    sleep "${NEXT_SLEEP:-15}"
  else
    sleep 1
  fi
done
