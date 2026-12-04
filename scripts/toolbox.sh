#!/system/bin/sh
CONF_DIR="/data/adb/universal_toolbox"
CONF_FILE="$CONF_DIR/config.conf"

if [ "$1" = "fast_status" ]; then
  _utb_bin="${0%/*}/../bin/utb_chgd"
  if [ -x "$_utb_bin" ]; then
    "$_utb_bin" --fast-status --conf-dir "$CONF_DIR" 2>/dev/null && exit 0
  fi
  _rnum() {
    _v=""
    [ -r "$1" ] && read -r _v _ < "$1" 2>/dev/null
    case "$_v" in
      ""|-|*[!0-9-]*|?*-*) _v=0 ;;
      -0*)
        _v="${_v#-}"
        while [ "${_v#0}" != "$_v" ] && [ -n "${_v#0}" ]; do _v="${_v#0}"; done
        [ "$_v" = "0" ] || _v="-$_v" ;;
      0?*)
        while [ "${_v#0}" != "$_v" ] && [ -n "${_v#0}" ]; do _v="${_v#0}"; done ;;
    esac
  }
  _rstr() {
    _v=""
    [ -r "$1" ] && IFS= read -r _v < "$1" 2>/dev/null
  }
  _jstr() {
    _v=$(printf '%s' "$_v" | tr '\r\n\t' '   ' | sed 's/[[:cntrl:]]/ /g; s/\\/\\\\/g; s/"/\\"/g')
  }

  _rnum /sys/class/power_supply/battery/capacity; _bl="$_v"
  _rnum /sys/class/power_supply/battery/temp; _bt="$_v"
  _rnum /sys/class/power_supply/battery/current_now; _bc="$_v"
  _rnum /sys/class/power_supply/battery/current_avg; _bca="$_v"
  _rnum /sys/class/power_supply/battery/voltage_now; _bv="$_v"
  _cua=0
  _abc="$_bc"; [ "$_abc" -lt 0 ] && _abc=$((-_abc))
  _abca="$_bca"; [ "$_abca" -lt 0 ] && _abca=$((-_abca))
  if { [ "$_abc" -gt 25000 ] && [ "$_abc" -lt 50000000 ]; } || { [ "$_abca" -gt 25000 ] && [ "$_abca" -lt 50000000 ]; }; then
    _cua=1
  fi
  _rstr /sys/class/power_supply/battery/status; [ -z "$_v" ] && _v="Unknown"; _jstr; _bs="$_v"
  _rstr /sys/class/qcom-battery/real_type
  [ -z "$_v" ] && _rstr /sys/class/power_supply/usb/real_type
  if [ -z "$_v" ] && [ -r /sys/class/power_supply/usb/usb_type ]; then
    _rstr /sys/class/power_supply/usb/usb_type
    _v=$(printf '%s' "$_v" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
    case "$_v" in "Unknown"|"UNKNOWN"|"None"|"none"|"0") _v="" ;; esac
  fi
  [ -z "$_v" ] && _rstr /sys/class/power_supply/usb/type
  _jstr; _rt="$_v"

  _ca=0; _hp=0
  for _p in /sys/class/power_supply/usb/present /sys/class/power_supply/ac/present /sys/class/power_supply/wireless/present /sys/class/power_supply/dc/present; do
    if [ -f "$_p" ]; then _hp=1; _rnum "$_p"; [ "$_v" = "1" ] && { _ca=1; break; }; fi
  done
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/power_supply/usb/online /sys/class/power_supply/ac/online /sys/class/power_supply/wireless/online /sys/class/power_supply/charger/online /sys/class/power_supply/main/online /sys/class/power_supply/dc/online /sys/class/power_supply/pc_port/online; do
      _rnum "$_p"; [ "$_v" = "1" ] && { _ca=1; break; }
    done
  fi
  [ "$_ca" = "0" ] && [ "$_bs" = "Charging" ] && _ca=1
  _tm_none=0
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/qcom-battery/typec_mode /sys/class/power_supply/usb/typec_mode; do
      [ -r "$_p" ] || continue
      _rstr "$_p"
      case "$_v" in "") ;; "Nothing"|"0"|"Nothing attached"|"none"|"NONE") _tm_none=1 ;; *) _ca=1; break ;; esac
    done
  fi
  if [ "$_ca" = "0" ] && [ "$_tm_none" = "0" ] && [ "$_hp" = "0" ]; then
    for _p in /sys/class/power_supply/usb/voltage_now /sys/class/power_supply/usb/voltage_avg; do
      [ -r "$_p" ] || continue
      _rnum "$_p"
      if [ "$_v" -gt 3500000 ] || { [ "$_v" -ge 3500 ] && [ "$_v" -le 30000 ]; }; then
        _ca=1; break
      fi
    done
    if [ "$_ca" = "0" ]; then
      for _p in /sys/class/qcom-battery/real_type /sys/class/qcom-battery/usb_real_type /sys/class/power_supply/usb/real_type; do
        [ -r "$_p" ] || continue
        _rstr "$_p"
        case "$_v" in ""|"Unknown"|"UNKNOWN"|"0"|"None"|"none"|"NONE"|"Disconnected") ;; *) _ca=1; break ;; esac
      done
    fi
    if [ "$_ca" = "0" ] && [ -r /sys/class/power_supply/usb/usb_type ]; then
      _rstr /sys/class/power_supply/usb/usb_type
      _ut_act=$(printf '%s' "$_v" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
      case "$_ut_act" in ""|"Unknown"|"UNKNOWN"|"0"|"None"|"none"|"NONE") ;; *) _ca=1 ;; esac
    fi
  fi

  _cp=0
  _cp_node=""; _cp_val="1"
  if [ -r "$CONF_DIR/custom_nodes.conf" ]; then
    while IFS='=' read -r _ck _cv || [ -n "$_ck" ]; do
      case "$_ck" in
        PAUSE_NODE)
          _cp_raw=$(printf '%s' "$_cv" | tr -d '\r')
          case "$_cp_raw" in *..*) ;; /sys/*|/proc/*) _cp_node="$_cp_raw" ;; esac ;;
        PAUSE_VAL)  [ -n "$_cv" ] && _cp_val=$(printf '%s' "$_cv" | tr -d '\r') ;;
      esac
    done < "$CONF_DIR/custom_nodes.conf"
  fi
  if [ -n "$_cp_node" ] && [ -r "$_cp_node" ]; then
    _rstr "$_cp_node"
    if [ "$_v" = "$_cp_val" ]; then
      if [ "$_cp_val" != "0" ] || [ "$_ca" = "1" ] || [ -s "$CONF_DIR/.chg_paused_owned" ]; then
        _cp=1
      fi
    fi
  fi
  if [ "$_cp" = "0" ]; then
    for _p in /sys/class/qcom-battery/bypass_charging_enable /sys/devices/platform/charger/bypass_charger /proc/bypass_charging /sys/class/qcom-battery/night_charging /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend /sys/class/power_supply/battery/batt_slate_mode /sys/class/power_supply/battery/charge_disable /sys/class/power_supply/battery/store_mode; do
      [ -r "$_p" ] || continue
      _rstr "$_p"; [ "$_v" = "1" ] && { _cp=1; break; }
    done
  fi
  if [ "$_cp" = "0" ] && { [ "$_ca" = "1" ] || [ -s "$CONF_DIR/.chg_paused_owned" ]; }; then
    for _p in /sys/class/oplus_chg/battery/mmi_charging_enable /sys/class/power_supply/battery/mmi_charging_enable /sys/class/power_supply/mtk-master-charger/charging_enabled /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
      [ -r "$_p" ] || continue
      _rstr "$_p"; [ "$_v" = "0" ] && { _cp=1; break; }
    done
  fi

  _mt=0; _ma=0
  if [ -r /proc/meminfo ]; then
    while read -r _mk _mv _; do
      case "$_mk" in
        MemTotal:) _mt=$((_mv / 1024)) ;;
        MemAvailable:) _ma=$((_mv / 1024)) ;;
      esac
      [ "$_mt" -gt 0 ] && [ "$_ma" -gt 0 ] && break
    done < /proc/meminfo
  fi

  _ov=0
  if [ -r "$CONF_FILE" ]; then
    while IFS='=' read -r _ck _cv || [ -n "$_ck" ]; do
      if [ "$_ck" = "OVERRIDE_FULL" ]; then
        [ "$_cv" = "1" ] && _ov=1 || _ov=0
        break
      fi
    done < "$CONF_FILE"
  fi

  _asm=0; _pst="idle"; _pma=0; _ovw=0; _cad=0; _cest=0
  if [ "$_ca" = "1" ]; then
    _rnum "$CONF_DIR/.active_slow_ma"; _asm="$_v"
    if [ -r "$CONF_DIR/.daemon_state" ]; then
      IFS='|' read -r _pst _pma _psl _ovw < "$CONF_DIR/.daemon_state" 2>/dev/null
      case "$_pma" in ''|*[!0-9]*) _pma=0 ;; esac
      case "$_ovw" in ''|*[!0-9]*) _ovw=0 ;; esac
      case "$_pst" in ''|*[!a-zA-Z0-9_-]*) _pst="idle" ;; esac
    fi
    if [ -r "$CONF_DIR/.coulomb_state" ]; then
      IFS='|' read -r _cs0 _cs1 _cad _cest < "$CONF_DIR/.coulomb_state" 2>/dev/null
      case "$_cad" in ''|*[!0-9]*) _cad=0 ;; esac
      case "$_cest" in ''|*[!0-9]*) _cest=0 ;; esac
    fi
  fi

  printf '{"bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"curr_is_ua":%s,"bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"mem_total":%s,"mem_avail":%s,"override_full":%s,"active_slow_ma":%s,"pi_state":"%s","pi_ma":%s,"override_warn":%s,"coulomb_added_mah":%s,"coulomb_est_mah":%s}\n' \
    "$_bl" "$_bt" "$_bc" "$_bv" "$_cua" "$_bs" "$_rt" "$_ca" "$_cp" "$_mt" "$_ma" "$_ov" "$_asm" "$_pst" "$_pma" "$_ovw" "$_cad" "$_cest"
  exit 0
fi

MODDIR="${0%/*}/.."
. "$MODDIR/scripts/charge_lib.sh"
DISABLED_PKGS_FILE="$CONF_DIR/disabled_pkgs.list"
BOOTFIX_TASKS="$CONF_DIR/bootfix_tasks.conf"
BOOTFIX_LOG="$CONF_DIR/bootfix.log"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
ART_PKGS_FILE="$CONF_DIR/art_pkgs.list"
BACKUP_CONF_FILE="$CONF_DIR/config.backup.conf"
VIB_BACKUP_FILE="$CONF_DIR/vibrate_backup.conf"
VIB_KEYS="vibrate_on haptic_feedback_enabled haptic_feedback_intensity haptic_feedback_infinite_intensity vibrate_when_ringing vibrate_in_silent vibrate_in_normal ring_vibration_intensity notification_vibration_intensity alarm_vibration_intensity media_vibration_intensity hardware_haptic_feedback_intensity keyboard_vibration_enabled"
mkdir -p "$CONF_DIR"

init_conf() {
  if [ ! -f "$CONF_FILE" ]; then
    cat << 'EOF' > "$CONF_FILE"
CHARGE_LIMIT=0
CHARGE_RESUME_DELTA=3
CHARGE_VOLT_MV=0
CHARGE_BACKEND=auto
THERMAL_GUARD=0
THERMAL_BYPASS_TEMP=0
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=0
SLOW_CHARGE_MA=0
OVERRIDE_FULL=0
ACTION_MODE=lock
LOW_BAT_GUARD=0
BOOTFIX_ENABLE=1
REFRESH_MODE=keep
ANIM_SCALE=keep
HAPTIC_MODE=keep
TCP_CC=keep
TCP_TUNE=0
IO_SCHED=keep
WIFI_NOSLEEP=0
DNS_MODE=keep
DOZE_MODE=keep
LOGD_SILENCE=0
WQ_POWER_EFF=0
TELEMETRY_KILL=0
GMS_DOZE=0
STEP_THERMAL_LIMIT=0
THERMAL_TARGET_TEMP=0
SLEEP_CHARGE_WIN=off
EOF
  fi
  CHARGE_LIMIT=0; CHARGE_RESUME_DELTA=3; CHARGE_VOLT_MV=0; CHARGE_BACKEND=auto; THERMAL_GUARD=0
  THERMAL_BYPASS_TEMP=0; GAME_BYPASS=0; BYPASS_FORCE=0; BYPASS_NOTIFY=0
  SLOW_CHARGE_MA=0; OVERRIDE_FULL=0; ACTION_MODE=lock; LOW_BAT_GUARD=0
  BOOTFIX_ENABLE=1; REFRESH_MODE=keep; ANIM_SCALE=keep; HAPTIC_MODE=keep
  TCP_CC=keep; TCP_TUNE=0; IO_SCHED=keep; WIFI_NOSLEEP=0; DNS_MODE=keep; DOZE_MODE=keep
  LOGD_SILENCE=0; WQ_POWER_EFF=0; TELEMETRY_KILL=0; GMS_DOZE=0
  STEP_THERMAL_LIMIT=0; THERMAL_TARGET_TEMP=0; SLEEP_CHARGE_WIN=off
  _has_tt_key=0
  grep -q '^THERMAL_TARGET_TEMP=' "$CONF_FILE" 2>/dev/null && _has_tt_key=1
  . "$CONF_FILE"
  : "${CHARGE_LIMIT:=0}" "${CHARGE_RESUME_DELTA:=3}" "${CHARGE_VOLT_MV:=0}" "${CHARGE_BACKEND:=auto}" "${THERMAL_GUARD:=0}"
  : "${THERMAL_BYPASS_TEMP:=0}" "${GAME_BYPASS:=0}" "${BYPASS_FORCE:=0}" "${BYPASS_NOTIFY:=0}"
  : "${SLOW_CHARGE_MA:=0}" "${OVERRIDE_FULL:=0}" "${ACTION_MODE:=lock}" "${LOW_BAT_GUARD:=0}"
  : "${BOOTFIX_ENABLE:=1}" "${REFRESH_MODE:=keep}" "${ANIM_SCALE:=keep}" "${HAPTIC_MODE:=keep}"
  : "${TCP_CC:=keep}" "${TCP_TUNE:=0}"
  : "${IO_SCHED:=keep}" "${WIFI_NOSLEEP:=0}" "${DNS_MODE:=keep}" "${DOZE_MODE:=keep}"
  : "${LOGD_SILENCE:=0}" "${WQ_POWER_EFF:=0}" "${TELEMETRY_KILL:=0}" "${GMS_DOZE:=0}" "${STEP_THERMAL_LIMIT:=0}" "${THERMAL_TARGET_TEMP:=0}" "${SLEEP_CHARGE_WIN:=off}"
  if [ "$_has_tt_key" = "0" ] && [ "$STEP_THERMAL_LIMIT" = "1" ]; then
    THERMAL_TARGET_TEMP=38
  fi
}

save_conf() {
  _got_slk=0; _slk_rc=0
  acquire_conf_lock || _slk_rc=$?
  [ "$_slk_rc" -eq 0 ] && _got_slk=1
  [ "$_slk_rc" -eq 1 ] && return 1
  tmp="${CONF_FILE}.tmp.$$"
  cat << EOF > "$tmp"
CHARGE_LIMIT=$CHARGE_LIMIT
CHARGE_RESUME_DELTA=$CHARGE_RESUME_DELTA
CHARGE_VOLT_MV=$CHARGE_VOLT_MV
CHARGE_BACKEND=$CHARGE_BACKEND
THERMAL_GUARD=$THERMAL_GUARD
THERMAL_BYPASS_TEMP=$THERMAL_BYPASS_TEMP
GAME_BYPASS=$GAME_BYPASS
BYPASS_FORCE=$BYPASS_FORCE
BYPASS_NOTIFY=$BYPASS_NOTIFY
SLOW_CHARGE_MA=$SLOW_CHARGE_MA
OVERRIDE_FULL=$OVERRIDE_FULL
ACTION_MODE=$ACTION_MODE
LOW_BAT_GUARD=$LOW_BAT_GUARD
BOOTFIX_ENABLE=$BOOTFIX_ENABLE
REFRESH_MODE=$REFRESH_MODE
ANIM_SCALE=$ANIM_SCALE
HAPTIC_MODE=$HAPTIC_MODE
TCP_CC=$TCP_CC
TCP_TUNE=$TCP_TUNE
IO_SCHED=$IO_SCHED
WIFI_NOSLEEP=$WIFI_NOSLEEP
DNS_MODE=$DNS_MODE
DOZE_MODE=$DOZE_MODE
LOGD_SILENCE=$LOGD_SILENCE
WQ_POWER_EFF=$WQ_POWER_EFF
TELEMETRY_KILL=$TELEMETRY_KILL
GMS_DOZE=$GMS_DOZE
STEP_THERMAL_LIMIT=$STEP_THERMAL_LIMIT
THERMAL_TARGET_TEMP=$THERMAL_TARGET_TEMP
SLEEP_CHARGE_WIN=$SLEEP_CHARGE_WIN
EOF
  _sc_rc=1
  if [ -s "$tmp" ] && mv -f "$tmp" "$CONF_FILE" 2>/dev/null; then
    _sc_rc=0
  else
    rm -f "$tmp" 2>/dev/null
  fi
  [ "$_got_slk" = "1" ] && release_conf_lock
  return "$_sc_rc"
}

resolve_download_dir() {
  for d in "/storage/emulated/0/Download" "/data/media/0/Download" "/data/local/tmp"; do
    if [ -d "$d" ] || mkdir -p "$d" 2>/dev/null; then
      if touch "$d/.utb_wtest.$$" 2>/dev/null; then
        rm -f "$d/.utb_wtest.$$" 2>/dev/null; echo "$d"; return 0
      fi
    fi
  done
  echo "/data/local/tmp"
}

apply_charge_policy_now() {
  if [ "$(is_cable_attached)" = "0" ]; then
    _u_rc=0
    apply_slow_charge_ma 0 >/dev/null 2>&1 || _u_rc=1
    apply_charge_volt_mv 0 >/dev/null 2>&1 || _u_rc=1
    resume_all_charging || _u_rc=1
    if [ ! -f "$CONF_DIR/.orig_charge_limit" ]; then
      rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
    fi
    return "$_u_rc"
  fi
  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp=$(read_num /sys/class/power_supply/battery/temp)
  if [ "${CHARGE_VOLT_MV:-0}" -ge 3900 ] 2>/dev/null && [ "$OVERRIDE_FULL" != "1" ]; then
    apply_charge_volt_mv "$CHARGE_VOLT_MV"; [ "$?" -eq 1 ] && return 1
  elif [ -f "$CONF_DIR/.orig_volt_limit" ]; then
    apply_charge_volt_mv 0 || return 1
  fi
  apply_smart_slow_charge "$SLOW_CHARGE_MA" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$cap" "$temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
  [ "$?" -eq 1 ] && return 1
  if [ "$cap" -gt 0 ] && [ "$cap" -le 15 ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "limit")"; return $?
    fi
    resume_all_charging; return $?
  fi
  [ "$BYPASS_FORCE" = "1" ] && { pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")"; return $?; }
  [ "$OVERRIDE_FULL" = "1" ] && { resume_all_charging; return $?; }
  if [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null || [ "$THERMAL_GUARD" = "1" ] || [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null; then
    need_pause=0; purpose="limit"
    if [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $((THERMAL_BYPASS_TEMP * 10)) ]; then
      need_pause=1; purpose="bypass"
    elif [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 420 ]; then
      need_pause=1
    elif [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge "$CHARGE_LIMIT" ]; then
      need_pause=1
    fi
    [ "$need_pause" = "1" ] && { pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "$purpose")"; return $?; }
  fi
  resume_all_charging; return $?
}

cmd_run_bootfix() {
  [ -f "$BOOTFIX_TASKS" ] || { echo "未找到开机自愈任务文件 ($BOOTFIX_TASKS)"; return 0; }
  ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  echo "[$ts] ===== v2.0.0 BootFix 开始 =====" >> "$BOOTFIX_LOG"
  tot=0; ok=0; err=0
  while IFS= read -r raw || [ -n "$raw" ]; do
    trimmed=$(printf '%s' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$trimmed" in ""|\#*) continue ;; esac
    cmd_part=$(printf '%s' "$trimmed" | sed 's/[[:space:]]*->.*$//; s/[[:space:]][[:space:]]*#.*$//; s/[[:space:]]*$//')
    [ -z "$cmd_part" ] && continue
    tot=$((tot + 1))
    case "$cmd_part" in
      swapoff*zram*)
        if ! grep -q '^/dev/' /proc/swaps 2>/dev/null; then
          ok=$((ok + 1)); echo "[$ts] OK  $cmd_part (already off)" >> "$BOOTFIX_LOG"; continue
        fi ;;
    esac
    if sh -c "$cmd_part" </dev/null >/dev/null 2>&1; then
      ok=$((ok + 1)); echo "[$ts] OK  $trimmed" >> "$BOOTFIX_LOG"
    else
      err=$((err + 1)); echo "[$ts] ERR $trimmed" >> "$BOOTFIX_LOG"
    fi
  done < "$BOOTFIX_TASKS"
  echo "[$ts] ===== 结束：共 ${tot} 条，成功 ${ok}，失败 ${err} =====" >> "$BOOTFIX_LOG"
  tail -n 300 "$BOOTFIX_LOG" > "${BOOTFIX_LOG}.tmp" 2>/dev/null && mv -f "${BOOTFIX_LOG}.tmp" "$BOOTFIX_LOG"
  echo "✅ BootFix 自愈完成：共 ${tot} 条，成功 ${ok}，失败 ${err}"
}

cmd_view_bootfix() {
  echo "=== 开机自愈任务 ($BOOTFIX_TASKS) ==="
  [ -f "$BOOTFIX_TASKS" ] && cat "$BOOTFIX_TASKS" || echo "（暂无任务，可在 $BOOTFIX_TASKS 中每行添加一条命令）"
  echo ""
  echo "=== 最近 15 行日志 ($BOOTFIX_LOG) ==="
  [ -f "$BOOTFIX_LOG" ] && tail -n 15 "$BOOTFIX_LOG" || echo "（暂无日志）"
}

ORIG_ATRACE_FILE="$CONF_DIR/.orig_atrace.conf"
ORIG_GMS_FILE="$CONF_DIR/.orig_gms_doze.conf"

apply_telemetry_kill() {
  if [ "$1" = "1" ]; then
    _save_sys_snap "$ORIG_TEL_FILE" global:wifi_scan_always_enabled global:ble_scan_always_enabled global:send_action_app_error secure:send_action_app_error || return 1
    if [ ! -f "$ORIG_ATRACE_FILE" ]; then
      _oat=$(getprop debug.atrace.tags.enableflags 2>/dev/null | tr -d '\r\n')
      _oat_tmp="${ORIG_ATRACE_FILE}.tmp.$$"
      printf '%s\n' "$_oat" > "$_oat_tmp" 2>/dev/null && mv -f "$_oat_tmp" "$ORIG_ATRACE_FILE" 2>/dev/null || { rm -f "$_oat_tmp" 2>/dev/null; return 1; }
    fi
    _tf=0
    settings put global wifi_scan_always_enabled 0 2>/dev/null || _tf=1
    settings put global ble_scan_always_enabled 0 2>/dev/null || _tf=1
    settings put global send_action_app_error 0 2>/dev/null || _tf=1
    settings put secure send_action_app_error 0 2>/dev/null || _tf=1
    setprop debug.atrace.tags.enableflags 0 2>/dev/null || true
    return "$_tf"
  else
    _tf=0
    if [ -s "$ORIG_TEL_FILE" ]; then
      _restore_sys_snap "$ORIG_TEL_FILE" || _tf=1
    else
      settings put global wifi_scan_always_enabled 1 2>/dev/null || _tf=1
      settings put global ble_scan_always_enabled 1 2>/dev/null || _tf=1
      settings put global send_action_app_error 1 2>/dev/null || _tf=1
      settings put secure send_action_app_error 1 2>/dev/null || _tf=1
    fi
    if [ -f "$ORIG_ATRACE_FILE" ]; then
      _oat=$(read_str "$ORIG_ATRACE_FILE")
      _at_ok=0
      if [ -n "$_oat" ]; then
        setprop debug.atrace.tags.enableflags "$_oat" 2>/dev/null && _at_ok=1
      else
        setprop debug.atrace.tags.enableflags 0 2>/dev/null && _at_ok=1
      fi
      if [ "$_at_ok" = "1" ]; then
        rm -f "$ORIG_ATRACE_FILE" 2>/dev/null
      else
        _tf=1
      fi
    fi
    if [ -f "$DISABLED_PKGS_FILE" ]; then
      fail_tmp="${DISABLED_PKGS_FILE}.fail.$$"
      : > "$fail_tmp"
      while IFS= read -r pkg || [ -n "$pkg" ]; do
        pkg=$(printf '%s' "$pkg" | tr -d '\r')
        [ -z "$pkg" ] && continue
        pm enable "$pkg" </dev/null >/dev/null 2>&1 || echo "$pkg" >> "$fail_tmp"
      done < "$DISABLED_PKGS_FILE"
      if [ -s "$fail_tmp" ]; then
        mv -f "$fail_tmp" "$DISABLED_PKGS_FILE"
        _tf=1
      else
        rm -f "$fail_tmp" "$DISABLED_PKGS_FILE"
      fi
    fi
    return "$_tf"
  fi
}

apply_gms_doze() {
  if ! pm path com.google.android.gms </dev/null >/dev/null 2>&1; then
    [ "$1" = "1" ] && return 2
    rm -f "$ORIG_GMS_FILE" 2>/dev/null
    return 0
  fi
  if [ "$1" = "1" ]; then
    if [ ! -f "$ORIG_GMS_FILE" ]; then
      _g_wl=0
      dumpsys deviceidle whitelist </dev/null 2>/dev/null | grep -Fq "com.google.android.gms" && _g_wl=1
      _g_op=$(cmd appops get com.google.android.gms RUN_ANY_IN_BACKGROUND </dev/null 2>/dev/null | tr '\r\n' ' ' | sed -n 's/.*RUN_ANY_IN_BACKGROUND:[[:space:]]*\([a-zA-Z]*\).*/\1/p')
      [ -z "$_g_op" ] && _g_op="allow"
      printf '%s|%s\n' "$_g_wl" "$_g_op" > "$ORIG_GMS_FILE" 2>/dev/null || return 1
    fi
    dumpsys deviceidle whitelist -com.google.android.gms </dev/null >/dev/null 2>&1 || return 1
    cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND ignore </dev/null >/dev/null 2>&1 || true
    return 0
  else
    if [ -r "$ORIG_GMS_FILE" ]; then
      IFS='|' read -r _g_wl _g_op < "$ORIG_GMS_FILE" 2>/dev/null
      if [ "$_g_wl" = "1" ]; then
        dumpsys deviceidle whitelist +com.google.android.gms </dev/null >/dev/null 2>&1 || return 1
      else
        dumpsys deviceidle whitelist -com.google.android.gms </dev/null >/dev/null 2>&1 || true
      fi
      case "$_g_op" in
        allow|ignore|deny|default) cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND "$_g_op" </dev/null >/dev/null 2>&1 || true ;;
        *) cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND allow </dev/null >/dev/null 2>&1 || true ;;
      esac
      rm -f "$ORIG_GMS_FILE" 2>/dev/null
    else
      dumpsys deviceidle whitelist +com.google.android.gms </dev/null >/dev/null 2>&1 || return 1
      cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND allow </dev/null >/dev/null 2>&1 || true
    fi
    return 0
  fi
}

