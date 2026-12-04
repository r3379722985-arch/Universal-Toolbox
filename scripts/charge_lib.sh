#!/system/bin/sh
# Universal Multi-Vendor Charging & Sensor Library v2.0.0

read_num() {
  _rn=""
  [ -r "$1" ] && read -r _rn _ < "$1" 2>/dev/null
  case "$_rn" in
    ""|-|*[!0-9-]*|?*-*) echo "0" ;;
    -0*)
      _rn="${_rn#-}"
      while [ "${_rn#0}" != "$_rn" ] && [ -n "${_rn#0}" ]; do _rn="${_rn#0}"; done
      [ "$_rn" = "0" ] && echo "0" || echo "-$_rn" ;;
    0?*)
      while [ "${_rn#0}" != "$_rn" ] && [ -n "${_rn#0}" ]; do _rn="${_rn#0}"; done
      echo "$_rn" ;;
    *) echo "$_rn" ;;
  esac
}

_CR=$(printf '\r')

# Android 无 /etc/localtime，显式按系统 date %z 推导 POSIX TZ 串（如 UTC-8）并导出，
# 确保各机型和跨时区环境下的「睡眠充电窗口」严格按本地时间判定。
unichg_export_tz() {
  [ -n "${TZ:-}" ] && return 0
  _z=$(date +%z 2>/dev/null)
  case "$_z" in
    [+-][0-9][0-9][0-9][0-9]) ;;
    *) unset _z; return 0 ;;
  esac
  _sg=$(printf '%s' "$_z" | cut -c1)
  _hh=$(printf '%s' "$_z" | cut -c2-3); _hh=${_hh#0}
  _mm=$(printf '%s' "$_z" | cut -c4-5); _mm=${_mm#0}
  [ -z "$_hh" ] && _hh=0
  [ -z "$_mm" ] && _mm=0
  _min=$(( _hh * 60 + _mm ))
  [ "$_sg" = "-" ] && _min=$(( 0 - _min ))
  _off=$(( 0 - _min ))          # POSIX 偏移 = UTC - 本地
  _osg="+"
  if [ "$_off" -lt 0 ]; then _osg="-"; _off=$(( 0 - _off )); fi
  _oh=$(( _off / 60 )); _om=$(( _off % 60 ))
  if [ "$_om" -eq 0 ]; then TZ="UTC${_osg}${_oh}"; else TZ="UTC${_osg}${_oh}:$(printf '%02d' "$_om")"; fi
  export TZ
  unset _z _sg _hh _mm _min _off _osg _oh _om
  return 0
}

read_str() {
  _rs=""
  [ -r "$1" ] && IFS= read -r _rs < "$1" 2>/dev/null
  case "$_rs" in *${_CR}) _rs="${_rs%${_CR}}" ;; esac
  printf '%s' "$_rs"
}