count_ksu_modules() {
  tot=0; ena=0
  for md in /data/adb/modules/*; do
    [ -d "$md" ] && [ -f "$md/module.prop" ] || continue
    tot=$((tot + 1)); [ ! -f "$md/disable" ] && ena=$((ena + 1))
  done
  echo "$tot $ena"
}

ORIG_REF_FILE="$CONF_DIR/.orig_refresh.conf"
ORIG_ANIM_FILE="$CONF_DIR/.orig_anim.conf"
ORIG_DNS_FILE="$CONF_DIR/.orig_dns.conf"
ORIG_DOZE_FILE="$CONF_DIR/.orig_doze.conf"
ORIG_LOGD_FILE="$CONF_DIR/.orig_logd.conf"
ORIG_WQ_FILE="$CONF_DIR/.orig_wq.conf"
ORIG_TEL_FILE="$CONF_DIR/.orig_telemetry.conf"
ORIG_WIFI_FILE="$CONF_DIR/.orig_wifi.conf"
ORIG_TCP_TUNE_FILE="$CONF_DIR/.orig_tcp_tune.conf"

_save_sys_snap() {
  _ss_file="$1"; shift
  [ -s "$_ss_file" ] && return 0
  _ss_tmp="${_ss_file}.tmp.$$"
  : > "$_ss_tmp" 2>/dev/null || return 1
  for _ss_spec in "$@"; do
    _ss_ns="${_ss_spec%%:*}"; _ss_k="${_ss_spec#*:}"
    _ss_raw=$(settings get "$_ss_ns" "$_ss_k" </dev/null 2>/dev/null) || { rm -f "$_ss_tmp" 2>/dev/null; return 1; }
    _ss_v=$(printf '%s' "$_ss_raw" | tr -d '\r\n')
    printf '%s|%s|%s\n' "$_ss_ns" "$_ss_k" "$_ss_v" >> "$_ss_tmp" 2>/dev/null || { rm -f "$_ss_tmp" 2>/dev/null; return 1; }
  done
  mv -f "$_ss_tmp" "$_ss_file" 2>/dev/null || { rm -f "$_ss_tmp" 2>/dev/null; return 1; }
  return 0
}

_restore_sys_snap() {
  _rs_file="$1"
  [ -s "$_rs_file" ] || return 1
  _rs_fail=0
  while IFS='|' read -r _rs_ns _rs_k _rs_v || [ -n "$_rs_ns" ]; do
    [ -z "$_rs_ns" ] && [ -z "$_rs_k" ] && continue
    if [ -z "$_rs_v" ] || [ "$_rs_v" = "null" ]; then
      settings delete "$_rs_ns" "$_rs_k" </dev/null 2>/dev/null || _rs_fail=1
    else
      settings put "$_rs_ns" "$_rs_k" "$_rs_v" </dev/null 2>/dev/null || _rs_fail=1
    fi
  done < "$_rs_file"
  [ "$_rs_fail" -eq 0 ] && rm -f "$_rs_file" 2>/dev/null
  return "$_rs_fail"
}

apply_refresh() {
  _rf=0
  case "$1" in
    120)
      _save_sys_snap "$ORIG_REF_FILE" system:user_refresh_rate system:min_refresh_rate system:peak_refresh_rate || return 1
      settings put system user_refresh_rate 120 </dev/null 2>/dev/null || _rf=1
      settings put system min_refresh_rate 120 </dev/null 2>/dev/null || _rf=1
      settings put system peak_refresh_rate 120 </dev/null 2>/dev/null || _rf=1 ;;
    60)
      _save_sys_snap "$ORIG_REF_FILE" system:user_refresh_rate system:min_refresh_rate system:peak_refresh_rate || return 1
      settings put system user_refresh_rate 60 </dev/null 2>/dev/null || _rf=1
      settings put system min_refresh_rate 60 </dev/null 2>/dev/null || _rf=1
      settings put system peak_refresh_rate 60 </dev/null 2>/dev/null || _rf=1 ;;
    auto)
      if [ -s "$ORIG_REF_FILE" ]; then
        _restore_sys_snap "$ORIG_REF_FILE" || _rf=1
      else
        settings delete system min_refresh_rate </dev/null 2>/dev/null || true
        settings delete system peak_refresh_rate </dev/null 2>/dev/null || true
        settings delete system user_refresh_rate </dev/null 2>/dev/null || true
      fi ;;
    *) return 1 ;;
  esac
  return "$_rf"
}

apply_anim() {
  _af=0
  if [ "$1" = "keep" ]; then
    if [ -s "$ORIG_ANIM_FILE" ]; then
      _restore_sys_snap "$ORIG_ANIM_FILE" || _af=1
    else
      settings put global window_animation_scale 1.0 </dev/null 2>/dev/null || _af=1
      settings put global transition_animation_scale 1.0 </dev/null 2>/dev/null || _af=1
      settings put global animator_duration_scale 1.0 </dev/null 2>/dev/null || _af=1
    fi
    return "$_af"
  fi
  _save_sys_snap "$ORIG_ANIM_FILE" global:window_animation_scale global:transition_animation_scale global:animator_duration_scale || return 1
  settings put global window_animation_scale "$1" </dev/null 2>/dev/null || _af=1
  settings put global transition_animation_scale "$1" </dev/null 2>/dev/null || _af=1
  settings put global animator_duration_scale "$1" </dev/null 2>/dev/null || _af=1
  return "$_af"
}

backup_vibrate_if_needed() {
  [ -s "$VIB_BACKUP_FILE" ] && return 0
  _vtmp="${VIB_BACKUP_FILE}.tmp.$$"
  : > "$_vtmp" 2>/dev/null || return 1
  _vexp=0; _vcnt=0; _vbfail=0
  for _vk in $VIB_KEYS; do
    _vexp=$((_vexp + 1))
    _vraw=$(settings get system "$_vk" </dev/null 2>/dev/null) || { _vbfail=$((_vbfail + 1)); continue; }
    _vv=$(printf '%s' "$_vraw" | tr -d '\r\n')
    printf '%s=%s\n' "$_vk" "$_vv" >> "$_vtmp" 2>/dev/null || { _vbfail=$((_vbfail + 1)); continue; }
    _vcnt=$((_vcnt + 1))
  done
  _vlines=$(wc -l < "$_vtmp" 2>/dev/null | tr -dc '0-9'); : "${_vlines:=0}"
  if [ "$_vbfail" -eq 0 ] && [ "$_vcnt" -eq "$_vexp" ] && [ "$_vlines" -eq "$_vexp" ]; then
    mv -f "$_vtmp" "$VIB_BACKUP_FILE" 2>/dev/null && return 0
  fi
  rm -f "$_vtmp" 2>/dev/null
  return 1
}

restore_vibrate_values() {
  [ -s "$VIB_BACKUP_FILE" ] || return 1
  _vfail=0
  while IFS='=' read -r _vk _vv || [ -n "$_vk" ]; do
    _vk=$(printf '%s' "$_vk" | tr -cd 'a-zA-Z0-9_')
    [ -z "$_vk" ] && continue
    _vv=$(printf '%s' "$_vv" | tr -d '\r\n')
    if [ -z "$_vv" ] || [ "$_vv" = "null" ]; then
      settings delete system "$_vk" </dev/null 2>/dev/null || _vfail=$((_vfail + 1))
    else
      settings put system "$_vk" "$_vv" </dev/null 2>/dev/null || _vfail=$((_vfail + 1))
    fi
  done < "$VIB_BACKUP_FILE"
  [ "$_vfail" -eq 0 ]
}

restore_vibrate_backup() {
  restore_vibrate_values || return 1
  rm -f "$VIB_BACKUP_FILE" 2>/dev/null
  return 0
}

apply_haptic() {
  _wfail=0
  case "$1" in
    off)
      backup_vibrate_if_needed || return 1
      for _vk in $VIB_KEYS; do
        if [ "$_vk" = "haptic_feedback_infinite_intensity" ]; then
          settings put system "$_vk" 0.0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
        else
          settings put system "$_vk" 0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
        fi
      done
      [ "$_wfail" -eq 0 ] ;;
    keep)
      restore_vibrate_backup ;;
    soft)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 0.55 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    crisp)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 2 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 0.85 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    strong)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 3 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 1.0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    *) return 1 ;;
  esac
}

ORIG_TCP_FILE="$CONF_DIR/.orig_tcp_cc"
ORIG_IO_FILE="$CONF_DIR/.orig_io_sched"

apply_tcp_cc() {
  if [ "$1" = "keep" ]; then
    if [ -r "$ORIG_TCP_FILE" ]; then
      _tcf=0
      IFS='|' read -r _otcc _oqdisc < "$ORIG_TCP_FILE" 2>/dev/null
      if [ -n "$_otcc" ] && [ -f /proc/sys/net/ipv4/tcp_congestion_control ]; then
        { [ -w /proc/sys/net/ipv4/tcp_congestion_control ] && echo "$_otcc" > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null; } || _tcf=1
      fi
      if [ -n "$_oqdisc" ] && [ -f /proc/sys/net/core/default_qdisc ]; then
        { [ -w /proc/sys/net/core/default_qdisc ] && echo "$_oqdisc" > /proc/sys/net/core/default_qdisc 2>/dev/null; } || _tcf=1
      fi
      [ "$_tcf" -eq 0 ] && rm -f "$ORIG_TCP_FILE" 2>/dev/null
      return "$_tcf"
    fi
    return 0
  fi
  avail=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
  case " $avail " in
    *" $1 "*)
      if [ ! -f "$ORIG_TCP_FILE" ]; then
        _otcc=$(read_str /proc/sys/net/ipv4/tcp_congestion_control)
        _oqdisc=$(read_str /proc/sys/net/core/default_qdisc)
        [ -n "$_otcc" ] || return 1
        _tctmp="${ORIG_TCP_FILE}.tmp.$$"
        printf '%s|%s\n' "$_otcc" "$_oqdisc" > "$_tctmp" 2>/dev/null && [ -s "$_tctmp" ] && mv -f "$_tctmp" "$ORIG_TCP_FILE" 2>/dev/null || { rm -f "$_tctmp" 2>/dev/null; return 1; }
      fi
      echo "$1" > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || return 1
      [ "$1" = "bbr" ] && [ -w /proc/sys/net/core/default_qdisc ] && { echo "fq" > /proc/sys/net/core/default_qdisc 2>/dev/null || echo "fq_codel" > /proc/sys/net/core/default_qdisc 2>/dev/null; }
      return 0 ;;
    *) return 1 ;;
  esac
}

apply_tcp_tune() {
  if [ "$1" = "1" ]; then
    if [ ! -f "$ORIG_TCP_TUNE_FILE" ]; then
      _tt_tmp="${ORIG_TCP_TUNE_FILE}.tmp.$$"
      : > "$_tt_tmp" 2>/dev/null
      for _tk in tcp_fastopen tcp_ecn tcp_low_latency tcp_slow_start_after_idle tcp_tw_reuse; do
        [ -r "/proc/sys/net/ipv4/$_tk" ] && printf '%s|%s\n' "$_tk" "$(read_str "/proc/sys/net/ipv4/$_tk")" >> "$_tt_tmp" 2>/dev/null
      done
      if [ -s "$_tt_tmp" ]; then mv -f "$_tt_tmp" "$ORIG_TCP_TUNE_FILE" 2>/dev/null || { rm -f "$_tt_tmp" 2>/dev/null; return 1; }; else rm -f "$_tt_tmp" 2>/dev/null; fi
    fi
    _tt_ok=0; _tt_fail=0
    for _pair in "tcp_fastopen:3" "tcp_ecn:1" "tcp_low_latency:1" "tcp_slow_start_after_idle:0" "tcp_tw_reuse:1"; do
      _tk="${_pair%%:*}"; _tv="${_pair#*:}"; _tp="/proc/sys/net/ipv4/$_tk"
      if [ -f "$_tp" ]; then
        if [ -w "$_tp" ] && echo "$_tv" > "$_tp" 2>/dev/null; then _tt_ok=1; else _tt_fail=1; fi
      fi
    done
    [ "$_tt_ok" = "1" ] && [ "$_tt_fail" -eq 0 ]
  else
    _tt_fail=0
    if [ -r "$ORIG_TCP_TUNE_FILE" ]; then
      while IFS='|' read -r _tk _tv || [ -n "$_tk" ]; do
        [ -n "$_tk" ] && [ -n "$_tv" ] || continue
        _tp="/proc/sys/net/ipv4/$_tk"
        if [ -f "$_tp" ]; then
          { [ -w "$_tp" ] && echo "$_tv" > "$_tp" 2>/dev/null; } || _tt_fail=1
        fi
      done < "$ORIG_TCP_TUNE_FILE"
      [ "$_tt_fail" -eq 0 ] && rm -f "$ORIG_TCP_TUNE_FILE" 2>/dev/null
    else
      for _pair in "tcp_fastopen:1" "tcp_ecn:2" "tcp_low_latency:0" "tcp_slow_start_after_idle:1" "tcp_tw_reuse:2"; do
        _tk="${_pair%%:*}"; _tv="${_pair#*:}"; _tp="/proc/sys/net/ipv4/$_tk"
        if [ -f "$_tp" ]; then
          { [ -w "$_tp" ] && echo "$_tv" > "$_tp" 2>/dev/null; } || _tt_fail=1
        fi
      done
    fi
    return "$_tt_fail"
  fi
}

_io_sched_has() {
  [ -r "$1" ] || return 1
  _ish_list=" $(tr -d '[]' < "$1" 2>/dev/null) "
  case "$_ish_list" in *" $2 "*) return 0 ;; *) return 1 ;; esac
}

apply_io_sched() {
  if [ "$1" = "keep" ]; then
    if [ -r "$ORIG_IO_FILE" ]; then
      _iof=0
      while IFS='|' read -r _oq _os || [ -n "$_oq" ]; do
        [ -n "$_oq" ] && [ -n "$_os" ] || continue
        if [ -f "$_oq" ] && _io_sched_has "$_oq" "$_os"; then
          { [ -w "$_oq" ] && echo "$_os" > "$_oq" 2>/dev/null; } || _iof=1
        fi
      done < "$ORIG_IO_FILE"
      [ "$_iof" -eq 0 ] && rm -f "$ORIG_IO_FILE" 2>/dev/null
      return "$_iof"
    fi
    return 0
  fi
  if [ ! -f "$ORIG_IO_FILE" ]; then
    _iotmp="${ORIG_IO_FILE}.tmp.$$"
    : > "$_iotmp" 2>/dev/null
    for q in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler /sys/block/nvme*/queue/scheduler; do
      [ -r "$q" ] || continue
      _ocur=$(read_str "$q" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
      [ -n "$_ocur" ] && printf '%s|%s\n' "$q" "$_ocur" >> "$_iotmp" 2>/dev/null
    done
    if [ -s "$_iotmp" ]; then mv -f "$_iotmp" "$ORIG_IO_FILE" 2>/dev/null || { rm -f "$_iotmp" 2>/dev/null; return 1; }; else rm -f "$_iotmp" 2>/dev/null; fi
  fi
  _io_ok=0
  for q in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler /sys/block/nvme*/queue/scheduler; do
    if [ -w "$q" ] && _io_sched_has "$q" "$1"; then
      echo "$1" > "$q" 2>/dev/null && _io_ok=1
    fi
  done
  [ "$_io_ok" = "1" ]
}

apply_wifi_nosleep() {
  _wf=0
  if [ "$1" = "1" ]; then
    _save_sys_snap "$ORIG_WIFI_FILE" global:wifi_sleep_policy global:wifi_suspend_optimizations_enabled || return 1
    settings put global wifi_sleep_policy 2 </dev/null 2>/dev/null || _wf=1
    settings put global wifi_suspend_optimizations_enabled 0 </dev/null 2>/dev/null || _wf=1
    command -v iw >/dev/null 2>&1 && iw dev wlan0 set power_save off >/dev/null 2>&1 || true
  else
    if [ -s "$ORIG_WIFI_FILE" ]; then
      _restore_sys_snap "$ORIG_WIFI_FILE" || _wf=1
    else
      settings delete global wifi_sleep_policy </dev/null 2>/dev/null || true
      settings put global wifi_suspend_optimizations_enabled 1 </dev/null 2>/dev/null || _wf=1
    fi
    command -v iw >/dev/null 2>&1 && iw dev wlan0 set power_save on >/dev/null 2>&1 || true
  fi
  return "$_wf"
}

apply_dns_mode() {
  _df=0
  case "$1" in
    keep)
      if [ -s "$ORIG_DNS_FILE" ]; then
        _restore_sys_snap "$ORIG_DNS_FILE" || _df=1
      else
        settings put global private_dns_mode opportunistic </dev/null 2>/dev/null || _df=1
        settings delete global private_dns_specifier </dev/null 2>/dev/null || true
      fi ;;
    off)
      _save_sys_snap "$ORIG_DNS_FILE" global:private_dns_mode global:private_dns_specifier || return 1
      settings put global private_dns_mode off </dev/null 2>/dev/null || _df=1 ;;
    alidns)
      _save_sys_snap "$ORIG_DNS_FILE" global:private_dns_mode global:private_dns_specifier || return 1
      settings put global private_dns_mode hostname </dev/null 2>/dev/null || _df=1
      settings put global private_dns_specifier dns.alidns.com </dev/null 2>/dev/null || _df=1 ;;
    dnspod)
      _save_sys_snap "$ORIG_DNS_FILE" global:private_dns_mode global:private_dns_specifier || return 1
      settings put global private_dns_mode hostname </dev/null 2>/dev/null || _df=1
      settings put global private_dns_specifier dot.pub </dev/null 2>/dev/null || _df=1 ;;
    google)
      _save_sys_snap "$ORIG_DNS_FILE" global:private_dns_mode global:private_dns_specifier || return 1
      settings put global private_dns_mode hostname </dev/null 2>/dev/null || _df=1
      settings put global private_dns_specifier dns.google </dev/null 2>/dev/null || _df=1 ;;
    *) return 1 ;;
  esac
  return "$_df"
}

apply_doze_mode() {
  case "$1" in
    keep)
      if [ -s "$ORIG_DOZE_FILE" ]; then
        _restore_sys_snap "$ORIG_DOZE_FILE"
      else
        settings delete global device_idle_constants </dev/null 2>/dev/null
      fi ;;
    light)
      _save_sys_snap "$ORIG_DOZE_FILE" global:device_idle_constants || return 1
      settings put global device_idle_constants "inactive_to=180000,sensing_to=0,locating_to=0,motion_inactive_to=60000" </dev/null 2>/dev/null ;;
    deep)
      _save_sys_snap "$ORIG_DOZE_FILE" global:device_idle_constants || return 1
      settings put global device_idle_constants "inactive_to=60000,sensing_to=0,locating_to=0,motion_inactive_to=30000,idle_after_inactive_to=0" </dev/null 2>/dev/null ;;
    *) return 1 ;;
  esac
}

apply_logd_silence() {
  if [ "$1" = "1" ]; then
    if [ ! -f "$ORIG_LOGD_FILE" ]; then
      _old_lp=$(getprop persist.logd.logpersistd.enable 2>/dev/null | tr -d '\r\n')
      _old_st=$(getprop log.tag.stats_log 2>/dev/null | tr -d '\r\n')
      printf '%s|%s\n' "$_old_lp" "$_old_st" > "$ORIG_LOGD_FILE" 2>/dev/null || return 1
    fi
    setprop persist.logd.logpersistd.enable false 2>/dev/null || return 1
    setprop log.tag.stats_log I 2>/dev/null || true
    return 0
  else
    if [ -r "$ORIG_LOGD_FILE" ]; then
      IFS='|' read -r _old_lp _old_st < "$ORIG_LOGD_FILE" 2>/dev/null
      if [ -n "$_old_lp" ]; then
        setprop persist.logd.logpersistd.enable "$_old_lp" 2>/dev/null || return 1
      else
        setprop persist.logd.logpersistd.enable true 2>/dev/null || return 1
      fi
      [ -n "$_old_st" ] && setprop log.tag.stats_log "$_old_st" 2>/dev/null || true
      rm -f "$ORIG_LOGD_FILE" 2>/dev/null
    else
      setprop persist.logd.logpersistd.enable true 2>/dev/null || return 1
    fi
    return 0
  fi
}

apply_wq_eff() {
  _wq_node="/sys/module/workqueue/parameters/power_efficient"
  if [ "$1" = "1" ]; then
    [ -f "$_wq_node" ] && is_pause_node_writable "$_wq_node" || return 1
    if [ ! -f "$ORIG_WQ_FILE" ]; then
      _old_wq=$(read_str "$_wq_node")
      if [ -n "$_old_wq" ]; then printf '%s\n' "$_old_wq" > "$ORIG_WQ_FILE" 2>/dev/null || return 1; fi
    fi
    echo "Y" > "$_wq_node" 2>/dev/null || return 1
    return 0
  else
    [ -f "$_wq_node" ] || { rm -f "$ORIG_WQ_FILE" 2>/dev/null; return 0; }
    if [ -r "$ORIG_WQ_FILE" ]; then
      _old_wq=$(read_str "$ORIG_WQ_FILE")
      if [ -n "$_old_wq" ]; then
        is_pause_node_writable "$_wq_node" && echo "$_old_wq" > "$_wq_node" 2>/dev/null || return 1
      fi
      rm -f "$ORIG_WQ_FILE" 2>/dev/null
    elif is_pause_node_writable "$_wq_node"; then
      echo "N" > "$_wq_node" 2>/dev/null || return 1
    fi
    return 0
  fi
}

count_swaps() {
  _n=$(grep -c '^/dev/' /proc/swaps 2>/dev/null || true)
  _n=$(printf '%s' "$_n" | head -n 1 | tr -dc '0-9')
  echo "${_n:-0}"
}

count_nonempty_lines() {
  [ -f "$1" ] || { echo 0; return; }
  _n=$(grep -cvE '^[[:space:]]*(#|$)' "$1" 2>/dev/null || true)
  _n=$(printf '%s' "$_n" | head -n 1 | tr -dc '0-9')
  echo "${_n:-0}"
}

find_primary_block() {
  for _b in sda mmcblk0 nvme0n1; do
    [ -r "/sys/block/${_b}/queue/scheduler" ] && { echo "$_b"; return 0; }
  done
  for _q in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler /sys/block/nvme*/queue/scheduler; do
    [ -r "$_q" ] && { _b="${_q#/sys/block/}"; echo "${_b%%/queue/*}"; return 0; }
  done
  echo "sda"
}

json_escape() { printf '%s' "$1" | tr '\r\n\t' '   ' | sed 's/[[:cntrl:]]/ /g; s/\\/\\\\/g; s/"/\\"/g'; }
safe_int() { _v=$(printf '%s' "$1" | tr -dc '0-9-'); case "$_v" in ''|'-'|?*-*) echo 0 ;; *) echo "$_v" ;; esac; }

detect_root_mgr() {
  if [ -d "/data/adb/ksu" ] || [ -x "/data/adb/ksud" ]; then
    echo "KernelSU"
  elif [ -d "/data/adb/ap" ] || [ -x "/data/adb/apd" ]; then
    echo "APatch"
  elif [ -d "/data/adb/magisk" ] || command -v magisk >/dev/null 2>&1; then
    echo "Magisk"
  else
    echo "Root"
  fi
}

cmd_status() {
  init_conf
  model=$(getprop ro.product.model 2>/dev/null); [ -z "$model" ] && model="Android Device"
  android_ver=$(getprop ro.build.version.release 2>/dev/null)
  rom_ver=$(getprop ro.build.display.id 2>/dev/null)
  kernel_ver=$(uname -r 2>/dev/null | cut -c1-28)

  bat_level=$(read_num /sys/class/power_supply/battery/capacity)
  bat_temp=$(read_num /sys/class/power_supply/battery/temp)
  bat_curr=$(read_num /sys/class/power_supply/battery/current_now)
  _bat_cavg=$(read_num /sys/class/power_supply/battery/current_avg)
  bat_volt=$(read_num /sys/class/power_supply/battery/voltage_now)
  bat_cycles=$(read_num /sys/class/power_supply/battery/cycle_count)
  [ "$bat_cycles" -le 0 ] 2>/dev/null && bat_cycles=$(read_num /sys/class/power_supply/battery/fg_cycle)
  bat_full=$(read_num /sys/class/power_supply/battery/charge_full)
  [ "$bat_full" -le 0 ] 2>/dev/null && bat_full=$(read_num /sys/class/power_supply/battery/fg_fullcapnom)
  [ "$bat_full" -le 0 ] 2>/dev/null && bat_full=$(read_num /sys/class/oplus_chg/battery/battery_fcc)
  bat_design=$(read_num /sys/class/power_supply/battery/charge_full_design)
  [ "$bat_design" -le 0 ] 2>/dev/null && bat_design=$(read_num /sys/class/oplus_chg/battery/design_capacity)
  bat_status=$(read_str /sys/class/power_supply/battery/status); [ -z "$bat_status" ] && bat_status="Unknown"
  real_type=$(read_str /sys/class/qcom-battery/real_type)
  [ -z "$real_type" ] && real_type=$(read_str /sys/class/power_supply/usb/real_type)
  if [ -z "$real_type" ] && [ -r /sys/class/power_supply/usb/usb_type ]; then
    real_type=$(read_str /sys/class/power_supply/usb/usb_type | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
    case "$real_type" in "Unknown"|"UNKNOWN"|"None"|"none"|"0") real_type="" ;; esac
  fi
  [ -z "$real_type" ] && real_type=$(read_str /sys/class/power_supply/usb/type)

  bat_node_pct=0
  _bf_mah="$bat_full"; _bd_mah="$bat_design"
  [ "$_bf_mah" -gt 100000 ] 2>/dev/null && _bf_mah=$(( _bf_mah / 1000 ))
  [ "$_bd_mah" -gt 100000 ] 2>/dev/null && _bd_mah=$(( _bd_mah / 1000 ))
  if [ "$_bd_mah" -gt 500 ] && [ "$_bf_mah" -gt 500 ]; then
    bat_node_pct=$(( _bf_mah * 100 / _bd_mah )); [ "$bat_node_pct" -gt 100 ] && bat_node_pct=100
  fi
  bat_health_est=0; bat_health_src="unknown"
  if [ "$bat_cycles" -gt 0 ]; then
    [ "$bat_cycles" -lt 100 ] && cycle_est=$(( 95 - (bat_cycles / 50) )) || cycle_est=$(( 95 - ((bat_cycles - 100) * 15 / 900) ))
    [ "$cycle_est" -lt 60 ] && cycle_est=60; [ "$cycle_est" -gt 95 ] && cycle_est=95
    if [ "$bat_node_pct" -gt 0 ]; then
      diff=$(( cycle_est - bat_node_pct )); [ "$diff" -lt 0 ] && diff=$(( -diff ))
      [ "$diff" -le 10 ] && { bat_health_est=$(( (cycle_est + bat_node_pct) / 2 )); bat_health_src="cross_checked"; } \
                         || { bat_health_est="$cycle_est"; bat_health_src="cycle_cap_node_diverged"; }
    else
      bat_health_est="$cycle_est"; bat_health_src="cycle_cap_est"
    fi
  elif [ "$bat_node_pct" -gt 0 ]; then
    bat_health_est="$bat_node_pct"; bat_health_src="node_est"
  fi

  mem_total=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null); : "${mem_total:=0}"
  mem_avail=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null); : "${mem_avail:=0}"
  zram_swaps=$(count_swaps)

  frosty_active=0; is_module_active "Frosty" && frosty_active=1

  load_custom_nodes
  cable_attached=$(is_cable_attached)
  charge_paused_hw=$(is_charge_paused_hw)
  charge_backends=$(list_charge_backends)
  active_backend=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
  if [ "$charge_paused_hw" = "1" ] && [ -s "$CHG_PAUSE_OWNED" ]; then
    _own_nd=$(head -n 1 "$CHG_PAUSE_OWNED" 2>/dev/null | cut -d'|' -f1)
    case "$_own_nd" in
      /sys/class/qcom-battery/bypass_charging_enable) active_backend="bypass" ;;
      /sys/devices/platform/charger/bypass_charger) active_backend="mtk_bypass" ;;
      /proc/bypass_charging) active_backend="proc_bypass" ;;
      /sys/class/oplus_chg/battery/mmi_charging_enable) active_backend="oplus_mmi" ;;
      /sys/class/power_supply/battery/mmi_charging_enable) active_backend="oplus_bat_mmi" ;;
      /sys/class/power_supply/battery/batt_slate_mode) active_backend="samsung_slate" ;;
      /sys/class/qcom-battery/input_suspend) active_backend="input_suspend" ;;
      /sys/class/power_supply/battery/input_suspend) active_backend="bat_suspend" ;;
      /sys/class/power_supply/battery/charge_disable) active_backend="pixel_disable" ;;
      /sys/class/power_supply/battery/store_mode) active_backend="samsung_store" ;;
      /sys/class/qcom-battery/night_charging) active_backend="night_charging" ;;
      /sys/class/power_supply/mtk-master-charger/charging_enabled) active_backend="mtk_chg_enabled" ;;
      /sys/class/power_supply/battery/charging_enabled) active_backend="charging_enabled" ;;
      /sys/class/power_supply/battery/battery_charging_enabled) active_backend="bat_chg_enabled" ;;
      *) [ -n "$CUSTOM_PAUSE_NODE" ] && [ "$_own_nd" = "$CUSTOM_PAUSE_NODE" ] && active_backend="custom" ;;
    esac
  fi
  custom_is_bypass="${CUSTOM_PAUSE_IS_BYPASS:-0}"
  slow_supported=0; [ -n "$(probe_slow_charge_node_ro)" ] && slow_supported=1
  volt_supported=0; [ -n "$(probe_volt_node_ro)" ] && volt_supported=1

  tcp_cur=$(read_str /proc/sys/net/ipv4/tcp_congestion_control)
  tcp_avail=$(read_str /proc/sys/net/ipv4/tcp_available_congestion_control)
  _blk=$(find_primary_block 2>/dev/null); [ -z "$_blk" ] && _blk=sda; io_raw=$(read_str "/sys/block/${_blk}/queue/scheduler")
  io_cur=$(printf '%s' "$io_raw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
  io_avail=$(printf '%s' "$io_raw" | tr -d '[]')

  gms_installed=0
  if [ -d "/data/data/com.google.android.gms" ] || [ -d "/data/user/0/com.google.android.gms" ] || pm path com.google.android.gms </dev/null >/dev/null 2>&1; then
    gms_installed=1
  fi
  bootfix_count=$(count_nonempty_lines "$BOOTFIX_TASKS")
  sleep_win_active=$(is_in_sleep_window "$SLEEP_CHARGE_WIN")
  active_slow_ma=0; [ "$cable_attached" = "1" ] && active_slow_ma=$(read_active_slow_ma)
  game_cnt=$(count_nonempty_lines "$GAME_PKGS_FILE")
  art_cnt=$(count_nonempty_lines "$ART_PKGS_FILE")
  set -- $(count_ksu_modules); ksu_mod_total="${1:-0}"; ksu_mod_enabled="${2:-0}"
  root_mgr=$(detect_root_mgr)
  daemon_mode=$(get_daemon_mode)
  daemon_alive=0; [ "$daemon_mode" != "offline" ] && daemon_alive=1
  pi_state="idle"; pi_ma=0; override_warn=0; coulomb_added_mah=0; coulomb_est_mah=0
  if [ "$cable_attached" = "1" ]; then
    _uds_ok=0
    if [ "$daemon_mode" = "native_c" ] && [ -x "$MODDIR/bin/utb_chgd" ]; then
      _skv=$("$MODDIR/bin/utb_chgd" --state-kv --conf-dir "$CONF_DIR" 2>/dev/null)
      if [ -n "$_skv" ]; then
        IFS='|' read -r active_slow_ma pi_state pi_ma override_warn coulomb_added_mah coulomb_est_mah << EOF
$_skv
EOF
        _uds_ok=1
      fi
    fi
    if [ "$_uds_ok" = "0" ]; then
      if [ -r "$CONF_DIR/.daemon_state" ]; then
        IFS='|' read -r pi_state pi_ma _psl override_warn < "$CONF_DIR/.daemon_state" 2>/dev/null
      fi
      if [ -r "$CONF_DIR/.coulomb_state" ]; then
        IFS='|' read -r _cs0 _cs1 coulomb_added_mah coulomb_est_mah < "$CONF_DIR/.coulomb_state" 2>/dev/null
      fi
    fi
    case "$active_slow_ma" in ''|*[!0-9]*) active_slow_ma=0 ;; esac
    case "$pi_ma" in ''|*[!0-9]*) pi_ma=0 ;; esac
    case "$override_warn" in ''|*[!0-9]*) override_warn=0 ;; esac
    case "$pi_state" in ''|*[!a-zA-Z0-9_-]*) pi_state="idle" ;; esac
    case "$coulomb_added_mah" in ''|*[!0-9]*) coulomb_added_mah=0 ;; esac
    case "$coulomb_est_mah" in ''|*[!0-9]*) coulomb_est_mah=0 ;; esac
  fi
  curr_is_ua=0
  _abc_s="$bat_curr"; [ "$_abc_s" -lt 0 ] && _abc_s=$((-_abc_s))
  _abca_s="$_bat_cavg"; [ "$_abca_s" -lt 0 ] && _abca_s=$((-_abca_s))
  if { [ "$_abc_s" -gt 25000 ] && [ "$_abc_s" -lt 50000000 ]; } || { [ "$_abca_s" -gt 25000 ] && [ "$_abca_s" -lt 50000000 ]; }; then
    curr_is_ua=1
  fi
  printf '{"model":"%s","android":"%s","rom":"%s","kernel":"%s","bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"curr_is_ua":%s,"bat_cycles":%s,"bat_health_est":%s,"bat_node_pct":%s,"bat_health_src":"%s","bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"charge_node":"%s","charge_backends":"%s","charge_backend":"%s","custom_is_bypass":%s,"slow_supported":%s,"volt_supported":%s,"slow_charge_ma":%s,"mem_total":%s,"mem_avail":%s,"zram_swaps":%s,"frosty_active":%s,"tcp_cur":"%s","tcp_avail":"%s","io_cur":"%s","io_avail":"%s","gms_installed":%s,"ksu_mod_total":%s,"ksu_mod_enabled":%s,"bootfix_enable":%s,"bootfix_count":%s,"game_cnt":%s,"art_cnt":%s,"charge_limit":%s,"charge_resume_delta":%s,"charge_volt_mv":%s,"thermal_guard":%s,"thermal_bypass_temp":%s,"game_bypass":%s,"bypass_force":%s,"bypass_notify":%s,"override_full":%s,"action_mode":"%s","low_bat_guard":%s,"refresh_mode":"%s","anim_scale":"%s","haptic_mode":"%s","tcp_cc":"%s","tcp_tune":%s,"io_sched":"%s","wifi_nosleep":%s,"dns_mode":"%s","doze_mode":"%s","logd_silence":%s,"wq_power_eff":%s,"telemetry_kill":%s,"gms_doze":%s,"root_mgr":"%s","daemon_alive":%s,"daemon_mode":"%s","step_thermal_limit":%s,"thermal_target_temp":%s,"sleep_charge_win":"%s","sleep_win_active":%s,"active_slow_ma":%s,"pi_state":"%s","pi_ma":%s,"override_warn":%s,"coulomb_added_mah":%s,"coulomb_est_mah":%s}\n' \
    "$(json_escape "$model")" "$(json_escape "$android_ver")" "$(json_escape "$rom_ver")" "$(json_escape "$kernel_ver")" \
    "$bat_level" "$bat_temp" "$bat_curr" "$bat_volt" "$curr_is_ua" "$bat_cycles" "$bat_health_est" "$bat_node_pct" "$(json_escape "$bat_health_src")" "$(json_escape "$bat_status")" "$(json_escape "$real_type")" \
    "$cable_attached" "$charge_paused_hw" "$(json_escape "$active_backend")" "$(json_escape "$charge_backends")" "$(json_escape "$CHARGE_BACKEND")" "$(safe_int "$custom_is_bypass")" "$slow_supported" "$volt_supported" "$(safe_int "$SLOW_CHARGE_MA")" \
    "$(safe_int "$mem_total")" "$(safe_int "$mem_avail")" "$(safe_int "$zram_swaps")" \
    "$frosty_active" \
    "$(json_escape "$tcp_cur")" "$(json_escape "$tcp_avail")" "$(json_escape "$io_cur")" "$(json_escape "$io_avail")" \
    "$gms_installed" \
    "$ksu_mod_total" "$ksu_mod_enabled" "$(safe_int "$BOOTFIX_ENABLE")" "$bootfix_count" "$game_cnt" "$art_cnt" \
    "$(safe_int "$CHARGE_LIMIT")" "$(safe_int "$CHARGE_RESUME_DELTA")" "$(safe_int "$CHARGE_VOLT_MV")" "$(safe_int "$THERMAL_GUARD")" "$(safe_int "$THERMAL_BYPASS_TEMP")" "$(safe_int "$GAME_BYPASS")" "$(safe_int "$BYPASS_FORCE")" "$(safe_int "$BYPASS_NOTIFY")" "$(safe_int "$OVERRIDE_FULL")" \
    "$(json_escape "$ACTION_MODE")" "$(safe_int "$LOW_BAT_GUARD")" "$(json_escape "$REFRESH_MODE")" "$(json_escape "$ANIM_SCALE")" "$(json_escape "$HAPTIC_MODE")" \
    "$(json_escape "$TCP_CC")" "$(safe_int "$TCP_TUNE")" "$(json_escape "$IO_SCHED")" "$(safe_int "$WIFI_NOSLEEP")" "$(json_escape "$DNS_MODE")" "$(json_escape "$DOZE_MODE")" "$(safe_int "$LOGD_SILENCE")" "$(safe_int "$WQ_POWER_EFF")" "$(safe_int "$TELEMETRY_KILL")" "$(safe_int "$GMS_DOZE")" "$(json_escape "$root_mgr")" "$daemon_alive" "$(json_escape "$daemon_mode")" "$(safe_int "$STEP_THERMAL_LIMIT")" "$(safe_int "$THERMAL_TARGET_TEMP")" "$(json_escape "$SLEEP_CHARGE_WIN")" "$(safe_int "$sleep_win_active")" "$(safe_int "$active_slow_ma")" "$(json_escape "$pi_state")" "$(safe_int "$pi_ma")" "$(safe_int "$override_warn")" "$(safe_int "$coulomb_added_mah")" "$(safe_int "$coulomb_est_mah")"
}