is_screen_on() {
  _iso_found=0
  for _iso_bl in /sys/class/backlight/*/brightness /sys/class/leds/lcd-backlight/brightness; do
    if [ -r "$_iso_bl" ]; then
      _iso_found=1
      [ "$(read_num "$_iso_bl")" -gt 0 ] && { echo 1; return 0; }
    fi
  done
  [ "$_iso_found" = "1" ] && { echo 0; return 0; }
  dumpsys display </dev/null 2>/dev/null | grep -q "mScreenState=ON" && echo 1 || echo 0
}

is_cable_attached() {
  _ica_has_p=0
  for _ica_p in /sys/class/power_supply/usb/present /sys/class/power_supply/ac/present /sys/class/power_supply/wireless/present /sys/class/power_supply/dc/present; do
    if [ -f "$_ica_p" ]; then
      _ica_has_p=1
      [ "$(read_num "$_ica_p")" = "1" ] && { echo 1; return 0; }
    fi
  done
  for _ica_p in /sys/class/power_supply/usb/online /sys/class/power_supply/ac/online /sys/class/power_supply/wireless/online /sys/class/power_supply/charger/online /sys/class/power_supply/main/online /sys/class/power_supply/dc/online /sys/class/power_supply/pc_port/online; do
    [ "$(read_num "$_ica_p")" = "1" ] && { echo 1; return 0; }
  done
  [ "$(read_str /sys/class/power_supply/battery/status)" = "Charging" ] && { echo 1; return 0; }
  _ica_tm_none=0
  for _ica_tm in /sys/class/qcom-battery/typec_mode /sys/class/power_supply/usb/typec_mode; do
    if [ -r "$_ica_tm" ]; then
      case "$(read_str "$_ica_tm")" in
        "") ;;
        "Nothing"|"0"|"Nothing attached"|"none"|"NONE") _ica_tm_none=1 ;;
        *) echo 1; return 0 ;;
      esac
    fi
  done
  if [ "$_ica_tm_none" = "1" ] || [ "$_ica_has_p" = "1" ]; then
    echo 0; return 0
  fi
  for _ica_uv in /sys/class/power_supply/usb/voltage_now /sys/class/power_supply/usb/voltage_avg; do
    if [ -r "$_ica_uv" ]; then
      _ica_v=$(read_num "$_ica_uv")
      if [ "$_ica_v" -gt 3500000 ] || { [ "$_ica_v" -ge 3500 ] && [ "$_ica_v" -le 30000 ]; }; then
        echo 1; return 0
      fi
    fi
  done
  for _ica_rt in /sys/class/qcom-battery/real_type /sys/class/qcom-battery/usb_real_type /sys/class/power_supply/usb/real_type; do
    if [ -r "$_ica_rt" ]; then
      case "$(read_str "$_ica_rt")" in
        ""|"Unknown"|"UNKNOWN"|"0"|"None"|"none"|"NONE"|"Disconnected") ;;
        *) echo 1; return 0 ;;
      esac
    fi
  done
  if [ -r "/sys/class/power_supply/usb/usb_type" ]; then
    _ut=$(read_str /sys/class/power_supply/usb/usb_type)
    _ut_act=$(printf '%s' "$_ut" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
    case "$_ut_act" in
      ""|"Unknown"|"UNKNOWN"|"0"|"None"|"none"|"NONE") ;;
      *) echo 1; return 0 ;;
    esac
  fi
  echo 0
}

CUSTOM_NODES_FILE="/data/adb/universal_toolbox/custom_nodes.conf"

load_custom_nodes() {
  CUSTOM_PAUSE_NODE=""; CUSTOM_PAUSE_VAL="1"; CUSTOM_RESUME_VAL="0"; CUSTOM_PAUSE_IS_BYPASS="0"; CUSTOM_SLOW_NODE=""; CUSTOM_VOLT_NODE=""
  [ -r "$CUSTOM_NODES_FILE" ] || return 0
  while IFS= read -r _cl || [ -n "$_cl" ]; do
    _cl=$(printf '%s' "$_cl" | tr -d '\r')
    case "$_cl" in ''|\#*) continue ;; esac
    _ck="${_cl%%=*}"; _cv="${_cl#*=}"
    case "$_ck" in
      PAUSE_NODE)
        case "$_cv" in *..*) ;; /sys/*|/proc/*) CUSTOM_PAUSE_NODE="$_cv" ;; esac ;;
      PAUSE_VAL)       [ -n "$_cv" ] && CUSTOM_PAUSE_VAL="$_cv" ;;
      RESUME_VAL)      [ -n "$_cv" ] && CUSTOM_RESUME_VAL="$_cv" ;;
      PAUSE_IS_BYPASS) [ "$_cv" = "1" ] && CUSTOM_PAUSE_IS_BYPASS="1" || CUSTOM_PAUSE_IS_BYPASS="0" ;;
      SLOW_NODE)
        case "$_cv" in *..*) ;; /sys/*|/proc/*) CUSTOM_SLOW_NODE="$_cv" ;; esac ;;
      VOLT_NODE)
        case "$_cv" in *..*) ;; /sys/*|/proc/*) CUSTOM_VOLT_NODE="$_cv" ;; esac ;;
    esac
  done < "$CUSTOM_NODES_FILE"
}

is_pause_node_writable() {
  _pn="$1"
  [ -f "$_pn" ] || return 1
  case "$(ls -lLd "$_pn" 2>/dev/null)" in
    -?w*|-????w*) return 0 ;;
    *) return 1 ;;
  esac
}

list_charge_backends() {
  load_custom_nodes
  _lcb_out=""
  [ -n "$CUSTOM_PAUSE_NODE" ] && is_pause_node_writable "$CUSTOM_PAUSE_NODE" && _lcb_out="${_lcb_out} custom"
  is_pause_node_writable "/sys/class/qcom-battery/bypass_charging_enable" && _lcb_out="${_lcb_out} bypass"
  is_pause_node_writable "/sys/devices/platform/charger/bypass_charger" && _lcb_out="${_lcb_out} mtk_bypass"
  is_pause_node_writable "/proc/bypass_charging" && _lcb_out="${_lcb_out} proc_bypass"
  is_pause_node_writable "/sys/class/oplus_chg/battery/mmi_charging_enable" && _lcb_out="${_lcb_out} oplus_mmi"
  is_pause_node_writable "/sys/class/power_supply/battery/mmi_charging_enable" && _lcb_out="${_lcb_out} oplus_bat_mmi"
  is_pause_node_writable "/sys/class/power_supply/battery/batt_slate_mode" && _lcb_out="${_lcb_out} samsung_slate"
  is_pause_node_writable "/sys/class/qcom-battery/input_suspend" && _lcb_out="${_lcb_out} input_suspend"
  is_pause_node_writable "/sys/class/power_supply/battery/input_suspend" && ! is_pause_node_writable "/sys/class/qcom-battery/input_suspend" && _lcb_out="${_lcb_out} bat_suspend"
  is_pause_node_writable "/sys/class/power_supply/battery/charge_disable" && _lcb_out="${_lcb_out} pixel_disable"
  is_pause_node_writable "/sys/class/power_supply/battery/store_mode" && _lcb_out="${_lcb_out} samsung_store"
  is_pause_node_writable "/sys/class/qcom-battery/night_charging" && _lcb_out="${_lcb_out} night_charging"
  is_pause_node_writable "/sys/class/power_supply/mtk-master-charger/charging_enabled" && _lcb_out="${_lcb_out} mtk_chg_enabled"
  is_pause_node_writable "/sys/class/power_supply/battery/charging_enabled" && _lcb_out="${_lcb_out} charging_enabled"
  is_pause_node_writable "/sys/class/power_supply/battery/battery_charging_enabled" && _lcb_out="${_lcb_out} bat_chg_enabled"
  printf '%s' "$_lcb_out" | sed 's/^ //'
}

resolve_charge_backend() {
  _rcb_pref="$1"; _rcb_purpose="$2"
  load_custom_nodes
  case "$_rcb_pref" in
    custom) [ -n "$CUSTOM_PAUSE_NODE" ] && is_pause_node_writable "$CUSTOM_PAUSE_NODE" && { echo "custom"; return; } ;;
    bypass) is_pause_node_writable "/sys/class/qcom-battery/bypass_charging_enable" && { echo "bypass"; return; } ;;
    mtk_bypass) is_pause_node_writable "/sys/devices/platform/charger/bypass_charger" && { echo "mtk_bypass"; return; } ;;
    proc_bypass) is_pause_node_writable "/proc/bypass_charging" && { echo "proc_bypass"; return; } ;;
    oplus_mmi) is_pause_node_writable "/sys/class/oplus_chg/battery/mmi_charging_enable" && { echo "oplus_mmi"; return; } ;;
    oplus_bat_mmi) is_pause_node_writable "/sys/class/power_supply/battery/mmi_charging_enable" && { echo "oplus_bat_mmi"; return; } ;;
    samsung_slate) is_pause_node_writable "/sys/class/power_supply/battery/batt_slate_mode" && { echo "samsung_slate"; return; } ;;
    input_suspend) is_pause_node_writable "/sys/class/qcom-battery/input_suspend" && { echo "input_suspend"; return; } ;;
    bat_suspend) is_pause_node_writable "/sys/class/power_supply/battery/input_suspend" && { echo "bat_suspend"; return; } ;;
    pixel_disable) is_pause_node_writable "/sys/class/power_supply/battery/charge_disable" && { echo "pixel_disable"; return; } ;;
    samsung_store) is_pause_node_writable "/sys/class/power_supply/battery/store_mode" && { echo "samsung_store"; return; } ;;
    night_charging) is_pause_node_writable "/sys/class/qcom-battery/night_charging" && { echo "night_charging"; return; } ;;
    mtk_chg_enabled) is_pause_node_writable "/sys/class/power_supply/mtk-master-charger/charging_enabled" && { echo "mtk_chg_enabled"; return; } ;;
    charging_enabled) is_pause_node_writable "/sys/class/power_supply/battery/charging_enabled" && { echo "charging_enabled"; return; } ;;
    bat_chg_enabled) is_pause_node_writable "/sys/class/power_supply/battery/battery_charging_enabled" && { echo "bat_chg_enabled"; return; } ;;
  esac
  [ -n "$CUSTOM_PAUSE_NODE" ] && is_pause_node_writable "$CUSTOM_PAUSE_NODE" && { echo "custom"; return; }
  if [ "$_rcb_purpose" = "bypass" ]; then
    is_pause_node_writable "/sys/class/qcom-battery/bypass_charging_enable" && { echo "bypass"; return; }
    is_pause_node_writable "/sys/devices/platform/charger/bypass_charger" && { echo "mtk_bypass"; return; }
    is_pause_node_writable "/proc/bypass_charging" && { echo "proc_bypass"; return; }
    is_pause_node_writable "/sys/class/oplus_chg/battery/mmi_charging_enable" && { echo "oplus_mmi"; return; }
    is_pause_node_writable "/sys/class/power_supply/battery/mmi_charging_enable" && { echo "oplus_bat_mmi"; return; }
    is_pause_node_writable "/sys/class/power_supply/battery/batt_slate_mode" && { echo "samsung_slate"; return; }
    is_pause_node_writable "/sys/class/qcom-battery/input_suspend" && { echo "input_suspend"; return; }
    is_pause_node_writable "/sys/class/power_supply/battery/input_suspend" && { echo "bat_suspend"; return; }
    is_pause_node_writable "/sys/class/qcom-battery/night_charging" && { echo "night_charging"; return; }
  fi
  is_pause_node_writable "/sys/class/qcom-battery/input_suspend" && { echo "input_suspend"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/input_suspend" && { echo "bat_suspend"; return; }
  is_pause_node_writable "/sys/class/oplus_chg/battery/mmi_charging_enable" && { echo "oplus_mmi"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/mmi_charging_enable" && { echo "oplus_bat_mmi"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/batt_slate_mode" && { echo "samsung_slate"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/charge_disable" && { echo "pixel_disable"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/store_mode" && { echo "samsung_store"; return; }
  is_pause_node_writable "/sys/class/qcom-battery/night_charging" && { echo "night_charging"; return; }
  is_pause_node_writable "/sys/devices/platform/charger/bypass_charger" && { echo "mtk_bypass"; return; }
  is_pause_node_writable "/proc/bypass_charging" && { echo "proc_bypass"; return; }
  is_pause_node_writable "/sys/class/power_supply/mtk-master-charger/charging_enabled" && { echo "mtk_chg_enabled"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/charging_enabled" && { echo "charging_enabled"; return; }
  is_pause_node_writable "/sys/class/power_supply/battery/battery_charging_enabled" && { echo "bat_chg_enabled"; return; }
  echo "none"
}

write_node_idempotent() {
  _wni_node="$1"; _wni_val="$2"
  [ -f "$_wni_node" ] || return 1
  [ "$(read_str "$_wni_node")" = "$_wni_val" ] && return 0
  is_pause_node_writable "$_wni_node" || return 1
  printf '%s' "$_wni_val" > "$_wni_node" 2>/dev/null || echo "$_wni_val" > "$_wni_node" 2>/dev/null
  [ "$(read_str "$_wni_node")" = "$_wni_val" ] && return 0 || return 1
}

NIGHT_CHG_OWNED="/data/adb/universal_toolbox/.night_chg_owned"
CHG_PAUSE_OWNED="/data/adb/universal_toolbox/.chg_paused_owned"

record_pause_owned() {
  _rpo_node="$1"; _rpo_res="$2"
  [ -n "$_rpo_node" ] && [ -n "$_rpo_res" ] || return 1
  mkdir -p "${CHG_PAUSE_OWNED%/*}" 2>/dev/null || return 1
  if [ -r "$CHG_PAUSE_OWNED" ] && grep -Fqx "${_rpo_node}|${_rpo_res}" "$CHG_PAUSE_OWNED" 2>/dev/null; then
    return 0
  fi
  printf '%s|%s\n' "$_rpo_node" "$_rpo_res" >> "$CHG_PAUSE_OWNED" 2>/dev/null || return 1
  [ -r "$CHG_PAUSE_OWNED" ] && grep -Fqx "${_rpo_node}|${_rpo_res}" "$CHG_PAUSE_OWNED" 2>/dev/null
}

remove_pause_owned() {
  _rmp_node="$1"
  [ -n "$_rmp_node" ] && [ -s "$CHG_PAUSE_OWNED" ] || return 0
  _rmp_tmp="${CHG_PAUSE_OWNED}.del.$$"
  _rmp_rc=0
  grep -Fv "${_rmp_node}|" "$CHG_PAUSE_OWNED" > "$_rmp_tmp" 2>/dev/null || _rmp_rc=$?
  if [ "$_rmp_rc" -eq 0 ] && [ -s "$_rmp_tmp" ]; then
    mv -f "$_rmp_tmp" "$CHG_PAUSE_OWNED" 2>/dev/null || rm -f "$_rmp_tmp" 2>/dev/null
  elif [ "$_rmp_rc" -eq 1 ] && [ -f "$_rmp_tmp" ] && [ ! -s "$_rmp_tmp" ]; then
    rm -f "$_rmp_tmp" "$CHG_PAUSE_OWNED" 2>/dev/null
  else
    rm -f "$_rmp_tmp" 2>/dev/null
    return 1
  fi
}

resume_all_charging() {
  _rac_fail=0
  if [ -f "$CHG_PAUSE_OWNED" ]; then
    if [ ! -r "$CHG_PAUSE_OWNED" ]; then
      _rac_fail=1
    elif [ -s "$CHG_PAUSE_OWNED" ]; then
      _rac_rem="${CHG_PAUSE_OWNED}.rem.$$"
      _rac_rem_ok=1
      : > "$_rac_rem" 2>/dev/null || _rac_rem_ok=0
      while IFS='|' read -r _rac_nd _rac_rv || [ -n "$_rac_nd" ]; do
        [ -n "$_rac_nd" ] && [ -n "$_rac_rv" ] || continue
        if [ -e "$_rac_nd" ]; then
          if [ "$(read_str "$_rac_nd")" != "$_rac_rv" ]; then
            if ! is_pause_node_writable "$_rac_nd" || ! write_node_idempotent "$_rac_nd" "$_rac_rv"; then
              _rac_fail=1
              if [ "$_rac_rem_ok" = "1" ]; then
                printf '%s|%s\n' "$_rac_nd" "$_rac_rv" >> "$_rac_rem" 2>/dev/null || _rac_rem_ok=0
              fi
            fi
          fi
        fi
      done < "$CHG_PAUSE_OWNED"
      if [ "$_rac_fail" -eq 0 ]; then
        rm -f "$_rac_rem" "$CHG_PAUSE_OWNED" 2>/dev/null
      elif [ "$_rac_rem_ok" = "1" ] && [ -s "$_rac_rem" ]; then
        mv -f "$_rac_rem" "$CHG_PAUSE_OWNED" 2>/dev/null || rm -f "$_rac_rem" 2>/dev/null
      else
        rm -f "$_rac_rem" 2>/dev/null
      fi
    else
      # 空标记（旧版残留）不做全量清零，直接清理以免误伤厂商/第三方停充状态
      rm -f "$CHG_PAUSE_OWNED" 2>/dev/null
    fi
  fi
  if [ -f "$NIGHT_CHG_OWNED" ]; then
    _nc_fail=0
    if [ -e "/sys/class/qcom-battery/night_charging" ] && [ "$(read_str "/sys/class/qcom-battery/night_charging")" != "0" ]; then
      if ! is_pause_node_writable "/sys/class/qcom-battery/night_charging" || ! write_node_idempotent "/sys/class/qcom-battery/night_charging" "0"; then
        _nc_fail=1
        _rac_fail=1
      fi
    fi
    [ "$_nc_fail" -eq 0 ] && rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
  fi
  return "$_rac_fail"
}

pause_charging_with() {
  load_custom_nodes
  _pw_nd=""; _pw_pv=""; _pw_rv=""; _pw_is_nc=0
  case "$1" in
    custom)
      [ -n "$CUSTOM_PAUSE_NODE" ] && [ -f "$CUSTOM_PAUSE_NODE" ] || return 1
      _pw_nd="$CUSTOM_PAUSE_NODE"; _pw_pv="$CUSTOM_PAUSE_VAL"; _pw_rv="$CUSTOM_RESUME_VAL" ;;
    bypass)
      _pw_nd="/sys/class/qcom-battery/bypass_charging_enable"; _pw_pv="1"; _pw_rv="0" ;;
    mtk_bypass)
      _pw_nd="/sys/devices/platform/charger/bypass_charger"; _pw_pv="1"; _pw_rv="0" ;;
    proc_bypass)
      _pw_nd="/proc/bypass_charging"; _pw_pv="1"; _pw_rv="0" ;;
    oplus_mmi)
      _pw_nd="/sys/class/oplus_chg/battery/mmi_charging_enable"; _pw_pv="0"; _pw_rv="1" ;;
    oplus_bat_mmi)
      _pw_nd="/sys/class/power_supply/battery/mmi_charging_enable"; _pw_pv="0"; _pw_rv="1" ;;
    samsung_slate)
      _pw_nd="/sys/class/power_supply/battery/batt_slate_mode"; _pw_pv="1"; _pw_rv="0" ;;
    night_charging)
      _pw_nd="/sys/class/qcom-battery/night_charging"; _pw_pv="1"; _pw_rv="0"; _pw_is_nc=1 ;;
    input_suspend)
      _pw_nd="/sys/class/qcom-battery/input_suspend"; _pw_pv="1"; _pw_rv="0" ;;
    bat_suspend)
      _pw_nd="/sys/class/power_supply/battery/input_suspend"; _pw_pv="1"; _pw_rv="0" ;;
    pixel_disable)
      _pw_nd="/sys/class/power_supply/battery/charge_disable"; _pw_pv="1"; _pw_rv="0" ;;
    samsung_store)
      _pw_nd="/sys/class/power_supply/battery/store_mode"; _pw_pv="1"; _pw_rv="0" ;;
    mtk_chg_enabled)
      _pw_nd="/sys/class/power_supply/mtk-master-charger/charging_enabled"; _pw_pv="0"; _pw_rv="1" ;;
    charging_enabled)
      _pw_nd="/sys/class/power_supply/battery/charging_enabled"; _pw_pv="0"; _pw_rv="1" ;;
    bat_chg_enabled)
      _pw_nd="/sys/class/power_supply/battery/battery_charging_enabled"; _pw_pv="0"; _pw_rv="1" ;;
    *) return 1 ;;
  esac
  [ -f "$_pw_nd" ] || return 1

  # 若节点当前已处于目标停充态，则直接返回成功但不强行认领所有权（避免覆盖厂商/第三方停充）
  if [ "$(read_str "$_pw_nd")" = "$_pw_pv" ]; then
    return 0
  fi

  case "$1" in
    bypass)
      if [ -s "$CHG_PAUSE_OWNED" ] && grep -Fq "/sys/class/qcom-battery/input_suspend|" "$CHG_PAUSE_OWNED" 2>/dev/null; then
        write_node_idempotent "/sys/class/qcom-battery/input_suspend" "0" && remove_pause_owned "/sys/class/qcom-battery/input_suspend"
      fi
      if [ -f "$NIGHT_CHG_OWNED" ]; then
        write_node_idempotent "/sys/class/qcom-battery/night_charging" "0" && {
          rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
          remove_pause_owned "/sys/class/qcom-battery/night_charging"
        }
      fi ;;
    night_charging)
      if [ -s "$CHG_PAUSE_OWNED" ] && grep -Fq "/sys/class/qcom-battery/input_suspend|" "$CHG_PAUSE_OWNED" 2>/dev/null; then
        write_node_idempotent "/sys/class/qcom-battery/input_suspend" "0" && remove_pause_owned "/sys/class/qcom-battery/input_suspend"
      fi ;;
    input_suspend)
      if [ -f "$NIGHT_CHG_OWNED" ]; then
        write_node_idempotent "/sys/class/qcom-battery/night_charging" "0" && {
          rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
          remove_pause_owned "/sys/class/qcom-battery/night_charging"
        }
      fi ;;
  esac

  write_node_idempotent "$_pw_nd" "$_pw_pv"
  _pw_rc=$?
  if [ "$_pw_rc" -eq 0 ]; then
    if ! record_pause_owned "$_pw_nd" "$_pw_rv"; then
      write_node_idempotent "$_pw_nd" "$_pw_rv" >/dev/null 2>&1
      return 1
    fi
    if [ "$_pw_is_nc" = "1" ]; then
      mkdir -p "${NIGHT_CHG_OWNED%/*}" 2>/dev/null
      : > "$NIGHT_CHG_OWNED" 2>/dev/null
    fi
  fi
  return "$_pw_rc"
}

is_charge_paused_hw() {
  load_custom_nodes
  if [ -n "$CUSTOM_PAUSE_NODE" ] && [ -r "$CUSTOM_PAUSE_NODE" ] && [ "$(read_str "$CUSTOM_PAUSE_NODE")" = "$CUSTOM_PAUSE_VAL" ]; then
    if [ "$CUSTOM_PAUSE_VAL" != "0" ] || [ -s "$CHG_PAUSE_OWNED" ] || [ "$(is_cable_attached)" = "1" ]; then
      echo 1; return
    fi
  fi
  for _cl_n in /sys/class/qcom-battery/bypass_charging_enable /sys/devices/platform/charger/bypass_charger /proc/bypass_charging /sys/class/qcom-battery/night_charging /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend /sys/class/power_supply/battery/batt_slate_mode /sys/class/power_supply/battery/charge_disable /sys/class/power_supply/battery/store_mode; do
    [ -r "$_cl_n" ] && [ "$(read_str "$_cl_n")" = "1" ] && { echo 1; return; }
  done
  if [ -s "$CHG_PAUSE_OWNED" ] || [ "$(is_cable_attached)" = "1" ]; then
    for _cl_n in /sys/class/oplus_chg/battery/mmi_charging_enable /sys/class/power_supply/battery/mmi_charging_enable /sys/class/power_supply/mtk-master-charger/charging_enabled /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
      [ -r "$_cl_n" ] && [ "$(read_str "$_cl_n")" = "0" ] && { echo 1; return; }
    done
  fi
  echo 0
}

is_charge_paused_owned() {
  if [ -s "$CHG_PAUSE_OWNED" ]; then
    echo 1; return
  fi
  if [ -f "$NIGHT_CHG_OWNED" ] && [ -r "/sys/class/qcom-battery/night_charging" ] && [ "$(read_str "/sys/class/qcom-battery/night_charging")" = "1" ]; then
    echo 1; return
  fi
  echo 0
}
is_sysfs_node_writable() {
  _wn="$1"
  [ -f "$_wn" ] && [ -r "$_wn" ] || return 1
  # P2-2: 使用 ls -lLd 解引用后检验拥有者写权限位，拒绝 0444 只读属性被 Root CAP_DAC_OVERRIDE 误判
  case "$(ls -lLd "$_wn" 2>/dev/null)" in
    -?w*|-????w*) ;;
    *) return 1 ;;
  esac
  # 再以当前原值做无损 try-write 回读验证，确保内核确实实现了 .store 回调
  _wcur=$(read_str "$_wn")
  [ -n "$_wcur" ] || return 1
  printf '%s' "$_wcur" > "$_wn" 2>/dev/null || return 1
  [ "$(read_str "$_wn")" = "$_wcur" ]
}

is_none_cache_fresh() {
  _nts="${1:-0}"
  case "$_nts" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_nts" -gt 0 ] || return 1
  _nnow=$(date +%s 2>/dev/null | tr -dc '0-9')
  case "$_nnow" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_nnow" -ge "$_nts" ] && [ $(( _nnow - _nts )) -lt 60 ]
}

probe_slow_charge_node() {
  load_custom_nodes
  _scache="/data/adb/universal_toolbox/.slow_node_cache"
  _sbid=$(read_str /proc/sys/kernel/random/boot_id)
  _scsig="${_sbid}:${CUSTOM_SLOW_NODE}"
  if [ -n "$_sbid" ] && [ -r "$_scache" ]; then
    IFS='|' read -r _cbid _cnode _cts < "$_scache" 2>/dev/null
    if [ "$_cbid" = "$_scsig" ]; then
      if [ "$_cnode" = "NONE" ]; then
        is_none_cache_fresh "$_cts" && { echo ""; return 1; }
      elif is_pause_node_writable "$_cnode"; then
        echo "$_cnode"; return 0
      fi
    fi
  fi
  _found=""; _seen_wcand=0
  if [ -n "$CUSTOM_SLOW_NODE" ] && is_pause_node_writable "$CUSTOM_SLOW_NODE"; then
    _seen_wcand=1
    is_sysfs_node_writable "$CUSTOM_SLOW_NODE" && _found="$CUSTOM_SLOW_NODE"
  fi
  [ -z "$_found" ] && for _cl_n in /sys/class/qcom-battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current /sys/class/qcom-battery/input_current_limit /sys/class/power_supply/usb/input_current_limit /sys/class/power_supply/usb/current_max /sys/class/power_supply/mtk-master-charger/constant_charge_current_max; do
    if is_pause_node_writable "$_cl_n"; then
      _seen_wcand=1
      if is_sysfs_node_writable "$_cl_n"; then _found="$_cl_n"; break; fi
    fi
  done
  if [ -n "$_sbid" ]; then
    if [ -n "$_found" ]; then
      mkdir -p "${_scache%/*}" 2>/dev/null
      printf '%s|%s\n' "$_scsig" "$_found" > "${_scache}.tmp.$$" 2>/dev/null && mv -f "${_scache}.tmp.$$" "$_scache" 2>/dev/null || rm -f "${_scache}.tmp.$$" 2>/dev/null
    elif [ "$_seen_wcand" = "1" ]; then
      _now_ts=$(date +%s 2>/dev/null | tr -dc '0-9'); : "${_now_ts:=0}"
      mkdir -p "${_scache%/*}" 2>/dev/null
      printf '%s|NONE|%s\n' "$_scsig" "$_now_ts" > "${_scache}.tmp.$$" 2>/dev/null && mv -f "${_scache}.tmp.$$" "$_scache" 2>/dev/null || rm -f "${_scache}.tmp.$$" 2>/dev/null
    fi
  fi
  [ -n "$_found" ] && record_slow_boot_max "$_found" "$(read_num "$_found")"
  echo "$_found"
  [ -n "$_found" ]
}

SLOW_MAX_FILE="/data/adb/universal_toolbox/.slow_node_max"

record_slow_boot_max() {
  _rm_nd="$1"; _rm_v="$2"
  [ -n "$_rm_nd" ] && [ "${_rm_v:-0}" -gt 0 ] 2>/dev/null || return 0
  _rm_bid=$(read_str /proc/sys/kernel/random/boot_id)
  [ -n "$_rm_bid" ] || return 0
  _rm_u="uA"
  [ "$_rm_v" -le 25000 ] && _rm_u="mA"
  if [ -r "$SLOW_MAX_FILE" ]; then
    IFS='|' read -r _mb _mn _mv _mu < "$SLOW_MAX_FILE" 2>/dev/null
    case "$_mv" in ''|*[!0-9]*) _mv=0 ;; esac
    if [ "$_mb" = "$_rm_bid" ] && [ "$_mn" = "$_rm_nd" ] && [ "$_mv" -ge "$_rm_v" ]; then
      return 0
    fi
  fi
  [ -d "${SLOW_MAX_FILE%/*}" ] || mkdir -p "${SLOW_MAX_FILE%/*}" 2>/dev/null
  printf '%s|%s|%s|%s\n' "$_rm_bid" "$_rm_nd" "$_rm_v" "$_rm_u" > "${SLOW_MAX_FILE}.tmp.$$" 2>/dev/null && mv -f "${SLOW_MAX_FILE}.tmp.$$" "$SLOW_MAX_FILE" 2>/dev/null || rm -f "${SLOW_MAX_FILE}.tmp.$$" 2>/dev/null
}

read_slow_boot_max() {
  _qm_nd="$1"
  _bm_val=0; _bm_unit=""
  [ -r "$SLOW_MAX_FILE" ] || return 0
  _qm_bid=$(read_str /proc/sys/kernel/random/boot_id)
  [ -n "$_qm_bid" ] || return 0
  IFS='|' read -r _mb _mn _mv _mu < "$SLOW_MAX_FILE" 2>/dev/null
  case "$_mv" in ''|*[!0-9]*) _mv=0 ;; esac
  if [ "$_mb" = "$_qm_bid" ] && [ "$_mn" = "$_qm_nd" ] && [ "$_mv" -gt 0 ]; then
    _bm_val="$_mv"; _bm_unit="$_mu"
  fi
}

apply_slow_charge_ma() {
  _sc_ma="$1"
  _sc_orig="/data/adb/universal_toolbox/.orig_charge_limit"
  if [ "$_sc_ma" -gt 0 ] 2>/dev/null; then
    _sc_node=$(probe_slow_charge_node); [ -n "$_sc_node" ] || return 1
    _sc_cur=$(read_num "$_sc_node")
    record_slow_boot_max "$_sc_node" "$_sc_cur"
    read_slow_boot_max "$_sc_node"
    _saved_u=""
    _ref_v="$_sc_cur"
    [ "$_bm_val" -gt "$_ref_v" ] 2>/dev/null && _ref_v="$_bm_val"
    if [ -f "$_sc_orig" ]; then
      [ -r "$_sc_orig" ] || return 1
      IFS='|' read -r _on _ov _ou < "$_sc_orig" 2>/dev/null
      if [ -n "$_on" ] && [ "$_on" != "$_sc_node" ]; then
        if [ -f "$_on" ] && [ -n "$_ov" ] && ! write_node_idempotent "$_on" "$_ov" >/dev/null 2>&1; then
          return 1
        fi
        rm -f "$_sc_orig" 2>/dev/null
        _on=""; _ov=0; _ou=""
      else
        case "$_ov" in ''|*[!0-9]*) _ov=0 ;; esac
        [ "$_ov" -gt "$_ref_v" ] 2>/dev/null && _ref_v="$_ov"
        _saved_u="$_ou"
      fi
    fi
    # 优先使用实测 >100000 的确定 uA 量级，其次已存单位/开机基线单位，再按量级判定 uA/mA
    if [ "$_ref_v" -gt 100000 ]; then
      _sc_unit="uA"
    elif [ "$_saved_u" = "mA" ]; then
      _sc_unit="mA"
    elif [ "$_saved_u" = "uA" ]; then
      _sc_unit="uA"
    elif [ "$_bm_unit" = "mA" ] || [ "$_bm_unit" = "uA" ]; then
      _sc_unit="$_bm_unit"
    elif [ "$_ref_v" -gt 0 ] && [ "$_ref_v" -le 25000 ]; then
      _sc_unit="mA"
    else
      _sc_unit="uA"
    fi
    [ "$_sc_unit" = "uA" ] && _sc_target=$((_sc_ma * 1000)) || _sc_target="$_sc_ma"
    _created_orig=0
    _save_base="$_sc_cur"
    [ "$_bm_val" -gt "$_save_base" ] 2>/dev/null && _save_base="$_bm_val"
    if [ ! -f "$_sc_orig" ]; then
      [ "${_save_base:-0}" -gt 0 ] 2>/dev/null || return 1
      # 若系统原厂温控当前已限得比目标更严，绝不反向抬高，也不误存临时低压值为出厂基线
      if [ "$_sc_cur" -gt 0 ] && [ "$_sc_target" -ge "$_sc_cur" ]; then
        return 2
      fi
      mkdir -p "${_sc_orig%/*}" 2>/dev/null || return 1
      _sc_tmp="${_sc_orig}.tmp.$$"
      if [ ! -d "$_sc_orig" ] && printf '%s|%s|%s\n' "$_sc_node" "$_save_base" "$_sc_unit" > "$_sc_tmp" 2>/dev/null && [ -s "$_sc_tmp" ] && mv -f "$_sc_tmp" "$_sc_orig" 2>/dev/null && [ -f "$_sc_orig" ] && [ -s "$_sc_orig" ]; then
        _created_orig=1
      else
        rm -f "$_sc_tmp" 2>/dev/null
        return 1
      fi
    else
      if [ "${_ov:-0}" -gt 0 ] && [ "$_sc_target" -gt "$_ov" ]; then
        _sc_target="$_ov"
      fi
    fi
    if write_node_idempotent "$_sc_node" "$_sc_target"; then
      return 0
    else
      if [ "$_created_orig" = "1" ]; then
        _rb_sc="$_sc_cur"; [ "${_rb_sc:-0}" -le 0 ] 2>/dev/null && _rb_sc="$_save_base"
        if [ "$(read_num "$_sc_node")" = "$_sc_cur" ] || write_node_idempotent "$_sc_node" "$_rb_sc"; then
          rm -f "$_sc_orig" 2>/dev/null
        fi
      fi
      return 1
    fi
  elif [ -f "$_sc_orig" ]; then
    [ -r "$_sc_orig" ] || return 1
    _rfail=0
    while IFS='|' read -r _sc_nd _sc_vl _ou; do
      if [ -f "$_sc_nd" ] && [ -n "$_sc_vl" ]; then
        write_node_idempotent "$_sc_nd" "$_sc_vl" || {
          _now_v=$(read_num "$_sc_nd")
          [ "$_now_v" -lt "$_sc_vl" ] 2>/dev/null && _rfail=1
        }
      fi
    done < "$_sc_orig"
    [ "$_rfail" -eq 0 ] && rm -f "$_sc_orig" 2>/dev/null
    return "$_rfail"
  else
    return 0
  fi
}
# Strictly read-only node probes (ZERO writes to sysfs, safe for status/hw_probe without .hw.lock)
probe_slow_charge_node_ro() {
  load_custom_nodes
  _scache="/data/adb/universal_toolbox/.slow_node_cache"
  _sbid=$(read_str /proc/sys/kernel/random/boot_id)
  _scsig="${_sbid}:${CUSTOM_SLOW_NODE}"
  if [ -n "$_sbid" ] && [ -r "$_scache" ]; then
    IFS='|' read -r _cbid _cnode _cts < "$_scache" 2>/dev/null
    if [ "$_cbid" = "$_scsig" ]; then
      if [ "$_cnode" = "NONE" ]; then
        is_none_cache_fresh "$_cts" && { echo ""; return 1; }
      elif is_pause_node_writable "$_cnode"; then
        echo "$_cnode"; return 0
      fi
    fi
  fi
  [ -n "$CUSTOM_SLOW_NODE" ] && is_pause_node_writable "$CUSTOM_SLOW_NODE" && { echo "$CUSTOM_SLOW_NODE"; return 0; }
  for _cl_n in /sys/class/qcom-battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current /sys/class/qcom-battery/input_current_limit /sys/class/power_supply/usb/input_current_limit /sys/class/power_supply/usb/current_max /sys/class/power_supply/mtk-master-charger/constant_charge_current_max; do
    if is_pause_node_writable "$_cl_n"; then echo "$_cl_n"; return 0; fi
  done
  echo ""
  return 1
}

probe_volt_node_ro() {
  load_custom_nodes
  _vcache="/data/adb/universal_toolbox/.volt_node_cache"
  _vbid=$(read_str /proc/sys/kernel/random/boot_id)
  _vcsig="${_vbid}:${CUSTOM_VOLT_NODE}"
  if [ -n "$_vbid" ] && [ -r "$_vcache" ]; then
    IFS='|' read -r _cbid _cnode _cts < "$_vcache" 2>/dev/null
    if [ "$_cbid" = "$_vcsig" ]; then
      if [ "$_cnode" = "NONE" ]; then
        is_none_cache_fresh "$_cts" && { echo ""; return 1; }
      elif is_pause_node_writable "$_cnode"; then
        echo "$_cnode"; return 0
      fi
    fi
  fi
  [ -n "$CUSTOM_VOLT_NODE" ] && is_pause_node_writable "$CUSTOM_VOLT_NODE" && { echo "$CUSTOM_VOLT_NODE"; return 0; }
  for _vn in /sys/class/power_supply/battery/voltage_max /sys/class/power_supply/bms/voltage_max /sys/class/qcom-battery/voltage_max; do
    if is_pause_node_writable "$_vn"; then echo "$_vn"; return 0; fi
  done
  echo ""
  return 1
}

probe_volt_node() {
  load_custom_nodes
  _vcache="/data/adb/universal_toolbox/.volt_node_cache"
  _vbid=$(read_str /proc/sys/kernel/random/boot_id)
  _vcsig="${_vbid}:${CUSTOM_VOLT_NODE}"
  if [ -n "$_vbid" ] && [ -r "$_vcache" ]; then
    IFS='|' read -r _cbid _cnode _cts < "$_vcache" 2>/dev/null
    if [ "$_cbid" = "$_vcsig" ]; then
      if [ "$_cnode" = "NONE" ]; then
        is_none_cache_fresh "$_cts" && { echo ""; return 1; }
      elif is_pause_node_writable "$_cnode"; then
        echo "$_cnode"; return 0
      fi
    fi
  fi
  _vfound=""; _vseen_w=0
  if [ -n "$CUSTOM_VOLT_NODE" ] && is_pause_node_writable "$CUSTOM_VOLT_NODE"; then
    _vseen_w=1
    is_sysfs_node_writable "$CUSTOM_VOLT_NODE" && _vfound="$CUSTOM_VOLT_NODE"
  fi
  [ -z "$_vfound" ] && for _vn in /sys/class/power_supply/battery/voltage_max /sys/class/power_supply/bms/voltage_max /sys/class/qcom-battery/voltage_max; do
    if is_pause_node_writable "$_vn"; then
      _vseen_w=1
      if is_sysfs_node_writable "$_vn"; then _vfound="$_vn"; break; fi
    fi
  done
  if [ -n "$_vbid" ]; then
    if [ -n "$_vfound" ]; then
      mkdir -p "${_vcache%/*}" 2>/dev/null
      printf '%s|%s\n' "$_vcsig" "$_vfound" > "${_vcache}.tmp.$$" 2>/dev/null && mv -f "${_vcache}.tmp.$$" "$_vcache" 2>/dev/null || rm -f "${_vcache}.tmp.$$" 2>/dev/null
    elif [ "$_vseen_w" = "1" ]; then
      _now_ts=$(date +%s 2>/dev/null | tr -dc '0-9'); : "${_now_ts:=0}"
      mkdir -p "${_vcache%/*}" 2>/dev/null
      printf '%s|NONE|%s\n' "$_vcsig" "$_now_ts" > "${_vcache}.tmp.$$" 2>/dev/null && mv -f "${_vcache}.tmp.$$" "$_vcache" 2>/dev/null || rm -f "${_vcache}.tmp.$$" 2>/dev/null
    fi
  fi
  [ -n "$_vfound" ] && { echo "$_vfound"; return 0; }
  echo ""
  return 1
}

apply_charge_volt_mv() {
  _v_mv="${1:-0}"
  _v_orig="/data/adb/universal_toolbox/.orig_volt_limit"
  if [ "$_v_mv" -ge 3900 ] 2>/dev/null && [ "$_v_mv" -le 4450 ] 2>/dev/null; then
    _v_nd=$(probe_volt_node); [ -n "$_v_nd" ] || return 1
    _v_cur=$(read_num "$_v_nd")
    _v_has_orig=0; _v_ov=0; _v_su=""
    if [ -f "$_v_orig" ]; then
      [ -r "$_v_orig" ] || return 1
      IFS='|' read -r _von _vov _vou < "$_v_orig" 2>/dev/null
      if [ -n "$_von" ] && [ "$_von" != "$_v_nd" ]; then
        if [ -f "$_von" ] && [ -n "$_vov" ] && ! write_node_idempotent "$_von" "$_vov" >/dev/null 2>&1; then
          return 1
        fi
        rm -f "$_v_orig" 2>/dev/null
      else
        case "$_vov" in ''|*[!0-9]*) _vov=0 ;; esac
        _v_has_orig=1; _v_ov="$_vov"; _v_su="$_vou"
      fi
    fi
    _v_ref="$_v_cur"; [ "$_v_ov" -gt "$_v_ref" ] 2>/dev/null && _v_ref="$_v_ov"
    _v_u="mV"
    if [ "$_v_ref" -gt 100000 ] 2>/dev/null || [ "$_v_su" = "uV" ]; then _v_u="uV"; fi
    [ "$_v_u" = "uV" ] && _v_tgt=$((_v_mv * 1000)) || _v_tgt="$_v_mv"
    _v_created=0
    if [ "$_v_has_orig" = "0" ]; then
      [ "${_v_cur:-0}" -gt 0 ] 2>/dev/null || return 1
      if [ "$_v_tgt" -ge "$_v_cur" ] 2>/dev/null; then
        return 2
      fi
      mkdir -p "${_v_orig%/*}" 2>/dev/null || return 1
      _v_tmp="${_v_orig}.tmp.$$"
      if [ ! -d "$_v_orig" ] && printf '%s|%s|%s\n' "$_v_nd" "$_v_cur" "$_v_u" > "$_v_tmp" 2>/dev/null && [ -s "$_v_tmp" ] && mv -f "$_v_tmp" "$_v_orig" 2>/dev/null && [ -f "$_v_orig" ] && [ -s "$_v_orig" ]; then
        _v_created=1
      else
        rm -f "$_v_tmp" 2>/dev/null
        return 1
      fi
    elif [ "$_v_ov" -gt 0 ] 2>/dev/null && [ "$_v_tgt" -gt "$_v_ov" ] 2>/dev/null; then
      _v_tgt="$_v_ov"
    fi
    if write_node_idempotent "$_v_nd" "$_v_tgt"; then
      return 0
    else
      if [ "$_v_created" = "1" ]; then
        if [ "$(read_num "$_v_nd")" = "$_v_cur" ] || write_node_idempotent "$_v_nd" "$_v_cur"; then
          rm -f "$_v_orig" 2>/dev/null
        fi
      fi
      return 1
    fi
  elif [ -f "$_v_orig" ]; then
    [ -r "$_v_orig" ] || return 1
    _v_fail=0
    while IFS='|' read -r _v_nd _v_vl _v_ou || [ -n "$_v_nd" ]; do
      if [ -f "$_v_nd" ] && [ -n "$_v_vl" ]; then
        write_node_idempotent "$_v_nd" "$_v_vl" || _v_fail=1
      fi
    done < "$_v_orig"
    [ "$_v_fail" -eq 0 ] && rm -f "$_v_orig" 2>/dev/null
    return "$_v_fail"
  fi
  return 0
}

is_module_active() {
  [ -d "/data/adb/modules/$1" ] && [ ! -f "/data/adb/modules/$1/disable" ] && [ ! -f "/data/adb/modules/$1/remove" ]
}

HW_LOCK_DIR="/data/adb/universal_toolbox/.hw.lock"

# Returns: 0 = acquired, 1 = busy timeout, 2 = filesystem error (e.g. read-only dir)
acquire_hw_lock() {
  _hi=0
  [ -d "${HW_LOCK_DIR%/*}" ] || mkdir -p "${HW_LOCK_DIR%/*}" 2>/dev/null || return 2
  while ! mkdir "$HW_LOCK_DIR" 2>/dev/null; do
    [ -e "$HW_LOCK_DIR" ] || return 2
    _hi=$((_hi + 1))
    if [ "$_hi" -ge 5 ]; then
      _hlp=""
      [ -r "$HW_LOCK_DIR/pid" ] && read -r _hlp _ < "$HW_LOCK_DIR/pid" 2>/dev/null
      case "$_hlp" in ''|*[!0-9]*) _hlp="" ;; esac
      if [ -z "$_hlp" ] || ! kill -0 "$_hlp" 2>/dev/null; then
        rm -rf "$HW_LOCK_DIR" 2>/dev/null
        continue
      fi
    fi
    [ "$_hi" -ge 30 ] && return 1
    sleep 0.1 2>/dev/null || { [ "$_hi" -ge 4 ] && return 1; sleep 1; }
  done
  printf '%s\n' "$$" > "$HW_LOCK_DIR/pid" 2>/dev/null
  return 0
}

release_hw_lock() {
  _hlp=""
  [ -r "$HW_LOCK_DIR/pid" ] && read -r _hlp _ < "$HW_LOCK_DIR/pid" 2>/dev/null
  if [ -z "$_hlp" ] || [ "$_hlp" = "$$" ]; then
    rm -rf "$HW_LOCK_DIR" 2>/dev/null
  fi
}

CONF_LOCK_DIR="/data/adb/universal_toolbox/.conf.lock"

acquire_conf_lock() {
  _ci=0
  [ -d "${CONF_LOCK_DIR%/*}" ] || mkdir -p "${CONF_LOCK_DIR%/*}" 2>/dev/null || return 2
  while ! mkdir "$CONF_LOCK_DIR" 2>/dev/null; do
    [ -e "$CONF_LOCK_DIR" ] || return 2
    _ci=$((_ci + 1))
    if [ "$_ci" -ge 5 ]; then
      _lp=""
      [ -r "$CONF_LOCK_DIR/pid" ] && read -r _lp _ < "$CONF_LOCK_DIR/pid" 2>/dev/null
      case "$_lp" in ''|*[!0-9]*) _lp="" ;; esac
      if [ -z "$_lp" ] || ! kill -0 "$_lp" 2>/dev/null; then
        rm -rf "$CONF_LOCK_DIR" 2>/dev/null
        continue
      fi
    fi
    [ "$_ci" -ge 20 ] && return 1
    sleep 0.1 2>/dev/null || { [ "$_ci" -ge 3 ] && return 1; sleep 1; }
  done
  printf '%s\n' "$$" > "$CONF_LOCK_DIR/pid" 2>/dev/null
  return 0
}

release_conf_lock() {
  _lp=""
  [ -r "$CONF_LOCK_DIR/pid" ] && read -r _lp _ < "$CONF_LOCK_DIR/pid" 2>/dev/null
  if [ -z "$_lp" ] || [ "$_lp" = "$$" ]; then
    rm -rf "$CONF_LOCK_DIR" 2>/dev/null
  fi
}

atomic_set_conf_key() {
  _ac_file="$1"; _ac_key="$2"; _ac_val="$3"
  [ -f "$_ac_file" ] && [ -r "$_ac_file" ] || return 1
  _got_lk=0; _lk_rc=0
  acquire_conf_lock || _lk_rc=$?
  [ "$_lk_rc" -eq 0 ] && _got_lk=1
  [ "$_lk_rc" -eq 1 ] && return 1
  _ac_tmp="${_ac_file}.tmp.$$"
  _ac_found=0; _ac_wfail=0
  : > "$_ac_tmp" 2>/dev/null || _ac_wfail=1
  if [ "$_ac_wfail" -eq 0 ]; then
    while IFS= read -r _ac_line || [ -n "$_ac_line" ]; do
      case "$_ac_line" in
        "${_ac_key}="*)
          printf '%s=%s\n' "$_ac_key" "$_ac_val" >> "$_ac_tmp" 2>/dev/null || _ac_wfail=1
          _ac_found=1 ;;
        *)
          printf '%s\n' "$_ac_line" >> "$_ac_tmp" 2>/dev/null || _ac_wfail=1 ;;
      esac
    done < "$_ac_file"
    if [ "$_ac_found" -eq 0 ]; then
      printf '%s=%s\n' "$_ac_key" "$_ac_val" >> "$_ac_tmp" 2>/dev/null || _ac_wfail=1
    fi
  fi
  _ac_rc=1
  if [ "$_ac_wfail" -eq 0 ] && [ -s "$_ac_tmp" ] && mv -f "$_ac_tmp" "$_ac_file" 2>/dev/null; then
    _ac_rc=0
  else
    rm -f "$_ac_tmp" 2>/dev/null
  fi
  [ "$_got_lk" = "1" ] && release_conf_lock
  return "$_ac_rc"
}

CHARGE_TEST_LOCK="/data/adb/universal_toolbox/.charge_test.lock"

is_charge_test_locked() {
  [ -f "$CHARGE_TEST_LOCK" ] || return 1
  _lpid=$(read_num "$CHARGE_TEST_LOCK")
  if [ "$_lpid" -gt 0 ] && kill -0 "$_lpid" 2>/dev/null && tr '\0' ' ' < "/proc/$_lpid/cmdline" 2>/dev/null | grep -q "toolbox.sh"; then
    return 0
  fi
  rm -f "$CHARGE_TEST_LOCK" 2>/dev/null
  return 1
}

is_in_sleep_window() {
  _sw="${1:-off}"
  case "$_sw" in
    2300_0630) _sh=23; _sm=0; _eh=6; _em=30 ;;
    2230_0700) _sh=22; _sm=30; _eh=7; _em=0 ;;
    0000_0600) _sh=0; _sm=0; _eh=6; _em=0 ;;
    *) echo 0; return 0 ;;
  esac
  _now=$(date +%H%M 2>/dev/null | tr -dc '0-9')
  case "$_now" in [0-9][0-9][0-9][0-9]) ;; *) echo 0; return 0 ;; esac
  _hh="${_now%??}"; _mm="${_now#??}"
  while [ "${_hh#0}" != "$_hh" ] && [ -n "${_hh#0}" ]; do _hh="${_hh#0}"; done
  while [ "${_mm#0}" != "$_mm" ] && [ -n "${_mm#0}" ]; do _mm="${_mm#0}"; done
  _cur_min=$(( (${_hh:-0} * 60) + ${_mm:-0} ))
  _s_min=$(( _sh * 60 + _sm ))
  _e_min=$(( _eh * 60 + _em ))
  if [ "$_s_min" -le "$_e_min" ]; then
    [ "$_cur_min" -ge "$_s_min" ] && [ "$_cur_min" -lt "$_e_min" ] && { echo 1; return 0; }
  else
    if [ "$_cur_min" -ge "$_s_min" ] || [ "$_cur_min" -lt "$_e_min" ]; then
      echo 1; return 0
    fi
  fi
  echo 0
}

SLEEP_SLOW_OWNED="/data/adb/universal_toolbox/.sleep_slow_owned"
STEP_THERM_FILE="/data/adb/universal_toolbox/.step_therm_level"

read_step_therm_level() {
  _sl=""
  [ -r "$STEP_THERM_FILE" ] && read -r _sl _ < "$STEP_THERM_FILE" 2>/dev/null
  case "$_sl" in
    1000|1500|2500) echo "$_sl" ;;
    *) echo 0 ;;
  esac
}

write_step_therm_level() {
  _sv="$1"
  case "$_sv" in
    1000|1500|2500)
      [ "$(read_step_therm_level)" = "$_sv" ] && return 0
      [ -d "${STEP_THERM_FILE%/*}" ] || mkdir -p "${STEP_THERM_FILE%/*}" 2>/dev/null
      printf '%s\n' "$_sv" > "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null && mv -f "${STEP_THERM_FILE}.tmp.$$" "$STEP_THERM_FILE" 2>/dev/null || rm -f "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null ;;
    *)
      [ -e "$STEP_THERM_FILE" ] && rm -f "$STEP_THERM_FILE" 2>/dev/null
      return 0 ;;
  esac
}

resolve_step_thermal_ma() {
  _t="$1"; _prev_l="${2:-0}"
  case "$_t" in ''|*[!0-9-]*) echo 0; return 0 ;; esac
  if [ "$_t" -ge 400 ]; then
    echo 1000
  elif [ "$_t" -ge 390 ]; then
    [ "$_prev_l" = "1000" ] && echo 1000 || echo 1500
  elif [ "$_t" -ge 380 ]; then
    echo 1500
  elif [ "$_t" -ge 370 ]; then
    case "$_prev_l" in 1000|1500) echo 1500 ;; *) echo 2500 ;; esac
  elif [ "$_t" -ge 360 ]; then
    echo 2500
  elif [ "$_t" -ge 350 ]; then
    case "$_prev_l" in 1000|1500|2500) echo 2500 ;; *) echo 0 ;; esac
  else
    echo 0
  fi
}

DAEMON_PID_FILE="/data/adb/universal_toolbox/daemon.pid"

get_daemon_mode() {
  _dp=""
  [ -f "$DAEMON_PID_FILE" ] && _dp=$(cat "$DAEMON_PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null; then
    _cmd=$(tr '\0' ' ' < "/proc/$_dp/cmdline" 2>/dev/null)
    case "$_cmd" in
      *utb_chgd*) echo "native_c"; return 0 ;;
      *universal_toolbox/service.sh*) echo "shell_daemon"; return 0 ;;
    esac
  fi
  echo "offline"
  return 1
}

notify_native_daemon() {
  _dp=""
  [ -f "$DAEMON_PID_FILE" ] && _dp=$(cat "$DAEMON_PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null; then
    if tr '\0' ' ' < "/proc/$_dp/cmdline" 2>/dev/null | grep -q "utb_chgd"; then
      kill -USR1 "$_dp" 2>/dev/null || true
    fi
  fi
}

resolve_step_thermal_ma_target() {
  _t="$1"; _prev_l="${2:-0}"; _tgt="${3:-38}"
  case "$_t" in ''|*[!0-9-]*) echo 0; return 0 ;; esac
  case "$_tgt" in 36|37|38|39) ;; *) _tgt=38 ;; esac
  _hi=$(( (_tgt + 2) * 10 ))
  _mid=$(( _tgt * 10 ))
  _lo=$(( (_tgt - 2) * 10 ))
  if [ "$_t" -ge "$_hi" ]; then
    echo 1000
  elif [ "$_t" -ge $((_hi - 10)) ]; then
    [ "$_prev_l" = "1000" ] && echo 1000 || echo 1500
  elif [ "$_t" -ge "$_mid" ]; then
    echo 1500
  elif [ "$_t" -ge $((_mid - 10)) ]; then
    case "$_prev_l" in 1000|1500) echo 1500 ;; *) echo 2500 ;; esac
  elif [ "$_t" -ge "$_lo" ]; then
    echo 2500
  elif [ "$_t" -ge $((_lo - 10)) ]; then
    case "$_prev_l" in 1000|1500|2500) echo 2500 ;; *) echo 0 ;; esac
  else
    echo 0
  fi
}

ACTIVE_SLOW_FILE="/data/adb/universal_toolbox/.active_slow_ma"

read_active_slow_ma() {
  _as=""
  [ -r "$ACTIVE_SLOW_FILE" ] && read -r _as _ < "$ACTIVE_SLOW_FILE" 2>/dev/null
  case "$_as" in ''|*[!0-9]*) echo 0 ;; *) echo "$_as" ;; esac
}

write_active_slow_ma() {
  _av="${1:-0}"
  case "$_av" in
    ''|0|*[!0-9]*)
      [ -e "$ACTIVE_SLOW_FILE" ] && rm -f "$ACTIVE_SLOW_FILE" 2>/dev/null
      return 0 ;;
    *)
      [ "$(read_active_slow_ma)" = "$_av" ] && return 0
      [ -d "${ACTIVE_SLOW_FILE%/*}" ] || mkdir -p "${ACTIVE_SLOW_FILE%/*}" 2>/dev/null
      printf '%s\n' "$_av" > "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null && mv -f "${ACTIVE_SLOW_FILE}.tmp.$$" "$ACTIVE_SLOW_FILE" 2>/dev/null || rm -f "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null ;;
  esac
}

apply_smart_slow_charge() {
  _manual_ma="${1:-0}"
  _step_en="${2:-0}"
  _win="${3:-off}"
  _cap="${4:-0}"
  _temp="${5:-0}"
  _ov="${6:-0}"
  _tgt_c="${7:-0}"

  if [ "$_ov" = "1" ]; then
    if [ -f "/data/adb/universal_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    write_step_therm_level 0
    write_active_slow_ma 0
    [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    return 0
  fi

  # P42b: 插线低电 ≤ 15% 应急保电红线——自动豁免手动慢充与睡眠慢充（仅电池 ≥ 40℃ 时保留阶梯安全限流）
  _low_exempt=0
  if [ "$_cap" -gt 0 ] && [ "$_cap" -le 15 ] 2>/dev/null; then
    _low_exempt=1
  fi

  _desired_ma=0
  _need_sleep_own=0

  # 1. 手动固定慢充（低电 ≤ 15% 自动豁免）
  if [ "$_low_exempt" = "0" ] && [ "$_manual_ma" -gt 0 ] 2>/dev/null; then
    _desired_ma="$_manual_ma"
  fi

  # 2. P42c: 定时睡眠慢充全程两段式（<80% 1.5A 微温慢充 / ≥80% 1.0A 涓流护芯，起床自动放行；≤15% 豁免）
  if [ "$_low_exempt" = "0" ] && [ "$_win" != "off" ] && [ "$(is_in_sleep_window "$_win")" = "1" ]; then
    [ "$_cap" -ge 80 ] 2>/dev/null && _slp_ma=1000 || _slp_ma=1500
    if [ "$_desired_ma" -eq 0 ] || [ "$_slp_ma" -lt "$_desired_ma" ]; then
      _desired_ma="$_slp_ma"
      [ "$_manual_ma" -le 0 ] 2>/dev/null && _need_sleep_own=1
    fi
  elif [ -f "$SLEEP_SLOW_OWNED" ]; then
    rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
  fi

  # 3. 温控限流（Shell 回退路径按 THERMAL_TARGET_TEMP 动态偏移阶梯，兼容旧 STEP_THERMAL_LIMIT=1 -> 38℃）
  _eff_tgt=0
  if [ "${_tgt_c:-0}" -gt 0 ] 2>/dev/null; then
    _eff_tgt="$_tgt_c"
  elif [ "$_step_en" = "1" ]; then
    _eff_tgt=38
  fi
  if [ "$_eff_tgt" -gt 0 ]; then
    if [ "$_low_exempt" = "1" ] && [ "$_temp" -lt 400 ] 2>/dev/null; then
      write_step_therm_level 0
    else
      _prev_step=$(read_step_therm_level)
      _step_ma=$(resolve_step_thermal_ma_target "$_temp" "$_prev_step" "$_eff_tgt")
      write_step_therm_level "$_step_ma"
      if [ "$_step_ma" -gt 0 ]; then
        if [ "$_desired_ma" -eq 0 ] || [ "$_step_ma" -lt "$_desired_ma" ]; then
          _desired_ma="$_step_ma"
        fi
      fi
    fi
  else
    write_step_therm_level 0
  fi

  if [ "$_desired_ma" -gt 0 ]; then
    apply_slow_charge_ma "$_desired_ma" >/dev/null 2>&1
    _as_rc=$?
    if [ "$_as_rc" -eq 0 ]; then
      if [ "$_need_sleep_own" = "1" ]; then
        if [ ! -f "$SLEEP_SLOW_OWNED" ]; then
          [ -d "${SLEEP_SLOW_OWNED%/*}" ] || mkdir -p "${SLEEP_SLOW_OWNED%/*}" 2>/dev/null
          : > "$SLEEP_SLOW_OWNED" 2>/dev/null
        fi
      elif [ -f "$SLEEP_SLOW_OWNED" ]; then
        rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
      fi
      write_active_slow_ma "$_desired_ma"
      return 0
    elif [ "$_as_rc" -eq 2 ]; then
      [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
      write_active_slow_ma 0
      return 2
    else
      return 1
    fi
  else
    if [ -f "/data/adb/universal_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    write_active_slow_ma 0
  fi
  return 0
}

CHARGE_EVENTS_LOG="/data/adb/universal_toolbox/charge_events.log"

log_charge_event() {
  _ev_tag="$1"; _ev_msg="$2"
  _ev_ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "0000-00-00 00:00:00")
  mkdir -p "${CHARGE_EVENTS_LOG%/*}" 2>/dev/null || return 0
  printf '[%s] %-12s %s\n' "$_ev_ts" "$_ev_tag" "$_ev_msg" >> "$CHARGE_EVENTS_LOG" 2>/dev/null || return 0
  _ev_cnt=$(wc -l < "$CHARGE_EVENTS_LOG" 2>/dev/null | tr -dc '0-9')
  if [ "${_ev_cnt:-0}" -gt 120 ] 2>/dev/null; then
    tail -n 100 "$CHARGE_EVENTS_LOG" > "${CHARGE_EVENTS_LOG}.tmp.$$" 2>/dev/null && mv -f "${CHARGE_EVENTS_LOG}.tmp.$$" "$CHARGE_EVENTS_LOG" 2>/dev/null || rm -f "${CHARGE_EVENTS_LOG}.tmp.$$" 2>/dev/null
  fi
}