daemon_health_line() {
  _dp=""
  [ -f "$CONF_DIR/daemon.pid" ] && _dp=$(cat "$CONF_DIR/daemon.pid" 2>/dev/null | tr -dc '0-9')
  _dm=$(get_daemon_mode)
  if [ "$_dm" != "offline" ] && [ -n "$_dp" ]; then
    _rss=$(awk '/^VmRSS:/ {printf "%.1f", $2/1024}' "/proc/$_dp/status" 2>/dev/null)
    _tag="Shell 回退守护"
    [ "$_dm" = "native_c" ] && _tag="C 原生事件驱动守护"
    echo "PID ${_dp} [${_tag}] (RSS ${_rss:-?} MB)"
  else
    echo "未检测到活跃守护进程"
  fi
}

cmd_summary() {
  init_conf
  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp_c=$(awk -v t="$(read_num /sys/class/power_supply/battery/temp)" 'BEGIN {printf "%.1f", t/10}')
  ma=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  echo "电量: ${cap}% ($(read_str /sys/class/power_supply/battery/status)) | 温度: ${temp_c}°C | 可用运存: ${ma} MB (Swap=$(count_swaps))"
  echo "物理插线: $(is_cable_attached) | 硬件停充: $(is_charge_paused_hw) | 后端: ${CHARGE_BACKEND}->$(resolve_charge_backend "$CHARGE_BACKEND" limit)"
  _sum_slow=$(read_active_slow_ma)
  if [ "$(get_daemon_mode)" = "native_c" ] && [ -x "$MODDIR/bin/utb_chgd" ]; then
    _skv=$("$MODDIR/bin/utb_chgd" --state-kv --conf-dir "$CONF_DIR" 2>/dev/null)
    [ -n "$_skv" ] && _sum_slow="${_skv%%|*}"
  fi
  echo "上限: ${CHARGE_LIMIT}% | 高温停充: ${THERMAL_BYPASS_TEMP}°C | 恒温目标: ${THERMAL_TARGET_TEMP}°C | 睡眠窗: ${SLEEP_CHARGE_WIN} | 生效限流: ${_sum_slow:-0}mA | 临时充满: ${OVERRIDE_FULL}"
  echo "守护进程: $(daemon_health_line)"
}

cmd_ram_boost() {
  before=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  am kill-all >/dev/null 2>&1
  [ -w /proc/sys/vm/compact_memory ] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null
  sync; [ -w /proc/sys/vm/drop_caches ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
  sleep 1
  after=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  echo "✅ 物理运存整理完成（活跃Swap=$(count_swaps)，未改动原厂虚拟内存策略）"
  echo "📊 整理前: ${before} MB -> 整理后: ${after} MB（净释放 $((after - before)) MB）"
}

cmd_ram_top() {
  echo "====== 物理内存大户 Top 12 (PSS) ======"
  awk '/^MemTotal:|^MemAvailable:|^MemFree:/ {printf "  %-14s %d MB\n", $1, $2/1024}' /proc/meminfo 2>/dev/null
  echo "  活跃 Swap: $(count_swaps) (只读显示，绝不修改)"
  echo ""
  dumpsys meminfo 2>/dev/null | awk '/Total PSS by process:/{f=1;next} /^$/{if(f) exit} f{print}' | head -n 12
}

cmd_clean_dumps() {
  kb=0
  for d in /data/tombstones /data/anr /data/system/dropbox; do
    [ -d "$d" ] && { k=$(du -sk "$d" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$d"/* 2>/dev/null; }
  done
  echo "✅ 已清空崩溃转储 (tombstones/anr/dropbox)，释放约 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。"
}

cmd_clean_ota() {
  kb=0
  for d in /data/ota_package /data/data/com.android.updater/cache; do
    [ -d "$d" ] && { k=$(du -sk "$d" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$d"/* 2>/dev/null; }
  done
  echo "✅ 已清理 OTA 更新缓存，释放约 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。"
}

cmd_wifi_refresh() {
  ndc resolver flushdefaultif >/dev/null 2>&1 || true
  ip neigh flush all >/dev/null 2>&1 || true
  echo "✅ 已刷新默认网络接口 DNS 缓存与邻居表（不踢代理）。"
}

cmd_hw_probe() {
  echo "====== 通用动态硬件透视卡 ($(getprop ro.product.model 2>/dev/null || echo Android)) ======"
  echo "【1. CPU 核簇实时频率 (动态 policy*)】"
  _found_p=0
  for _pol in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_pol" ] || continue
    _found_p=1
    _cur=$(( $(read_num "$_pol/scaling_cur_freq") / 1000 ))
    _max=$(( $(read_num "$_pol/cpuinfo_max_freq") / 1000 ))
    _gov=$(read_str "$_pol/scaling_governor")
    _cpus=$(read_str "$_pol/related_cpus")
    echo "  • ${_pol##*/} [cpus:${_cpus:-?}]: ${_cur}/${_max} MHz [${_gov:-?}]"
  done
  [ "$_found_p" = "0" ] && echo "  • 未读取到 cpufreq policy 节点"
  echo ""
  echo "【2. GPU 频率与调频器】"
  _fg=0
  for _gd in /sys/class/kgsl/kgsl-3d0/devfreq /sys/class/devfreq/*gpu* /sys/class/devfreq/*mali*; do
    [ -d "$_gd" ] || continue
    _fg=1
    _gcur_raw=$(read_num "$_gd/cur_freq")
    _gmax_raw=$(read_num "$_gd/max_freq")
    if [ "$_gmax_raw" -gt 10000000 ] || [ "$_gcur_raw" -gt 10000000 ]; then
      _gcur=$(( _gcur_raw / 1000000 )); _gmax=$(( _gmax_raw / 1000000 ))
    elif [ "$_gmax_raw" -gt 10000 ] || [ "$_gcur_raw" -gt 10000 ]; then
      _gcur=$(( _gcur_raw / 1000 )); _gmax=$(( _gmax_raw / 1000 ))
    else
      _gcur="$_gcur_raw"; _gmax="$_gmax_raw"
    fi
    _ggov=$(read_str "$_gd/governor")
    echo "  • ${_gd%/*}: ${_gcur}/${_gmax} MHz [${_ggov:-?}]"
  done
  [ "$_fg" = "0" ] && echo "  • 未探测到标准 GPU devfreq 节点"
  echo ""
  echo "【3. 电池与快充节点】"
  bt=$(awk -v t="$(read_num /sys/class/power_supply/battery/temp)" 'BEGIN{printf "%.1f", t/10}')
  _rt=$(read_str /sys/class/qcom-battery/real_type)
  [ -z "$_rt" ] && _rt=$(read_str /sys/class/power_supply/usb/real_type)
  if [ -z "$_rt" ] && [ -r /sys/class/power_supply/usb/usb_type ]; then
    _rt=$(read_str /sys/class/power_supply/usb/usb_type | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
    case "$_rt" in "Unknown"|"UNKNOWN"|"None"|"none"|"0") _rt="" ;; esac
  fi
  [ -z "$_rt" ] && _rt=$(read_str /sys/class/power_supply/usb/type)
  _hc=$(read_num /sys/class/power_supply/battery/current_now)
  _hv=$(read_num /sys/class/power_supply/battery/voltage_now)
  echo "  • 温度: ${bt}°C | 类型: ${_rt:-未知} | 后端: $(list_charge_backends)"
  echo "  • 电流原值: ${_hc} | 电压原值: ${_hv}"
  echo "  • 慢充节点: $(probe_slow_charge_node_ro) | 活跃Swap: $(count_swaps)"
}

cmd_list_apps() {
  lf="$GAME_PKGS_FILE"; [ "$1" = "art" ] && lf="$ART_PKGS_FILE"
  sel=""; [ -f "$lf" ] && sel=$(grep -vE '^[[:space:]]*(#|$)' "$lf" | tr '\n' '|')
  pm list packages -3 2>/dev/null | sed 's/^package://' | sort | while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    case "|${sel}" in *"|${pkg}|"*) echo "1|${pkg}" ;; *) echo "0|${pkg}" ;; esac
  done
}

cmd_save_pkg_list() {
  tf="$1"; csv="$2"; tmp="${tf}.tmp.$$"; : > "$tmp"
  old_ifs="$IFS"; IFS=','
  if [ "$csv" != "__EMPTY__" ]; then for p in $csv; do c=$(printf '%s' "$p" | tr -cd 'a-zA-Z0-9._-'); [ -n "$c" ] && echo "$c" >> "$tmp"; done; fi
  IFS="$old_ifs"
  if ! mv -f "$tmp" "$tf" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    echo "ERR: 名单写盘失败（目录只读或空间不足）" >&2; return 1
  fi
  echo "OK: 已保存 $(wc -l < "$tf" 2>/dev/null | tr -dc '0-9') 个应用"
}

cmd_apply_profile() {
  init_conf
  _p_cl="$CHARGE_LIMIT"; _p_tb="$THERMAL_BYPASS_TEMP"; _p_gb="$GAME_BYPASS"
  _p_bf="$BYPASS_FORCE"; _p_ov="$OVERRIDE_FULL"; _p_lbg="$LOW_BAT_GUARD"; _p_ref="$REFRESH_MODE"
  note=""; is_module_active "Frosty" && note="（已自动避让 Frosty）"
  [ "$HAPTIC_MODE" = "off" ] && note="${note}（保留全关震动）"
  if [ "$(resolve_charge_backend "$CHARGE_BACKEND" "limit")" = "none" ]; then
    echo "ERR: 当前内核无可用可写控充节点，无法启用控充场景档案" >&2; return 1
  fi
  _p_hap="$HAPTIC_MODE"; _ref_touched=0; _hap_touched=0
  _rollback_profile() {
    CHARGE_LIMIT="$_p_cl"; THERMAL_BYPASS_TEMP="$_p_tb"; GAME_BYPASS="$_p_gb"
    BYPASS_FORCE="$_p_bf"; OVERRIDE_FULL="$_p_ov"; LOW_BAT_GUARD="$_p_lbg"
    REFRESH_MODE="$_p_ref"; HAPTIC_MODE="$_p_hap"
    apply_charge_policy_now >/dev/null 2>&1 || true
    if [ "$_ref_touched" = "1" ]; then
      case "$_p_ref" in keep|auto) apply_refresh auto >/dev/null 2>&1 || true ;; 60|120) apply_refresh "$_p_ref" >/dev/null 2>&1 || true ;; esac
    fi
    if [ "$_hap_touched" = "1" ] && [ "$_p_hap" != "keep" ]; then
      apply_haptic "$_p_hap" >/dev/null 2>&1 || true
    fi
  }
  case "$1" in
    daily)
      CHARGE_LIMIT=80; THERMAL_BYPASS_TEMP=38; GAME_BYPASS=0; BYPASS_FORCE=0; OVERRIDE_FULL=0; LOW_BAT_GUARD=1; REFRESH_MODE=keep
      if ! apply_charge_policy_now; then
        _rollback_profile
        echo "ERR: 切换【日常均衡】失败（硬件控充写入异常），未修改配置并已尝试回滚硬件" >&2; return 1
      fi
      case "$HAPTIC_MODE" in soft|crisp|strong) apply_haptic crisp && { HAPTIC_MODE=crisp; _hap_touched=1; } ;; esac
      case "$_p_ref" in 60|120) if apply_refresh auto; then _ref_touched=1; else REFRESH_MODE="$_p_ref"; note="${note}（刷新率还原失败已保持原值）"; fi ;; esac
      if ! save_conf; then
        _rollback_profile
        echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚【日常均衡】变更" >&2; return 1
      fi
      notify_native_daemon
      echo "✅ 已切【日常均衡】：80%上限+38℃停充+低电护航${note}" ;;
    powersave)
      CHARGE_LIMIT=80; THERMAL_BYPASS_TEMP=38; GAME_BYPASS=0; BYPASS_FORCE=0; OVERRIDE_FULL=0; LOW_BAT_GUARD=1; REFRESH_MODE=60
      if ! apply_charge_policy_now; then
        _rollback_profile
        echo "ERR: 切换【极致省电】失败（硬件控充写入异常），未修改配置并已尝试回滚硬件" >&2; return 1
      fi
      case "$HAPTIC_MODE" in soft|crisp|strong) apply_haptic soft && { HAPTIC_MODE=soft; _hap_touched=1; } ;; esac
      if apply_refresh 60; then _ref_touched=1; else REFRESH_MODE="$_p_ref"; note="${note}（60Hz切换失败已保持原刷新率）"; fi
      if ! save_conf; then
        _rollback_profile
        echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚【极致省电】变更" >&2; return 1
      fi
      notify_native_daemon; cmd_ram_boost >/dev/null 2>&1
      echo "✅ 已切【极致省电】：60Hz+80%上限+低电护航+物理运存整理${note}" ;;
    gaming)
      CHARGE_LIMIT=0; THERMAL_BYPASS_TEMP=38; GAME_BYPASS=1; BYPASS_FORCE=0; OVERRIDE_FULL=0; LOW_BAT_GUARD=0; REFRESH_MODE=120
      if ! apply_charge_policy_now; then
        _rollback_profile
        echo "ERR: 切换【游戏控充】失败（硬件控充写入异常），未修改配置并已尝试回滚硬件" >&2; return 1
      fi
      case "$HAPTIC_MODE" in soft|crisp|strong) apply_haptic strong && { HAPTIC_MODE=strong; _hap_touched=1; } ;; esac
      if apply_refresh 120; then _ref_touched=1; else REFRESH_MODE="$_p_ref"; note="${note}（120Hz切换失败已保持原刷新率）"; fi
      if ! save_conf; then
        _rollback_profile
        echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚【游戏控充】变更" >&2; return 1
      fi
      notify_native_daemon; cmd_ram_boost >/dev/null 2>&1
      echo "✅ 已切【游戏控充】：120Hz+38℃高温停充+游戏停充+清运存${note}" ;;
    *) echo "ERR: 未知档案"; return 1 ;;
  esac
}

cmd_snapshot_env() {
  init_conf; ts=$(date +"%Y%m%d_%H%M%S" 2>/dev/null || echo "latest")
  out_dir=$(resolve_download_dir); out_file="${out_dir}/universal_env_snapshot_${ts}.txt"
  cp -f "$CONF_FILE" "$BACKUP_CONF_FILE" 2>/dev/null
  {
    echo "=== 全机型通用环境清单快照 ($ts) ==="
    echo "--- 工具箱配置 ---"; cat "$CONF_FILE" 2>/dev/null
    echo "--- BootFix 任务 ---"; [ -f "$BOOTFIX_TASKS" ] && cat "$BOOTFIX_TASKS" || echo "(无)"
    echo "--- KSU 模块 ---"
    for md in /data/adb/modules/*; do
      [ -d "$md" ] || continue; st="ENABLED"; [ -f "$md/disable" ] && st="DISABLED"
      echo "  [$st] ${md##*/}"
    done
    echo "--- 第三方应用 ---"; pm list packages -3 2>/dev/null | sed 's/^package://' | sort
  } > "$out_file" 2>&1
  bundle_file="${out_dir}/universal_toolbox_bundle.tar.gz"
  _bfiles=""
  for _bf in config.conf game_pkgs.list art_pkgs.list; do
    [ -f "$CONF_DIR/$_bf" ] && _bfiles="${_bfiles} $_bf"
  done
  if [ -n "$_bfiles" ]; then
    (cd "$CONF_DIR" && tar -czf "${bundle_file}.tmp.$$" $_bfiles 2>/dev/null) && mv -f "${bundle_file}.tmp.$$" "$bundle_file" 2>/dev/null && chmod 0664 "$bundle_file" 2>/dev/null || rm -f "${bundle_file}.tmp.$$" 2>/dev/null
  fi
  if [ -s "$out_file" ]; then
    chmod 0664 "$out_file" 2>/dev/null
    echo "✅ 环境快照与配置备份完成！"
    echo "📄 快照：${out_file} ($(ls -lh "$out_file" 2>/dev/null | awk '{print $5}'))"
    [ -s "$bundle_file" ] && echo "📦 跨刷机便携包：${bundle_file}（含配置+游戏/ART名单，不含可执行任务）"
  else
    echo "❌ 写入失败 (${out_dir})"
  fi
}

_sanitize_conf_file() {
  tr -d '\r' < "$1" 2>/dev/null | grep -E '^(CHARGE_LIMIT|CHARGE_RESUME_DELTA|CHARGE_VOLT_MV|CHARGE_BACKEND|THERMAL_GUARD|THERMAL_BYPASS_TEMP|GAME_BYPASS|BYPASS_FORCE|BYPASS_NOTIFY|SLOW_CHARGE_MA|OVERRIDE_FULL|ACTION_MODE|LOW_BAT_GUARD|BOOTFIX_ENABLE|REFRESH_MODE|ANIM_SCALE|HAPTIC_MODE|TCP_CC|TCP_TUNE|IO_SCHED|WIFI_NOSLEEP|DNS_MODE|DOZE_MODE|LOGD_SILENCE|WQ_POWER_EFF|TELEMETRY_KILL|GMS_DOZE|STEP_THERMAL_LIMIT|THERMAL_TARGET_TEMP|SLEEP_CHARGE_WIN)=[A-Za-z0-9._-]+$' > "$2" 2>/dev/null
  [ -s "$2" ]
}

cmd_restore_cfg() {
  if [ -f "$BACKUP_CONF_FILE" ] && [ ! -L "$BACKUP_CONF_FILE" ]; then
    _rtmp="${CONF_FILE}.tmp.$$"
    if ! _sanitize_conf_file "$BACKUP_CONF_FILE" "$_rtmp"; then
      rm -f "$_rtmp" 2>/dev/null
      echo "❌ 本机备份配置格式异常，已拒绝恢复。" >&2; return 1
    fi
    _got_rlk=0; _rlk_rc=0; acquire_conf_lock || _rlk_rc=$?
    [ "$_rlk_rc" -eq 0 ] && _got_rlk=1
    if [ "$_rlk_rc" -eq 1 ] || ! mv -f "$_rtmp" "$CONF_FILE" 2>/dev/null; then
      rm -f "$_rtmp" 2>/dev/null
      [ "$_got_rlk" = "1" ] && release_conf_lock
      echo "❌ 写入配置文件失败或配置锁正忙，未修改配置。" >&2; return 1
    fi
    [ "$_got_rlk" = "1" ] && release_conf_lock
    init_conf
    save_conf || { echo "❌ 补齐配置项写盘失败。" >&2; return 1; }
    apply_charge_policy_now || echo "⚠️ 控充策略即时应用失败（请检查控充节点权限或插线状态）"
    if [ "$HAPTIC_MODE" != "keep" ] || [ -f "$VIB_BACKUP_FILE" ]; then apply_haptic "$HAPTIC_MODE" || echo "⚠️ 震动策略重放失败，已保留原快照"; fi
    notify_native_daemon
    echo "✅ 已通过白名单校验从本机快照恢复配置并应用控充与震动策略（其余系统项重启后生效）。"
    return 0
  fi
  _bfound=""
  for _bd in "/storage/emulated/0/Download" "/data/media/0/Download" "/data/local/tmp"; do
    [ -s "${_bd}/universal_toolbox_bundle.tar.gz" ] && { _bfound="${_bd}/universal_toolbox_bundle.tar.gz"; break; }
  done
  if [ -n "$_bfound" ]; then
    _stmp="$CONF_DIR/.bundle_import.$$"
    mkdir -p "$_stmp" 2>/dev/null
    _listf="$_stmp/.tarlist"
    tar -tzf "$_bfound" > "$_listf" 2>/dev/null
    _bad=0; _ecnt=0
    while IFS= read -r _ent || [ -n "$_ent" ]; do
      _ecnt=$((_ecnt + 1))
      case "$_ent" in
        config.conf|./config.conf|game_pkgs.list|./game_pkgs.list|art_pkgs.list|./art_pkgs.list) ;;
        *) _bad=1; break ;;
      esac
    done < "$_listf"
    rm -f "$_listf" 2>/dev/null
    if [ "$_bad" = "1" ] || [ "$_ecnt" -eq 0 ]; then
      rm -rf "$_stmp" 2>/dev/null
      echo "❌ 便携包校验失败（含未授权或异常条目），已拒绝导入。" >&2; return 1
    fi
    if tar -xzf "$_bfound" -C "$_stmp" 2>/dev/null && [ -f "$_stmp/config.conf" ] && [ ! -L "$_stmp/config.conf" ]; then
      tr -d '\r' < "$_stmp/config.conf" | grep -E '^(CHARGE_LIMIT|CHARGE_RESUME_DELTA|CHARGE_VOLT_MV|CHARGE_BACKEND|THERMAL_GUARD|THERMAL_BYPASS_TEMP|GAME_BYPASS|BYPASS_FORCE|BYPASS_NOTIFY|SLOW_CHARGE_MA|OVERRIDE_FULL|ACTION_MODE|LOW_BAT_GUARD|BOOTFIX_ENABLE|REFRESH_MODE|ANIM_SCALE|HAPTIC_MODE|TCP_CC|TCP_TUNE|IO_SCHED|WIFI_NOSLEEP|DNS_MODE|DOZE_MODE|LOGD_SILENCE|WQ_POWER_EFF|TELEMETRY_KILL|GMS_DOZE|STEP_THERMAL_LIMIT|THERMAL_TARGET_TEMP|SLEEP_CHARGE_WIN)=[A-Za-z0-9._-]+$' > "$_stmp/config.clean" 2>/dev/null
      if [ ! -s "$_stmp/config.clean" ]; then
        rm -rf "$_stmp" 2>/dev/null
        echo "❌ 便携包配置格式异常，已拒绝导入。" >&2; return 1
      fi
      _got_blk=0; _blk_rc=0; acquire_conf_lock || _blk_rc=$?
      [ "$_blk_rc" -eq 0 ] && _got_blk=1
      if [ "$_blk_rc" -eq 1 ] || ! mv -f "$_stmp/config.clean" "$CONF_FILE" 2>/dev/null; then
        [ "$_got_blk" = "1" ] && release_conf_lock
        rm -rf "$_stmp" 2>/dev/null
        echo "❌ 写入便携包配置失败或配置锁正忙。" >&2; return 1
      fi
      [ "$_got_blk" = "1" ] && release_conf_lock
      for _bf in game_pkgs.list art_pkgs.list; do
        if [ -f "$_stmp/$_bf" ] && [ ! -L "$_stmp/$_bf" ]; then
          tr -d '\r' < "$_stmp/$_bf" | grep -E '^[a-zA-Z0-9._-]+$' > "${CONF_DIR}/${_bf}.tmp.$$" 2>/dev/null && mv -f "${CONF_DIR}/${_bf}.tmp.$$" "$CONF_DIR/$_bf" 2>/dev/null || rm -f "${CONF_DIR}/${_bf}.tmp.$$" 2>/dev/null
        fi
      done
      rm -rf "$_stmp" 2>/dev/null
      init_conf
      save_conf || { echo "❌ 补齐便携包配置写盘失败。" >&2; return 1; }
      apply_charge_policy_now || echo "⚠️ 控充策略即时应用失败（请检查控充节点权限或插线状态）"
      if [ "$HAPTIC_MODE" != "keep" ] || [ -f "$VIB_BACKUP_FILE" ]; then apply_haptic "$HAPTIC_MODE" || echo "⚠️ 震动策略重放失败，已保留原快照"; fi
      notify_native_daemon
      echo "✅ 已通过白名单安全清洗并从便携包导入配置与名单（${_bfound}）。"
      return 0
    fi
    rm -rf "$_stmp" 2>/dev/null
    echo "❌ 便携包解压失败：${_bfound}" >&2; return 1
  fi
  echo "⚠️ 暂无备份，请先点「环境清单快照」（可同步生成跨双清便携包）。"
}

cmd_restore_all() {
  init_conf
  _notes=""; _ra_rc=0; _conf_fail=0
  _f_slow=0; _f_volt=0; _f_pause=0; _f_ref=0; _f_anim=0; _f_wifi=0; _f_dns=0
  _f_tt=0; _f_tcc=0; _f_io=0; _f_tel=0; _f_gms=0; _f_doze=0; _f_logd=0; _f_wq=0

  if ! apply_slow_charge_ma 0 >/dev/null 2>&1; then
    _ra_rc=1; _f_slow=1; _notes="${_notes}\n  ⚠️ 限流节点还原失败，已保留原值记录 (.orig_charge_limit)"
  fi
  if ! apply_charge_volt_mv 0 >/dev/null 2>&1; then
    _ra_rc=1; _f_volt=1; _notes="${_notes}\n  ⚠️ 电压上限节点还原失败，已保留原值记录 (.orig_volt_limit)"
  fi
  if ! resume_all_charging; then
    _ra_rc=1; _f_pause=1; _notes="${_notes}\n  ⚠️ 停充节点还原失败，已保留所有权标记 (.chg_paused_owned)"
  fi
  if [ -s "$VIB_BACKUP_FILE" ]; then
    apply_haptic keep || { _ra_rc=1; _notes="${_notes}\n  ⚠️ 震动快照还原未完全成功，已保留原备份文件"; }
  fi
  if [ "$REFRESH_MODE" != "keep" ] || [ -s "$ORIG_REF_FILE" ] || [ -f "$CONF_DIR/.low_bat_refresh_owned" ]; then
    apply_refresh auto || { _ra_rc=1; _f_ref=1; _notes="${_notes}\n  ⚠️ 刷新率还原失败，已保留原值快照 (.orig_refresh.conf)"; }
  fi
  if [ "$ANIM_SCALE" != "keep" ] || [ -s "$ORIG_ANIM_FILE" ]; then
    apply_anim keep || { _ra_rc=1; _f_anim=1; _notes="${_notes}\n  ⚠️ 动画倍率还原失败，已保留原值快照 (.orig_anim.conf)"; }
  fi
  if [ "$WIFI_NOSLEEP" = "1" ] || [ -s "$ORIG_WIFI_FILE" ]; then
    apply_wifi_nosleep 0 || { _ra_rc=1; _f_wifi=1; _notes="${_notes}\n  ⚠️ Wi-Fi 休眠策略还原失败，已保留原值快照 (.orig_wifi.conf)"; }
  fi
  if [ "$DNS_MODE" != "keep" ] || [ -s "$ORIG_DNS_FILE" ]; then
    apply_dns_mode keep || { _ra_rc=1; _f_dns=1; _notes="${_notes}\n  ⚠️ 私人 DNS 还原失败，已保留原值快照 (.orig_dns.conf)"; }
  fi
  if [ "$TCP_TUNE" = "1" ] || [ -s "$ORIG_TCP_TUNE_FILE" ]; then
    apply_tcp_tune 0 || { _ra_rc=1; _f_tt=1; _notes="${_notes}\n  ⚠️ TCP 缓冲参数还原失败，已保留原值快照 (.orig_tcp_tune.conf)"; }
  fi
  if [ "$TCP_CC" != "keep" ] || [ -f "$ORIG_TCP_FILE" ]; then
    apply_tcp_cc keep || { _ra_rc=1; _f_tcc=1; _notes="${_notes}\n  ⚠️ TCP 拥塞算法还原失败，已保留原值快照 (.orig_tcp_cc)"; }
  fi
  if [ "$IO_SCHED" != "keep" ] || [ -f "$ORIG_IO_FILE" ]; then
    apply_io_sched keep || { _ra_rc=1; _f_io=1; _notes="${_notes}\n  ⚠️ I/O 调度器还原失败，已保留原值快照 (.orig_io_sched)"; }
  fi
  if [ "$TELEMETRY_KILL" = "1" ] || [ -s "$ORIG_TEL_FILE" ] || [ -f "$ORIG_ATRACE_FILE" ] || [ -f "$DISABLED_PKGS_FILE" ]; then
    apply_telemetry_kill 0 || { _ra_rc=1; _f_tel=1; _notes="${_notes}\n  ⚠️ 遥测/扫描设置还原失败，已保留原值快照 (.orig_telemetry.conf)"; }
  fi
  if ! is_module_active "Frosty"; then
    if [ "$GMS_DOZE" = "1" ] || [ -f "$ORIG_GMS_FILE" ]; then
      apply_gms_doze 0 || { _ra_rc=1; _f_gms=1; _notes="${_notes}\n  ⚠️ GMS Doze 还原失败，已保留原值快照 (.orig_gms_doze.conf)"; }
    fi
    if [ "$DOZE_MODE" != "keep" ] || [ -s "$ORIG_DOZE_FILE" ]; then
      apply_doze_mode keep || { _ra_rc=1; _f_doze=1; _notes="${_notes}\n  ⚠️ Doze 档位还原失败，已保留原值快照 (.orig_doze.conf)"; }
    fi
    if [ "$LOGD_SILENCE" = "1" ] || [ -f "$ORIG_LOGD_FILE" ]; then
      apply_logd_silence 0 || { _ra_rc=1; _f_logd=1; _notes="${_notes}\n  ⚠️ logd 属性还原失败，已保留原值快照 (.orig_logd.conf)"; }
    fi
    if [ "$WQ_POWER_EFF" = "1" ] || [ -f "$ORIG_WQ_FILE" ]; then
      apply_wq_eff 0 || { _ra_rc=1; _f_wq=1; _notes="${_notes}\n  ⚠️ workqueue 节点还原失败，已保留原值快照 (.orig_wq.conf)"; }
    fi
  fi
  if [ -n "$MODDIR" ] && [ "$MODDIR" != "/" ] && [ -f "$MODDIR/module.prop" ]; then
    rm -f "$MODDIR/system.prop" 2>/dev/null
  fi

  if [ "$_f_pause" -eq 0 ]; then
    CHARGE_LIMIT=0; CHARGE_RESUME_DELTA=3; CHARGE_BACKEND=auto; THERMAL_GUARD=0; THERMAL_BYPASS_TEMP=0
    GAME_BYPASS=0; BYPASS_FORCE=0; BYPASS_NOTIFY=0; OVERRIDE_FULL=0
  fi
  if [ "$_f_slow" -eq 0 ]; then
    SLOW_CHARGE_MA=0; STEP_THERMAL_LIMIT=0; THERMAL_TARGET_TEMP=0; SLEEP_CHARGE_WIN=off
    rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
  fi
  [ "$_f_volt" -eq 0 ] && CHARGE_VOLT_MV=0
  LOW_BAT_GUARD=0
  if [ "$_f_ref" -eq 0 ] && [ ! -s "$ORIG_REF_FILE" ]; then
    REFRESH_MODE=keep
    rm -f "$CONF_DIR/.low_bat_refresh_owned" 2>/dev/null
  fi
  [ "$_f_anim" -eq 0 ] && [ ! -s "$ORIG_ANIM_FILE" ] && ANIM_SCALE=keep
  [ ! -s "$VIB_BACKUP_FILE" ] && HAPTIC_MODE=keep
  [ "$_f_tcc" -eq 0 ] && [ ! -f "$ORIG_TCP_FILE" ] && TCP_CC=keep
  [ "$_f_tt" -eq 0 ] && [ ! -s "$ORIG_TCP_TUNE_FILE" ] && TCP_TUNE=0
  [ "$_f_io" -eq 0 ] && [ ! -f "$ORIG_IO_FILE" ] && IO_SCHED=keep
  [ "$_f_wifi" -eq 0 ] && [ ! -s "$ORIG_WIFI_FILE" ] && WIFI_NOSLEEP=0
  [ "$_f_dns" -eq 0 ] && [ ! -s "$ORIG_DNS_FILE" ] && DNS_MODE=keep
  [ "$_f_doze" -eq 0 ] && [ ! -s "$ORIG_DOZE_FILE" ] && DOZE_MODE=keep
  [ "$_f_logd" -eq 0 ] && [ ! -f "$ORIG_LOGD_FILE" ] && LOGD_SILENCE=0
  [ "$_f_wq" -eq 0 ] && [ ! -f "$ORIG_WQ_FILE" ] && WQ_POWER_EFF=0
  [ "$_f_tel" -eq 0 ] && [ ! -s "$ORIG_TEL_FILE" ] && [ ! -f "$ORIG_ATRACE_FILE" ] && [ ! -f "$DISABLED_PKGS_FILE" ] && TELEMETRY_KILL=0
  [ "$_f_gms" -eq 0 ] && [ ! -f "$ORIG_GMS_FILE" ] && GMS_DOZE=0

  if ! save_conf; then
    _conf_fail=1
    _notes="${_notes}\n  ⚠️ config.conf 写盘失败（目录只读、空间不足或配置锁忙）"
  fi
  notify_native_daemon
  if [ "$_ra_rc" -eq 0 ] && [ "$_conf_fail" -eq 0 ]; then
    echo "✅ 已完成一键零侵入复位（全部优化/控充/震动/遥测已归零还原）。"
  elif [ "$_ra_rc" -eq 0 ] && [ "$_conf_fail" -eq 1 ]; then
    echo "⚠️ 硬件与系统项已全部还原，但配置写盘失败（config.conf 未更新，请检查存储空间或目录权限）："
  else
    echo "⚠️ 复位部分项未能还原，已保留对应配置与原值快照（可重试）："
  fi
  echo "• 已保留：BootFix 开机自愈任务与自定义名单。"
  [ -n "$_notes" ] && printf '%b\n' "$_notes"
  [ "$_ra_rc" -eq 0 ] && [ "$_conf_fail" -eq 0 ] && return 0 || return 1
}

cmd_wakelocks() {
  echo "====== 熄屏唤醒源排行 (只读) ======"
  dumpsys batterystats --charged 2>/dev/null | grep -E "Time on battery:|Screen off:|Discharge:|Screen off discharge:" | head -n 6 | sed 's/^[[:space:]]*/  /'
  echo ""; echo "【Kernel Wake Locks】"
  dumpsys batterystats --charged 2>/dev/null | awk '/All kernel wake locks:/{f=1;next} /^$/{f=0} f' | head -n 10
  echo ""; echo "【Partial Wake Locks】"
  dumpsys batterystats --charged 2>/dev/null | awk '/All partial wake locks:/{f=1;next} /^$/{f=0} f' | head -n 10
}

cmd_probe_charge() {
  init_conf
  load_custom_nodes
  echo "=== 全机型多厂商充电底层探针 v2.0.0 ==="
  echo "状态: $(read_str /sys/class/power_supply/battery/status) | 电量: $(read_num /sys/class/power_supply/battery/capacity)% | 电流: $(read_num /sys/class/power_supply/battery/current_now)"
  echo "物理插线=$(is_cable_attached) | 硬件停充=$(is_charge_paused_hw) | 可用后端: $(list_charge_backends) | 慢充节点: $(probe_slow_charge_node_ro)"
  if [ -n "$CUSTOM_PAUSE_NODE" ]; then
    echo "  [custom] PAUSE_NODE=$CUSTOM_PAUSE_NODE (val=$(read_str "$CUSTOM_PAUSE_NODE"), pause=$CUSTOM_PAUSE_VAL, resume=$CUSTOM_RESUME_VAL, bypass=$CUSTOM_PAUSE_IS_BYPASS)"
  fi
  if [ -n "$CUSTOM_SLOW_NODE" ]; then
    echo "  [custom] SLOW_NODE=$CUSTOM_SLOW_NODE (val=$(read_str "$CUSTOM_SLOW_NODE"))"
  fi
  for n in     /sys/class/power_supply/usb/present /sys/class/power_supply/usb/online /sys/class/power_supply/usb/type /sys/class/power_supply/usb/usb_type /sys/class/power_supply/usb/real_type /sys/class/power_supply/usb/voltage_now     /sys/class/power_supply/ac/present /sys/class/power_supply/ac/online /sys/class/power_supply/charger/online     /sys/class/qcom-battery/typec_mode /sys/class/qcom-battery/real_type /sys/class/qcom-battery/bypass_charging_enable /sys/devices/platform/charger/bypass_charger /proc/bypass_charging /sys/class/qcom-battery/input_suspend /sys/class/qcom-battery/night_charging     /sys/class/oplus_chg/battery/mmi_charging_enable /sys/class/power_supply/battery/mmi_charging_enable     /sys/class/power_supply/battery/batt_slate_mode /sys/class/power_supply/battery/store_mode     /sys/class/power_supply/battery/charge_disable /sys/class/power_supply/battery/input_suspend     /sys/class/power_supply/mtk-master-charger/charging_enabled /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled     /sys/class/qcom-battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current     /sys/class/qcom-battery/input_current_limit /sys/class/power_supply/usb/input_current_limit /sys/class/power_supply/usb/current_max /sys/class/power_supply/mtk-master-charger/constant_charge_current_max; do
    [ -e "$n" ] && echo "  [$(ls -lLd "$n" 2>/dev/null | awk '{print $1}')] $n = $(read_str "$n")"
  done
  return 0
}

cmd_test_charge() {
  init_conf
  echo "=== 控充 3 秒无损实测 ==="
  [ "$(is_cable_attached)" = "0" ] && { echo "⚠️ 请先插上充电线再测试！"; return 0; }
  _tcap=$(read_num /sys/class/power_supply/battery/capacity)
  if [ "$_tcap" -gt 0 ] && [ "$_tcap" -le 10 ]; then
    echo "⚠️ 当前电量仅 ${_tcap}%（≤10%），为防欠压关机已跳过断充实测。"; return 0
  fi
  be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
  [ "$be" = "none" ] && { echo "❌ 当前内核无可用硬件控充节点"; return 1; }
  [ "$(is_charge_paused_hw)" = "1" ] && echo "ℹ️ 测前已处于停充状态（测后将按当前策略自动保持/恢复）"
  if ! echo "$$" > "$CHARGE_TEST_LOCK" 2>/dev/null; then
    echo "ERR: 无法创建实测互斥锁（目录只读或空间不足）" >&2; return 1
  fi
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null' EXIT
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null; if acquire_hw_lock; then apply_charge_policy_now >/dev/null 2>&1; release_hw_lock; fi; exit 1' INT TERM HUP
  sleep 1
  _tc_pre_c=$(read_num /sys/class/power_supply/battery/current_now)
  _tc_pre_v=$(read_num /sys/class/power_supply/battery/voltage_now)
  _abs_pre="$_tc_pre_c"; [ "$_abs_pre" -lt 0 ] && _abs_pre=$((-_abs_pre))
  echo "后端: $be | 测前: status=$(read_str /sys/class/power_supply/battery/status), curr=${_tc_pre_c}, volt=${_tc_pre_v}"
  _tc_pw_rc=1
  if acquire_hw_lock; then
    pause_charging_with "$be"; _tc_pw_rc=$?
    release_hw_lock
  fi
  if [ "$_tc_pw_rc" -eq 0 ]; then
    sleep 3
    if [ "$(is_cable_attached)" = "0" ]; then
      echo "⚠️ 测试期间已拔除充电线，提前结束并恢复策略"
      if acquire_hw_lock; then apply_charge_policy_now >/dev/null 2>&1; release_hw_lock; fi
      rm -f "$CHARGE_TEST_LOCK"; trap - EXIT INT TERM HUP
      notify_native_daemon; return 0
    fi
    _tc_st=$(read_str /sys/class/power_supply/battery/status)
    _tc_c=$(read_num /sys/class/power_supply/battery/current_now)
    _tc_ca=$(is_cable_attached)
    _tc_ph=$(is_charge_paused_hw)
    echo "停充3秒后: status=${_tc_st}, curr=${_tc_c}, cable=${_tc_ca}, paused=${_tc_ph}"
    _abs_c="$_tc_c"; [ "$_abs_c" -lt 0 ] && _abs_c=$((-_abs_c))
    if [ "$_abs_pre" -gt 25000 ] || [ "$_abs_c" -gt 25000 ]; then
      _tc_ma=$((_abs_c / 1000))
    else
      _tc_ma="$_abs_c"
    fi
    _tc_post_v=$(read_num /sys/class/power_supply/battery/voltage_now)
    if [ "$_tc_ph" = "1" ]; then
      if [ "$_tc_ma" -le 50 ]; then
        echo "💡 判别：真旁路直供（电池近零电流 ~${_tc_ma}mA，充电器直供整机不耗电池）"
      else
        echo "💡 判别：纯输入断充（当前电池供电 ~${_tc_ma}mA；≤15% 自动放行防关机，也可切「夜间停充」后端对比）"
      fi
    fi
    # v2.0.0: 电池直流内阻估算 R_int = |V1 - V0| / |I1 - I0| (mOhm)
    _v0="$_tc_pre_v"; _v1="$_tc_post_v"
    [ "$_v0" -lt 0 ] && _v0=$((-_v0)); [ "$_v1" -lt 0 ] && _v1=$((-_v1))
    [ "$_v0" -gt 100000 ] && _v0=$((_v0 / 1000))
    [ "$_v1" -gt 100000 ] && _v1=$((_v1 / 1000))
    _dv=$((_v1 - _v0)); [ "$_dv" -lt 0 ] && _dv=$((-_dv))
    if [ "$_abs_pre" -gt 25000 ] || [ "$_abs_c" -gt 25000 ]; then
      _i0=$((_tc_pre_c / 1000)); _i1=$((_tc_c / 1000))
    else
      _i0="$_tc_pre_c"; _i1="$_tc_c"
    fi
    _di=$((_i1 - _i0)); [ "$_di" -lt 0 ] && _di=$((-_di))
    if [ "$_di" -ge 300 ] && [ "$_dv" -gt 0 ]; then
      _rint=$(( (_dv * 1000) / _di ))
      _rgrade="优秀"
      [ "$_rint" -gt 120 ] && _rgrade="轻度老化"
      [ "$_rint" -gt 220 ] && _rgrade="明显老化（建议关注低温掉电）"
      echo "🔬 直流内阻估算：~${_rint} mΩ（ΔV=${_dv}mV / ΔI=${_di}mA · 状态：${_rgrade}）"
    fi
  else
    echo "❌ 写入 $be 失败（节点异常或硬件控充锁忙）"
  fi
  if acquire_hw_lock; then apply_charge_policy_now >/dev/null 2>&1; release_hw_lock; fi
  rm -f "$CHARGE_TEST_LOCK"
  trap - EXIT INT TERM HUP
  notify_native_daemon; sleep 1
  echo "恢复后: status=$(read_str /sys/class/power_supply/battery/status), curr=$(read_num /sys/class/power_supply/battery/current_now)"
}

cmd_audit_system() {
  set -- $(count_ksu_modules)
  echo "====== 全机深度审计 v2.0.0 (${2:-0}/${1:-0} 启用) ======"
  echo "机型: $(getprop ro.product.model 2>/dev/null) ($(getprop ro.product.device 2>/dev/null))"
  echo "系统: $(getprop ro.build.version.incremental) / Android $(getprop ro.build.version.release) | Swap: $(count_swaps)"
  echo "守护: $(daemon_health_line)"
  is_module_active "Frosty" && echo "  • Frosty 启用 -> 自动避让 Doze/GMS/logd"
  return 0
}

cmd_export_log() {
  init_conf; ts=$(date +"%Y%m%d_%H%M%S" 2>/dev/null || echo "latest")
  out_dir=$(resolve_download_dir)
  out_file="${out_dir}/universal_diag_${ts}.txt"
  latest_file="${out_dir}/universal_diag_latest.txt"
  {
    echo "=== 全机型通用极客工具箱 v2.0.0 全量诊断日志 ($(date 2>/dev/null)) ==="
    echo ""; cmd_audit_system
    echo ""; cmd_hw_probe
    echo ""; cmd_probe_charge
    echo ""; cmd_ram_top
    echo ""; cmd_wakelocks
    echo ""; cmd_charge_events
    echo ""; cmd_view_bootfix
    echo ""; echo "=== config.conf ==="; cat "$CONF_FILE" 2>/dev/null
    echo ""; echo "=== status JSON ==="; cmd_status
  } > "$out_file" 2>&1
  if [ -s "$out_file" ]; then
    cp -f "$out_file" "$latest_file" 2>/dev/null
    chmod 0664 "$out_file" "$latest_file" 2>/dev/null
    sz=$(ls -lh "$out_file" 2>/dev/null | awk '{print $5}')
    echo "✅ 诊断日志已导出并校验非空！"
    echo "📄 实际路径：${out_file} (${sz})"
    echo "📄 最新副本：${latest_file}"
  else
    echo "❌ 导出失败（文件为空），请检查目录权限：${out_dir}"; return 1
  fi
}

cmd_scan_ads() {
  total_kb=0; dirs_found=0; list_out=""
  for BASE in "/data/media/0/Android/data" "/storage/emulated/0/Android/data"; do [ -d "$BASE" ] && break; done
  if [ -d "$BASE" ]; then
    for appdir in "$BASE"/*; do
      [ -d "$appdir/cache" ] || continue; pkg="${appdir##*/}"
      for sub in splash splash_ad splashAd adcache ad_cache ads pangle gdt csj mbridge tt_ad; do
        target="$appdir/cache/$sub"
        if [ -d "$target" ]; then
          kb=$(du -sk "$target" 2>/dev/null | awk '{print $1}'); : "${kb:=0}"
          total_kb=$((total_kb + kb)); dirs_found=$((dirs_found + 1))
          [ "$dirs_found" -le 20 ] && list_out="${list_out}\n• ${pkg}/cache/${sub} (${kb} KB)"
        fi
      done
    done
  fi
  mb=$(awk -v k="$total_kb" 'BEGIN {printf "%.2f", k/1024}')
  if [ "$dirs_found" -eq 0 ]; then
    echo "FOUND=0"; echo "未扫描到任何开屏广告缓存目录，手机很干净！"
  else
    echo "FOUND=${dirs_found}"; echo "发现 ${dirs_found} 个广告缓存目录（约 ${mb} MB）："
    printf '%b\n' "$list_out"
  fi
}

_decode_ufs_life() {
  case "$1" in
    0x00|0) echo "未定义 (0x00)" ;;
    0x01|1) echo "0% - 10% 已用（健康极佳）" ;;
    0x02|2) echo "10% - 20% 已用（健康良好）" ;;
    0x03|3) echo "20% - 30% 已用（健康良好）" ;;
    0x04|4) echo "30% - 40% 已用（正常）" ;;
    0x05|5) echo "40% - 50% 已用（正常）" ;;
    0x06|6) echo "50% - 60% 已用（中度磨损）" ;;
    0x07|7) echo "60% - 70% 已用（中度磨损）" ;;
    0x08|8) echo "70% - 80% 已用（偏高磨损）" ;;
    0x09|9) echo "80% - 90% 已用（高磨损预警）" ;;
    0x0a|0x0A|10) echo "90% - 100% 已用（临界寿命）" ;;
    0x0b|0x0B|11) echo ">100% 已超设计寿命（建议备份数据）" ;;
    *) echo "原始值: ${1:-未知}" ;;
  esac
}

cmd_storage_health() {
  echo "====== 闪存寿命只读体检 (UFS / eMMC) ======"
  _ufound=0
  for _hd in /sys/devices/platform/soc/*.ufshc/health_descriptor /sys/devices/platform/*.ufshc/health_descriptor /sys/bus/platform/drivers/ufshcd-qcom/*.ufshc/health_descriptor /sys/class/scsi_device/*/device/health_descriptor; do
    [ -d "$_hd" ] || continue
    _ufound=1
    _la=$(read_str "$_hd/life_time_estimation_a")
    _lb=$(read_str "$_hd/life_time_estimation_b")
    _eol=$(read_str "$_hd/eol_info")
    echo "【UFS 闪存健康描述符】($_hd)"
    echo "  • SLC 缓存区磨损 (Type A): $(_decode_ufs_life "$_la")"
    echo "  • TLC/QLC 主区磨损 (Type B): $(_decode_ufs_life "$_lb")"
    case "$_eol" in
      0x01|1) echo "  • 预留块余量 (Pre-EOL): 正常 (<80% 消耗)" ;;
      0x02|2) echo "  • 预留块余量 (Pre-EOL): 警告 (已消耗 80% 预留块)" ;;
      0x03|3) echo "  • 预留块余量 (Pre-EOL): 危急 (已消耗 90%+，请备份数据)" ;;
      *) [ -n "$_eol" ] && echo "  • 预留块余量 (Pre-EOL): $_eol" ;;
    esac
    break
  done
  if [ "$_ufound" = "0" ]; then
    for _ml in /sys/block/mmcblk0/device/life_time; do
      [ -r "$_ml" ] || continue
      _ufound=1
      read -r _ma _mb < "$_ml" 2>/dev/null
      echo "【eMMC 闪存寿命】($_ml)"
      echo "  • Type A 磨损: $(_decode_ufs_life "$_ma")"
      echo "  • Type B 磨损: $(_decode_ufs_life "$_mb")"
    done
  fi
  [ "$_ufound" = "0" ] && echo "ℹ️ 当前内核未暴露标准 UFS health_descriptor 或 eMMC life_time 只读节点。"
  echo ""
  echo "【/data 分区空间】"
  df -h /data 2>/dev/null | awk 'NR==1 || NR==2 {print "  " $0}'
  return 0
}

cmd_sys_diag() {
  echo "====== PSI 卡顿归因 & 实时热降频透视 ======"
  echo "【1. Linux PSI 资源争抢压力 (/proc/pressure)】"
  _has_psi=0
  for _pt in cpu memory io; do
    if [ -r "/proc/pressure/$_pt" ]; then
      _has_psi=1
      echo "  [$_pt]"
      sed 's/^/    /' "/proc/pressure/$_pt" 2>/dev/null
    fi
  done
  [ "$_has_psi" = "0" ] && echo "  • 当前内核未启用 PSI (/proc/pressure)"
  echo ""
  echo "【2. 内存回收与主缺页抖动 (/proc/vmstat)】"
  if [ -r /proc/vmstat ]; then
    grep -E '^(pgmajfault|allocstall|compact_stall|pswpin|pswpout) ' /proc/vmstat 2>/dev/null | sed 's/^/  • /'
  fi
  echo ""
  echo "【3. 活跃温控降频设备 (cooling_device cur_state > 0)】"
  _act_cd=0
  for _cd in /sys/class/thermal/cooling_device*; do
    [ -d "$_cd" ] || continue
    _cs=$(read_num "$_cd/cur_state")
    if [ "$_cs" -gt 0 ] 2>/dev/null; then
      _act_cd=$((_act_cd + 1))
      _ct=$(read_str "$_cd/type")
      _cm=$(read_num "$_cd/max_state")
      echo "  • ${_ct:-${_cd##*/}}: 档位 ${_cs} / ${_cm}"
    fi
  done
  [ "$_act_cd" = "0" ] && echo "  ✅ 当前无活跃热降频设备（全部 cur_state=0）"
  return 0
}

WAKEUP_SNAP_FILE="$CONF_DIR/.wakeup_snap.tsv"

cmd_wakeup_snap() {
  _cnt=0
  _tmp="${WAKEUP_SNAP_FILE}.tmp.$$"
  : > "$_tmp" 2>/dev/null || { echo "ERR: 无法写入快照" >&2; return 1; }
  for _wd in /sys/class/wakeup/wakeup*; do
    [ -d "$_wd" ] || continue
    _wn=$(read_str "$_wd/name")
    [ -z "$_wn" ] && _wn="${_wd##*/}"
    _wt=$(read_num "$_wd/active_time_ms")
    _we=$(read_num "$_wd/event_count")
    printf '%s\t%s\t%s\n' "$_wn" "$_wt" "$_we" >> "$_tmp" 2>/dev/null
    _cnt=$((_cnt + 1))
  done
  if [ "$_cnt" -eq 0 ]; then
    rm -f "$_tmp" 2>/dev/null
    echo "ℹ️ 当前内核未暴露 /sys/class/wakeup/wakeup* 节点，可使用「唤醒源」查看 dumpsys batterystats。"
    return 0
  fi
  _ts=$(date +%s 2>/dev/null || echo 0)
  if ! { printf '#TS=%s\n' "$_ts"; cat "$_tmp"; } > "${WAKEUP_SNAP_FILE}.out.$$" 2>/dev/null || ! mv -f "${WAKEUP_SNAP_FILE}.out.$$" "$WAKEUP_SNAP_FILE" 2>/dev/null; then
    rm -f "$_tmp" "${WAKEUP_SNAP_FILE}.out.$$" 2>/dev/null
    echo "ERR: 唤醒基线快照写盘失败" >&2; return 1
  fi
  rm -f "$_tmp" 2>/dev/null
  echo "✅ 已记录 ${_cnt} 个内核唤醒源基线！"
  echo "💡 现在请熄屏待机几分钟（或一整晚），点亮后再点「结束并计算差分」即可揪出增量 Top 12 偷电驱动。"
}

cmd_wakeup_diff() {
  if [ ! -s "$WAKEUP_SNAP_FILE" ]; then
    echo "⚠️ 尚未记录采样基线，请先点「开始基线采样」。"
    return 0
  fi
  _cur_tmp="${WAKEUP_SNAP_FILE}.cur.$$"
  : > "$_cur_tmp" 2>/dev/null
  for _wd in /sys/class/wakeup/wakeup*; do
    [ -d "$_wd" ] || continue
    _wn=$(read_str "$_wd/name")
    [ -z "$_wn" ] && _wn="${_wd##*/}"
    _wt=$(read_num "$_wd/active_time_ms")
    _we=$(read_num "$_wd/event_count")
    printf '%s\t%s\t%s\n' "$_wn" "$_wt" "$_we" >> "$_cur_tmp" 2>/dev/null
  done
  _now_ts=$(date +%s 2>/dev/null || echo 0)
  _old_ts=$(sed -n '1s/^#TS=//p' "$WAKEUP_SNAP_FILE" 2>/dev/null | tr -dc '0-9')
  _dur=$(( _now_ts - ${_old_ts:-0} )); [ "$_dur" -lt 0 ] && _dur=0
  echo "====== 内核唤醒源增量 Top 12（采样跨度 ${_dur} 秒）======"
  awk -F'\t' '
    NR==FNR { if ($0 !~ /^#/) { bt[$1]+=$2; be[$1]+=$3 } next }
    { ct[$1]+=$2; ce[$1]+=$3 }
    END {
      for (k in ct) {
        dt = ct[k] - (bt[k] + 0); de = ce[k] - (be[k] + 0);
        if (dt > 0 || de > 0) printf "%012d\t%-32s +%d ms  (+%d 次)\n", dt, k, dt, de;
      }
    }
  ' "$WAKEUP_SNAP_FILE" "$_cur_tmp" 2>/dev/null | sort -r | head -n 12 | cut -f2-
  rm -f "$_cur_tmp" 2>/dev/null
  return 0
}

cmd_charge_events() {
  echo "====== 最近控充状态事件日志 (最多 100 条) ======"
  if [ -s "$CHARGE_EVENTS_LOG" ]; then
    tail -n 40 "$CHARGE_EVENTS_LOG"
  else
    echo "（暂无状态变更记录；守护运行期间发生插拔线、停充、恢复或抢权时自动记录）"
  fi
  return 0
}

cmd_scan_charge_nodes() {
  echo "=== 全机可写充放电/限流/限压节点扫描 ==="
  _sc_cnt=0
  for _dir in /sys/class/power_supply/battery /sys/class/power_supply/usb /sys/class/power_supply/bms /sys/class/power_supply/mtk-master-charger /sys/class/qcom-battery /sys/class/oplus_chg/battery; do
    [ -d "$_dir" ] || continue
    for _f in "$_dir"/*; do
      [ -f "$_f" ] || continue
      _bn="${_f##*/}"
      case "$_bn" in
        *suspend*|*disable*|*enable*|*bypass*|*night*|*slate*|*store*|*current*|*voltage_max*|*charge_control*)
          if is_pause_node_writable "$_f"; then
            _perm=$(ls -lLd "$_f" 2>/dev/null | awk '{print $1}')
            echo "  [${_perm}] ${_f} = $(read_str "$_f")"
            _sc_cnt=$((_sc_cnt + 1))
          fi ;;
      esac
    done
  done
  for _ex in /sys/devices/platform/charger/bypass_charger /proc/bypass_charging; do
    if [ -f "$_ex" ] && is_pause_node_writable "$_ex"; then
      _perm=$(ls -lLd "$_ex" 2>/dev/null | awk '{print $1}')
      echo "  [${_perm}] ${_ex} = $(read_str "$_ex")"
      _sc_cnt=$((_sc_cnt + 1))
    fi
  done
  [ "$_sc_cnt" -eq 0 ] && echo "  未扫描到可写充电控制节点"
  return 0
}

cmd_get_custom_nodes() {
  load_custom_nodes
  _pr=1; _sr=1; _vr=1
  [ -n "$CUSTOM_PAUSE_NODE" ] && { is_pause_node_writable "$CUSTOM_PAUSE_NODE" || _pr=0; }
  [ -n "$CUSTOM_SLOW_NODE" ] && { is_pause_node_writable "$CUSTOM_SLOW_NODE" || _sr=0; }
  [ -n "$CUSTOM_VOLT_NODE" ] && { is_pause_node_writable "$CUSTOM_VOLT_NODE" || _vr=0; }
  printf '{"pause_node":"%s","pause_val":"%s","resume_val":"%s","pause_is_bypass":%s,"slow_node":"%s","volt_node":"%s","pause_ready":%s,"slow_ready":%s,"volt_ready":%s}\n' \
    "$(json_escape "$CUSTOM_PAUSE_NODE")" "$(json_escape "$CUSTOM_PAUSE_VAL")" "$(json_escape "$CUSTOM_RESUME_VAL")" \
    "$(safe_int "$CUSTOM_PAUSE_IS_BYPASS")" "$(json_escape "$CUSTOM_SLOW_NODE")" "$(json_escape "$CUSTOM_VOLT_NODE")" \
    "$_pr" "$_sr" "$_vr"
}

cmd_save_custom_nodes() {
  # Args: pause_node|pause_val|resume_val|pause_is_bypass|slow_node|volt_node
  IFS='|' read -r _pn _pv _rv _pb _sn _vn << EOF
$1
EOF
  for _chk in "$_pn" "$_sn" "$_vn"; do
    [ -z "$_chk" ] && continue
    case "$_chk" in
      *..*) echo "ERR: 节点路径禁止包含 .. ($_chk)" >&2; return 1 ;;
      /sys/*|/proc/*) ;;
      *) echo "ERR: 节点路径必须以 /sys/ 或 /proc/ 开头 ($_chk)" >&2; return 1 ;;
    esac
    case "$_chk" in
      *[!a-zA-Z0-9_./-]*) echo "ERR: 节点路径含非法字符 ($_chk)" >&2; return 1 ;;
    esac
    if [ -e "$_chk" ] || [ -L "$_chk" ]; then
      _rp=""
      if command -v realpath >/dev/null 2>&1; then
        _rp=$(realpath "$_chk" 2>/dev/null)
      elif [ -d "${_chk%/*}" ]; then
        _rp="$(cd -P "${_chk%/*}" 2>/dev/null && pwd)/${_chk##*/}"
      fi
      if [ -n "$_rp" ]; then
        case "$_rp" in
          /sys/*|/proc/*) ;;
          *) echo "ERR: 节点真实路径逃出 /sys 或 /proc ($_rp)" >&2; return 1 ;;
        esac
      fi
      if [ ! -f "$_chk" ] || ! is_pause_node_writable "$_chk"; then
        echo "ERR: 目标节点不可写或非普通节点 ($_chk)" >&2; return 1
      fi
    fi
  done
  case "${_pv:-1}" in *[!a-zA-Z0-9_-]*) echo "ERR: PAUSE_VAL 非法" >&2; return 1 ;; esac
  case "${_rv:-0}" in *[!a-zA-Z0-9_-]*) echo "ERR: RESUME_VAL 非法" >&2; return 1 ;; esac
  [ "$_pb" = "1" ] && _pb=1 || _pb=0

  _tmp="${CUSTOM_NODES_FILE}.tmp.$$"
  {
    echo "# 自定义控充节点覆盖配置（由 WebUI 向导生成）"
    [ -n "$_pn" ] && printf 'PAUSE_NODE=%s\n' "$_pn" || echo "# PAUSE_NODE="
    printf 'PAUSE_VAL=%s\n' "${_pv:-1}"
    printf 'RESUME_VAL=%s\n' "${_rv:-0}"
    printf 'PAUSE_IS_BYPASS=%s\n' "$_pb"
    [ -n "$_sn" ] && printf 'SLOW_NODE=%s\n' "$_sn" || echo "# SLOW_NODE="
    [ -n "$_vn" ] && printf 'VOLT_NODE=%s\n' "$_vn" || echo "# VOLT_NODE="
  } > "$_tmp" 2>/dev/null
  _missing_note=""
  for _chk in "$_pn" "$_sn" "$_vn"; do
    [ -z "$_chk" ] && continue
    [ -e "$_chk" ] || _missing_note="（提示：部分节点当前不存在，将在驱动就绪后生效）"
  done
  if [ -s "$_tmp" ] && mv -f "$_tmp" "$CUSTOM_NODES_FILE" 2>/dev/null; then
    rm -f "$CONF_DIR/.slow_node_cache" "$CONF_DIR/.volt_node_cache" 2>/dev/null
    notify_native_daemon
    echo "OK: 自定义节点配置已保存并热重载${_missing_note}"
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  echo "ERR: 写入 custom_nodes.conf 失败" >&2
  return 1
}

init_conf
ACTION="$1"; ARG="$2"
_HW_LOCKED=0
case "$ACTION" in
  set_charge_limit|set_thermal_guard|set_thermal_bypass|set_bypass|toggle_override|set_charge_backend|set_slow_charge|set_thermal_target|set_step_thermal|set_sleep_charge_win|set_charge_volt|set_resume_delta|set_game_bypass|save_custom_nodes|apply_profile|restore_all|restore_cfg)
    _hw_rc=0
    acquire_hw_lock || _hw_rc=$?
    if [ "$_hw_rc" -eq 0 ]; then
      _HW_LOCKED=1
      trap '[ "$_HW_LOCKED" = "1" ] && release_hw_lock' EXIT
      trap '[ "$_HW_LOCKED" = "1" ] && release_hw_lock; exit 130' INT TERM HUP
    elif [ "$_hw_rc" -eq 1 ]; then
      echo "ERR: 硬件控充操作正忙，请稍后重试" >&2; exit 1
    fi ;;
esac
case "$ACTION" in
  status) cmd_status ;;
  summary) cmd_summary ;;
  wakelocks) cmd_wakelocks ;;
  probe_charge) cmd_probe_charge ;;
  test_charge) cmd_test_charge ;;
  audit_system|audit_v2) cmd_audit_system ;;
  export_log) cmd_export_log ;;
  scan_ads) cmd_scan_ads ;;
  ram_boost) cmd_ram_boost ;;
  ram_top) cmd_ram_top ;;
  clean_dumps) cmd_clean_dumps ;;
  clean_ota) cmd_clean_ota ;;
  wifi_refresh) cmd_wifi_refresh ;;
  hw_probe) cmd_hw_probe ;;
  storage_health) cmd_storage_health ;;
  sys_diag) cmd_sys_diag ;;
  wakeup_snap) cmd_wakeup_snap ;;
  wakeup_diff) cmd_wakeup_diff ;;
  charge_events) cmd_charge_events ;;
  scan_charge_nodes) cmd_scan_charge_nodes ;;
  get_custom_nodes) cmd_get_custom_nodes ;;
  save_custom_nodes) cmd_save_custom_nodes "$ARG" ;;
  set_resume_delta)
    case "$ARG" in
      2|3|5|10)
        CHARGE_RESUME_DELTA="$ARG"
        save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }
        notify_native_daemon; echo "OK: 复充回差已设为 -${ARG}%" ;;
      *) echo "ERR: 无效回差 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_charge_volt)
    case "$ARG" in
      0|4050|4100|4150|4200)
        if [ "$ARG" != "0" ] && [ -z "$(probe_volt_node)" ]; then
          echo "ERR: 当前内核无可用可写电压上限节点 (voltage_max)" >&2; exit 1
        fi
        _prev_cv="$CHARGE_VOLT_MV"; CHARGE_VOLT_MV="$ARG"
        if ! apply_charge_policy_now; then
          CHARGE_VOLT_MV="$_prev_cv"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 截止电压 ${ARG}mV 写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          CHARGE_VOLT_MV="$_prev_cv"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        if [ "$ARG" = "0" ]; then echo "OK: 物理截止电压限制已关闭并恢复原值"; elif [ -f "$CONF_DIR/.orig_volt_limit" ]; then echo "OK: 物理截止电压已设为 ${ARG}mV"; else echo "OK: 已记录截止电压 ${ARG}mV（原厂当前上限更严，自动让行不抬高）"; fi ;;
      *) echo "ERR: 无效电压值 ($ARG)" >&2; exit 1 ;;
    esac ;;
  run_bootfix) cmd_run_bootfix ;;
  view_bootfix) cmd_view_bootfix ;;
  list_apps) cmd_list_apps "$ARG" ;;
  save_game_pkgs) cmd_save_pkg_list "$GAME_PKGS_FILE" "$ARG" && notify_native_daemon ;;
  save_art_pkgs) cmd_save_pkg_list "$ART_PKGS_FILE" "$ARG" ;;
  apply_profile) cmd_apply_profile "$ARG" ;;
  snapshot_env|backup_cfg) cmd_snapshot_env ;;
  restore_cfg) cmd_restore_cfg ;;
  restore_all) cmd_restore_all ;;
  _apply_refresh_raw) apply_refresh "$ARG" ;;
  set_bootfix_enable)
    case "$ARG" in
      0|1) BOOTFIX_ENABLE="$ARG"; save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }; echo "OK: 开机自愈已更新 ($ARG)" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_action_mode)
    case "$ARG" in
      lock|ram_boost|toggle_override) ACTION_MODE="$ARG"; save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }; echo "OK: 快捷按钮已设为 $ARG" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_thermal_bypass)
    case "$ARG" in
      0|36|38|40|42)
        if [ "$ARG" != "0" ] && [ "$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")" = "none" ]; then
          echo "ERR: 当前内核无可用可写控充节点，无法开启高温停充" >&2; exit 1
        fi
        _prev_tb="$THERMAL_BYPASS_TEMP"; THERMAL_BYPASS_TEMP="$ARG"
        if ! apply_charge_policy_now; then
          THERMAL_BYPASS_TEMP="$_prev_tb"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 高温自动旁路 ${ARG}℃ 硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          THERMAL_BYPASS_TEMP="$_prev_tb"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon; echo "OK: 高温自动旁路已设为 ${ARG}℃" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_game_bypass)
    case "$ARG" in
      0|1)
        if [ "$ARG" = "1" ] && [ "$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")" = "none" ]; then
          echo "ERR: 当前内核无可用可写控充节点，无法开启游戏旁路" >&2; exit 1
        fi
        _prev_gb="$GAME_BYPASS"; GAME_BYPASS="$ARG"
        if [ "$ARG" = "0" ] && ! apply_charge_policy_now; then
          GAME_BYPASS="$_prev_gb"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 关闭游戏旁路时硬件恢复失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          GAME_BYPASS="$_prev_gb"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        notify_native_daemon; echo "OK: 游戏自动旁路已更新 ($ARG)" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_bypass_notify)
    case "$ARG" in
      0|1) BYPASS_NOTIFY="$ARG"; save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }; notify_native_daemon; echo "OK: 旁路静默通知已更新 ($ARG)" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_slow_charge)
    case "$ARG" in
      0)
        _old_sc="$SLOW_CHARGE_MA"
        SLOW_CHARGE_MA=0
        if [ "$(is_cable_attached)" = "1" ]; then
          _had_orig=0; [ -f "$CONF_DIR/.orig_charge_limit" ] && _had_orig=1
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
          _as_rc=$?
          if [ "$_as_rc" -eq 1 ]; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 限流状态还原失败，请检查内核节点权限" >&2; exit 1
          fi
          if ! save_conf; then
            SLOW_CHARGE_MA="$_old_sc"; apply_charge_policy_now >/dev/null 2>&1 || true
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
          fi
          notify_native_daemon
          _eff=$(read_active_slow_ma)
          if [ "$_as_rc" -eq 2 ]; then
            echo "OK: 已关闭手动限流（原厂温控当前更严，自动让行）"
          elif [ "$_eff" -gt 0 ]; then
            echo "OK: 已关闭手动限流（当前仍由阶梯温控/睡眠窗维持 ${_eff}mA）"
          elif [ "$_had_orig" = "1" ]; then
            echo "OK: 手动限流已关闭并恢复原值"
          else
            echo "OK: 手动限流已关闭（节点未被模块改动，无需还原）"
          fi
        else
          if ! apply_charge_policy_now; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 限流状态还原失败，请检查内核节点权限" >&2; exit 1
          fi
          if ! save_conf; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1
          fi
          notify_native_daemon
          echo "OK: 手动限流已关闭（当前未插线）"
        fi ;;
      1000|1500|2000)
        _scn=$(probe_slow_charge_node)
        if [ -z "$_scn" ]; then
          echo "ERR: 当前内核无可用可写限流节点（如 usb/current_max 为只读 0444）" >&2; exit 1
        fi
        _old_sc="$SLOW_CHARGE_MA"
        _ca=$(is_cable_attached)
        if [ "$_ca" = "1" ] && [ "$OVERRIDE_FULL" != "1" ]; then
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge "$ARG" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
          _as_rc=$?
          if [ "$_as_rc" -eq 1 ]; then
            echo "ERR: 写入限流节点 (${_scn}) 失败，未修改配置" >&2; exit 1
          fi
          SLOW_CHARGE_MA="$ARG"
          if ! save_conf; then
            SLOW_CHARGE_MA="$_old_sc"; apply_charge_policy_now >/dev/null 2>&1 || true
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
          fi
          notify_native_daemon
          _eff=$(read_active_slow_ma)
          if [ "$_as_rc" -eq 2 ]; then
            echo "OK: 已记录限流慢充 ${ARG}mA（原厂温控当前更严，自动让行不反向抬高）"
          elif [ "$_sc_cap" -gt 0 ] && [ "$_sc_cap" -le 15 ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（低电 ≤15% 应急豁免，充过 15% 后生效）"
          elif [ "$_eff" -gt 0 ] && [ "$_eff" -lt "$ARG" ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（当前温控/睡眠窗更严，生效 ${_eff}mA）"
          else
            echo "OK: 限流慢充已生效 ${ARG}mA（节点 ${_scn}）"
          fi
        else
          SLOW_CHARGE_MA="$ARG"
          if ! save_conf; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1
          fi
          notify_native_daemon
          if [ "$_ca" = "0" ]; then
            echo "OK: 已记录限流慢充 ${ARG}mA，插上充电器后生效（当前未插线）"
          else
            echo "OK: 已记录限流慢充 ${ARG}mA（临时充满放行中，取消后生效）"
          fi
        fi ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_thermal_target)
    case "$ARG" in
      0|36|37|38|39)
        if [ "$ARG" != "0" ] && [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启三档阶梯温控" >&2; exit 1
        fi
        _prev_tt="$THERMAL_TARGET_TEMP"; _prev_st="$STEP_THERMAL_LIMIT"
        THERMAL_TARGET_TEMP="$ARG"; STEP_THERMAL_LIMIT=0
        if ! apply_charge_policy_now; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 三档阶梯温控硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        if [ "$ARG" = "0" ]; then
          echo "OK: 恒温控流已关闭"
        elif [ "$(is_cable_attached)" = "1" ]; then
          echo "OK: 三档阶梯温控已锁定目标 ${ARG}℃（三档滞回限流）"
        else
          echo "OK: 已设阶梯温控目标 ${ARG}℃（插上充电器后自动接管）"
        fi ;;
      *) echo "ERR: 无效目标温度 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_step_thermal)
    case "$ARG" in
      0)
        _prev_tt="$THERMAL_TARGET_TEMP"; _prev_st="$STEP_THERMAL_LIMIT"
        THERMAL_TARGET_TEMP=0; STEP_THERMAL_LIMIT=0
        if ! apply_charge_policy_now; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 关闭阶梯温控时硬件还原失败，已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        echo "OK: 三档阶梯温控已关闭" ;;
      1)
        if [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启三档阶梯温控" >&2; exit 1
        fi
        _prev_tt="$THERMAL_TARGET_TEMP"; _prev_st="$STEP_THERMAL_LIMIT"
        THERMAL_TARGET_TEMP=38; STEP_THERMAL_LIMIT=0
        if ! apply_charge_policy_now; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 38℃ 阶梯温控硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          THERMAL_TARGET_TEMP="$_prev_tt"; STEP_THERMAL_LIMIT="$_prev_st"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        echo "OK: 已开启 38℃ 三档阶梯温控" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_sleep_charge_win)
    case "$ARG" in
      off|2300_0630|2230_0700|0000_0600)
        if [ "$ARG" != "off" ] && [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启定时睡眠慢充" >&2; exit 1
        fi
        _prev_sw="$SLEEP_CHARGE_WIN"; SLEEP_CHARGE_WIN="$ARG"
        if ! apply_charge_policy_now; then
          SLEEP_CHARGE_WIN="$_prev_sw"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 定时睡眠慢充硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          SLEEP_CHARGE_WIN="$_prev_sw"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        if [ "$ARG" = "off" ]; then
          echo "OK: 定时睡眠慢充已关闭"
        else
          [ "$(is_cable_attached)" = "1" ] && echo "OK: 定时睡眠慢充已设为 $ARG（<80% 1.5A / ≥80% 1.0A，起床放行）" || echo "OK: 已记录定时睡眠慢充 $ARG（插线且进入时段后自动生效）"
        fi ;;
      *) echo "ERR: 无效时间窗 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_low_bat_guard)
    case "$ARG" in
      0|1) LOW_BAT_GUARD="$ARG"; save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }; notify_native_daemon; echo "OK: 低电自动护航已更新 ($ARG)" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_haptic)
    _prev_hap="$HAPTIC_MODE"
    case "$ARG" in
      keep)
        _had_vb=0; [ -f "$VIB_BACKUP_FILE" ] && _had_vb=1
        if [ "$_had_vb" = "1" ]; then
          if apply_haptic keep; then
            HAPTIC_MODE="keep"
            if ! save_conf; then
              [ "$_prev_hap" != "keep" ] && apply_haptic "$_prev_hap" >/dev/null 2>&1 || true
              echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚震动设置" >&2; exit 1
            fi
            echo "OK: 已无损还原修改前的系统震动设置"
          else
            echo "ERR: 震动快照还原失败，已保留原备份文件" >&2; exit 1
          fi
        else
          HAPTIC_MODE="keep"
          save_conf || { echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙）" >&2; exit 1; }
          echo "OK: 已交还系统管理（当前无震动修改快照）"
        fi ;;
      off)
        if apply_haptic off; then
          HAPTIC_MODE="off"
          if ! save_conf; then
            apply_haptic "$_prev_hap" >/dev/null 2>&1 || true
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚震动设置" >&2; exit 1
          fi
          echo "OK: 已取消全机所有震动（含闹钟；切回「随系统」可无损还原）"
        else
          echo "ERR: 全关震动写入或快照校验失败，未修改配置" >&2; exit 1
        fi ;;
      soft|crisp|strong)
        if apply_haptic "$ARG"; then
          HAPTIC_MODE="$ARG"
          if ! save_conf; then
            apply_haptic "$_prev_hap" >/dev/null 2>&1 || true
            echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚震动设置" >&2; exit 1
          fi
          echo "OK: 线性马达触感已设为 $ARG（切回「随系统」可无损还原）"
        else
          echo "ERR: 震动档位切换或基线还原失败，已保留原快照" >&2; exit 1
        fi ;;
      *) echo "ERR: 无效震动档位 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_wifi_nosleep)
    case "$ARG" in
      0|1)
        _prev="$WIFI_NOSLEEP"; _applied=0
        if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -s "$ORIG_WIFI_FILE" ]; then
          apply_wifi_nosleep "$ARG" || { echo "ERR: Wi-Fi 防断流写入失败" >&2; exit 1; }
          _applied=1
        fi
        WIFI_NOSLEEP="$ARG"
        if ! save_conf; then
          [ "$_applied" = "1" ] && { apply_wifi_nosleep "$_prev" >/dev/null 2>&1 || true; }
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: Wi-Fi 防断流已更新 ($ARG)" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_dns)
    case "$ARG" in
      keep|off|alidns|dnspod|google)
        _prev="$DNS_MODE"; _applied=0
        if [ "$ARG" != "keep" ] || [ "$_prev" != "keep" ] || [ -s "$ORIG_DNS_FILE" ]; then
          apply_dns_mode "$ARG" || { echo "ERR: 私人 DNS 写入失败" >&2; exit 1; }
          _applied=1
        fi
        DNS_MODE="$ARG"
        if ! save_conf; then
          [ "$_applied" = "1" ] && { apply_dns_mode "$_prev" >/dev/null 2>&1 || true; }
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: 私人 DNS 已设为 $ARG" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_doze_mode)
    case "$ARG" in keep|light|deep) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" != "keep" ] && { echo "⚠️ Frosty 启用中，已自动避让"; exit 0; }
    _prev="$DOZE_MODE"; _applied=0
    if [ "$ARG" != "keep" ] || [ "$_prev" != "keep" ] || [ -s "$ORIG_DOZE_FILE" ]; then
      apply_doze_mode "$ARG" || { echo "ERR: Doze 设置写入失败" >&2; exit 1; }
      _applied=1
    fi
    DOZE_MODE="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_doze_mode "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: Doze 档位已设为 $ARG" ;;
  set_logd)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，跳过 logd"; exit 0; }
    _prev="$LOGD_SILENCE"; _applied=0
    if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -f "$ORIG_LOGD_FILE" ]; then
      apply_logd_silence "$ARG" || { echo "ERR: 日志静默属性写入失败" >&2; exit 1; }
      _applied=1
    fi
    LOGD_SILENCE="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_logd_silence "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: 日志静默已更新" ;;
  set_wq_eff)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，跳过工作队列"; exit 0; }
    _prev="$WQ_POWER_EFF"; _applied=0
    if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -f "$ORIG_WQ_FILE" ]; then
      apply_wq_eff "$ARG" || { echo "ERR: 当前内核不支持或无权修改 workqueue/power_efficient" >&2; exit 1; }
      _applied=1
    fi
    WQ_POWER_EFF="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_wq_eff "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: 工作队列节能已更新" ;;
  set_telemetry_kill)
    case "$ARG" in
      0|1)
        _prev="$TELEMETRY_KILL"; _applied=0
        if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -s "$ORIG_TEL_FILE" ] || [ -f "$ORIG_ATRACE_FILE" ] || [ -f "$DISABLED_PKGS_FILE" ]; then
          apply_telemetry_kill "$ARG" || { echo "ERR: 遥测开关写入失败" >&2; exit 1; }
          _applied=1
        fi
        TELEMETRY_KILL="$ARG"
        if ! save_conf; then
          [ "$_applied" = "1" ] && { apply_telemetry_kill "$_prev" >/dev/null 2>&1 || true; }
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: 后台遥测与扫描设置已更新" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_gms_doze)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，已自动避让 GMS Doze"; exit 0; }
    _prev="$GMS_DOZE"; _applied=0
    if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -f "$ORIG_GMS_FILE" ]; then
      _gms_rc=0; apply_gms_doze "$ARG" || _gms_rc=$?
      if [ "$_gms_rc" -eq 2 ]; then
        echo "ERR: 本机未安装 GMS 谷歌框架，无需开启" >&2; exit 1
      elif [ "$_gms_rc" -ne 0 ]; then
        echo "ERR: GMS Doze 写入失败" >&2; exit 1
      fi
      _applied=1
    fi
    GMS_DOZE="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_gms_doze "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: GMS Doze 已更新" ;;
  set_charge_backend)
    case "$ARG" in
      auto)
        _prev_be="$CHARGE_BACKEND"
        if [ "$(is_charge_paused_owned)" = "1" ] && ! resume_all_charging; then
          echo "ERR: 旧后端恢复失败，未切换后端" >&2; exit 1
        fi
        CHARGE_BACKEND="auto"
        if ! apply_charge_policy_now; then
          CHARGE_BACKEND="$_prev_be"; apply_charge_policy_now >/dev/null 2>&1
          echo "ERR: 切换后端 auto 写入失败，已回滚" >&2; exit 1
        fi
        if ! save_conf; then
          CHARGE_BACKEND="$_prev_be"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon; echo "OK: 后端已切为 auto" ;;
      custom|bypass|mtk_bypass|proc_bypass|oplus_mmi|oplus_bat_mmi|samsung_slate|input_suspend|bat_suspend|pixel_disable|samsung_store|night_charging|mtk_chg_enabled|charging_enabled|bat_chg_enabled)
        _av_be=$(list_charge_backends)
        case " $_av_be " in
          *" $ARG "*)
            _prev_be="$CHARGE_BACKEND"
            if [ "$(is_charge_paused_owned)" = "1" ] && ! resume_all_charging; then
              echo "ERR: 旧后端恢复失败，未切换后端" >&2; exit 1
            fi
            CHARGE_BACKEND="$ARG"
            if ! apply_charge_policy_now; then
              CHARGE_BACKEND="$_prev_be"; apply_charge_policy_now >/dev/null 2>&1
              echo "ERR: 切换后端 $ARG 写入失败，已回滚" >&2; exit 1
            fi
            if ! save_conf; then
              CHARGE_BACKEND="$_prev_be"; apply_charge_policy_now >/dev/null 2>&1 || true
              echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
            fi
            notify_native_daemon; echo "OK: 后端已切为 $ARG" ;;
          *)
            echo "ERR: 当前内核无「${ARG}」控充节点，未修改配置（可用：${_av_be:-无}）" >&2; exit 1 ;;
        esac ;;
      *) echo "ERR: 无效后端 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_charge_limit)
    case "$ARG" in
      0|60|70|80|85|90)
        if [ "$ARG" != "0" ] && [ "$(resolve_charge_backend "$CHARGE_BACKEND" "limit")" = "none" ]; then
          echo "ERR: 当前内核无可用可写控充节点，无法设置充电上限" >&2; exit 1
        fi
        _prev_cl="$CHARGE_LIMIT"; _prev_ov="$OVERRIDE_FULL"
        CHARGE_LIMIT="$ARG"; [ "$ARG" = "0" ] && OVERRIDE_FULL=0
        if ! apply_charge_policy_now; then
          CHARGE_LIMIT="$_prev_cl"; OVERRIDE_FULL="$_prev_ov"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 充电上限 ${ARG}% 硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          CHARGE_LIMIT="$_prev_cl"; OVERRIDE_FULL="$_prev_ov"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon; echo "OK: 充电上限 ${ARG}%" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_thermal_guard)
    case "$ARG" in
      0|1)
        if [ "$ARG" = "1" ] && [ "$(resolve_charge_backend "$CHARGE_BACKEND" "limit")" = "none" ]; then
          echo "ERR: 当前内核无可用可写控充节点，无法开启 42℃ 紧急保护" >&2; exit 1
        fi
        _prev_tg="$THERMAL_GUARD"; THERMAL_GUARD="$ARG"
        if ! apply_charge_policy_now; then
          THERMAL_GUARD="$_prev_tg"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 42℃紧急保护硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
        fi
        if ! save_conf; then
          THERMAL_GUARD="$_prev_tg"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon; echo "OK: 42℃紧急保护已更新" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_bypass)
    case "$ARG" in
      1)
        if [ "$(is_cable_attached)" = "0" ]; then
          echo "ERR: 当前未插线，请先插上充电器再开启手动停充" >&2; exit 1
        fi
        _bcap=$(read_num /sys/class/power_supply/battery/capacity)
        if [ "$_bcap" -gt 0 ] && [ "$_bcap" -le 15 ]; then
          echo "ERR: 电量仅 ${_bcap}%（≤15% 防关机保护红线），已拒绝开启手动停充" >&2; exit 1
        fi
        _bbe=$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")
        if [ "$_bbe" = "none" ]; then
          echo "ERR: 当前内核无可用硬件控充节点" >&2; exit 1
        fi
        _prev_bf="$BYPASS_FORCE"; _prev_ov="$OVERRIDE_FULL"
        if ! pause_charging_with "$_bbe"; then
          echo "ERR: 写入控充节点 (${_bbe}) 失败，未开启手动停充" >&2; exit 1
        fi
        BYPASS_FORCE=1; OVERRIDE_FULL=0
        if ! save_conf; then
          BYPASS_FORCE="$_prev_bf"; OVERRIDE_FULL="$_prev_ov"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        load_custom_nodes
        case "$_bbe" in
          bypass|mtk_bypass|proc_bypass) echo "OK: 已开启硬件旁路直供 (${_bbe})" ;;
          custom)
            if [ "$CUSTOM_PAUSE_IS_BYPASS" = "1" ]; then
              echo "OK: 已开启自定义硬件旁路直供 (custom)"
            else
              echo "OK: 已开启自定义节点暂停充电 (custom)"
            fi ;;
          night_charging) echo "OK: 已开启停充保护 (${_bbe})" ;;
          *) echo "OK: 已暂停充电（${_bbe}，实际旁路或电池供电取决于内核驱动）" ;;
        esac ;;
      0)
        _prev_bf="$BYPASS_FORCE"; BYPASS_FORCE=0
        if ! apply_charge_policy_now; then
          BYPASS_FORCE="$_prev_bf"
          echo "ERR: 恢复充电失败，保留原停充状态记录" >&2; exit 1
        fi
        if ! save_conf; then
          BYPASS_FORCE="$_prev_bf"; apply_charge_policy_now >/dev/null 2>&1 || true
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
        fi
        notify_native_daemon
        [ "$(is_cable_attached)" = "1" ] && echo "OK: 已恢复正常充电" || echo "OK: 已取消手动停充（当前未插线）" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  toggle_override)
    if [ "$OVERRIDE_FULL" = "1" ]; then
      _prev_ov="$OVERRIDE_FULL"; OVERRIDE_FULL=0
      if ! apply_charge_policy_now; then
        OVERRIDE_FULL="$_prev_ov"; apply_charge_policy_now >/dev/null 2>&1 || true
        echo "ERR: 取消临时充满时硬件写入失败，未修改配置并已尝试回滚" >&2; exit 1
      fi
      if ! save_conf; then
        OVERRIDE_FULL="$_prev_ov"; apply_charge_policy_now >/dev/null 2>&1 || true
        echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
      fi
      notify_native_daemon
      echo "🔒 已取消临时充满"
    else
      if [ "$(is_cable_attached)" = "0" ]; then
        echo "ERR: 当前未插线，请先插上充电器后再点「临时充满」" >&2; exit 1
      fi
      _prev_ov="$OVERRIDE_FULL"; _prev_bf="$BYPASS_FORCE"
      OVERRIDE_FULL=1; BYPASS_FORCE=0
      if ! apply_charge_policy_now; then
        OVERRIDE_FULL="$_prev_ov"; BYPASS_FORCE="$_prev_bf"; apply_charge_policy_now >/dev/null 2>&1 || true
        echo "ERR: 放行临时充满时硬件恢复失败，未修改配置并已尝试回滚" >&2; exit 1
      fi
      if ! save_conf; then
        OVERRIDE_FULL="$_prev_ov"; BYPASS_FORCE="$_prev_bf"; apply_charge_policy_now >/dev/null 2>&1 || true
        echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚硬件" >&2; exit 1
      fi
      notify_native_daemon
      echo "🔓 已开启临时充满（拔线自动复位）"
    fi ;;
  set_refresh)
    case "$ARG" in
      keep|auto|60|120)
        _prev="$REFRESH_MODE"; _applied=0
        if [ "$ARG" = "keep" ]; then
          if [ "$_prev" != "keep" ] || [ -s "$ORIG_REF_FILE" ]; then
            apply_refresh auto || { echo "ERR: 刷新率还原失败" >&2; exit 1; }
            _applied=1
          fi
        else
          apply_refresh "$ARG" || { echo "ERR: 刷新率写入失败" >&2; exit 1; }
          _applied=1
        fi
        REFRESH_MODE="$ARG"
        if ! save_conf; then
          if [ "$_applied" = "1" ]; then
            case "$_prev" in keep|auto) apply_refresh auto >/dev/null 2>&1 || true ;; 60|120) apply_refresh "$_prev" >/dev/null 2>&1 || true ;; esac
          fi
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: 刷新率已设为 $ARG" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_anim)
    case "$ARG" in
      keep|0.5|0.75|1.0|1.25|1.5)
        _prev="$ANIM_SCALE"; _applied=0
        if [ "$ARG" = "keep" ]; then
          if [ "$_prev" != "keep" ] || [ -s "$ORIG_ANIM_FILE" ]; then
            apply_anim keep || { echo "ERR: 动画倍率还原失败" >&2; exit 1; }
            _applied=1
          fi
        else
          apply_anim "$ARG" || { echo "ERR: 动画倍率写入失败" >&2; exit 1; }
          _applied=1
        fi
        ANIM_SCALE="$ARG"
        if ! save_conf; then
          [ "$_applied" = "1" ] && { apply_anim "$_prev" >/dev/null 2>&1 || true; }
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: 动画倍率已设为 $ARG" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_tcp_cc)
    case "$ARG" in ""|*[!a-zA-Z0-9_-]*) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    _prev="$TCP_CC"; _applied=0
    if [ "$ARG" != "keep" ] || [ "$_prev" != "keep" ] || [ -f "$ORIG_TCP_FILE" ]; then
      apply_tcp_cc "$ARG" || { echo "ERR: TCP 算法 $ARG 不可用或写入失败" >&2; exit 1; }
      _applied=1
    fi
    TCP_CC="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_tcp_cc "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: TCP 算法已更新" ;;
  set_tcp_tune)
    case "$ARG" in
      0|1)
        _prev="$TCP_TUNE"; _applied=0
        if [ "$ARG" != "0" ] || [ "$_prev" != "0" ] || [ -s "$ORIG_TCP_TUNE_FILE" ]; then
          apply_tcp_tune "$ARG" || { echo "ERR: TCP 低延迟参数写入失败" >&2; exit 1; }
          _applied=1
        fi
        TCP_TUNE="$ARG"
        if ! save_conf; then
          [ "$_applied" = "1" ] && { apply_tcp_tune "$_prev" >/dev/null 2>&1 || true; }
          echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
        fi
        echo "OK: TCP 低延迟已更新" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_io_sched)
    case "$ARG" in ""|*[!a-zA-Z0-9_-]*) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    _prev="$IO_SCHED"; _applied=0
    if [ "$ARG" != "keep" ] || [ "$_prev" != "keep" ] || [ -f "$ORIG_IO_FILE" ]; then
      apply_io_sched "$ARG" || { echo "ERR: I/O 调度器 $ARG 不可用或写入失败" >&2; exit 1; }
      _applied=1
    fi
    IO_SCHED="$ARG"
    if ! save_conf; then
      [ "$_applied" = "1" ] && { apply_io_sched "$_prev" >/dev/null 2>&1 || true; }
      echo "ERR: 配置写盘失败（目录只读、空间不足或配置锁忙），已尝试回滚" >&2; exit 1
    fi
    echo "OK: I/O 调度已切为 $ARG" ;;
  fstrim_ufs) command -v sm >/dev/null 2>&1 && sm fstrim >/dev/null 2>&1; command -v fstrim >/dev/null 2>&1 && fstrim -v /data 2>&1 || echo "✅ 已触发 UFS fstrim 整理。" ;;
  drop_caches)
    b=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo); sync; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; sleep 1
    a=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo); echo "✅ 已释放页缓存：${b} MB -> ${a} MB" ;;
  clean_ads)
    kb=0; dc=0
    for BASE in "/data/media/0/Android/data" "/storage/emulated/0/Android/data"; do [ -d "$BASE" ] && break; done
    if [ -d "$BASE" ]; then
      for appdir in "$BASE"/*; do
        [ -d "$appdir/cache" ] || continue
        for sub in splash splash_ad splashAd adcache ad_cache ads pangle gdt csj mbridge tt_ad; do
          t="$appdir/cache/$sub"; [ -d "$t" ] && { k=$(du -sk "$t" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$t" 2>/dev/null; dc=$((dc + 1)); }
        done
      done
    fi
    echo "✅ 已清理 ${dc} 个广告缓存目录，释放 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。" ;;
  dexopt_hot|art_compile)
    echo "开始对已选高频应用执行 ART speed-profile 精准编译..."
    [ -s "$ART_PKGS_FILE" ] && priority=$(grep -vE '^[[:space:]]*(#|$)' "$ART_PKGS_FILE" | tr '\n' ' ') || priority="com.tencent.mm com.tencent.mobileqq tv.danmaku.bili com.coolapk.market com.android.systemui"
    cnt=0; dl=""
    for p in $priority; do
      pm path "$p" </dev/null >/dev/null 2>&1 && cmd package compile -m speed-profile "$p" </dev/null >/dev/null 2>&1 && { cnt=$((cnt + 1)); dl="${dl}\n  ✓ ${p}"; }
    done
    echo "✅ 已精准编译 ${cnt} 个应用："; printf '%b\n' "$dl" ;;
  reboot) svc power reboot 2>/dev/null || /system/bin/reboot ;;
  *) echo "Unknown command: $ACTION"; exit 1 ;;
esac
