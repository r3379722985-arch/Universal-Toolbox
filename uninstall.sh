#!/system/bin/sh
CONF_DIR="/data/adb/universal_toolbox"
MODDIR="${0%/*}"

is_own_daemon_pid() {
  _tp="$1"
  [ -n "$_tp" ] && [ "$_tp" != "$$" ] && [ -d "/proc/$_tp" ] || return 1
  # 校验进程 UID 与当前卸载进程一致（Root=0）
  _tuid=$(awk '/^Uid:/ {print $2}' "/proc/$_tp/status" 2>/dev/null)
  [ -n "$_tuid" ] && [ "$_tuid" != "$(id -u 2>/dev/null || echo 0)" ] && return 1
  _exe=$(readlink "/proc/$_tp/exe" 2>/dev/null || true)
  case "$_exe" in
    "$MODDIR/bin/utb_chgd"|"$MODDIR/bin/utb_chgd (deleted)"|/data/adb/modules/universal_toolbox/bin/utb_chgd*) return 0 ;;
  esac
  _cmd=$(tr '\0' ' ' < "/proc/$_tp/cmdline" 2>/dev/null || true)
  case " $_cmd " in
    *" $MODDIR/service.sh "*|*" /data/adb/modules/universal_toolbox/service.sh "*|*" $MODDIR/bin/utb_chgd "*|*" /data/adb/modules/universal_toolbox/bin/utb_chgd "*) return 0 ;;
  esac
  return 1
}

_dp=""
[ -f "$CONF_DIR/daemon.pid" ] && _dp=$(cat "$CONF_DIR/daemon.pid" 2>/dev/null | tr -dc '0-9')
_stop_pid_wait() {
  _sp="$1"
  kill "$_sp" 2>/dev/null
  sleep 1
  if kill -0 "$_sp" 2>/dev/null; then
    kill -9 "$_sp" 2>/dev/null
    _w=0
    while kill -0 "$_sp" 2>/dev/null && [ "$_w" -lt 5 ]; do
      sleep 0.1 2>/dev/null || sleep 1
      _w=$((_w + 1))
    done
  fi
}

_clean_stale_locks() {
  for _lk in "$CONF_DIR/.hw.lock" "$CONF_DIR/.conf.lock"; do
    if [ -d "$_lk" ]; then
      _hlp=""
      [ -r "$_lk/pid" ] && read -r _hlp _ < "$_lk/pid" 2>/dev/null
      case "$_hlp" in ''|*[!0-9]*) _hlp="" ;; esac
      if [ -z "$_hlp" ] || ! kill -0 "$_hlp" 2>/dev/null; then
        rm -rf "$_lk" 2>/dev/null
      fi
    fi
  done
}

if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null && is_own_daemon_pid "$_dp"; then
  _stop_pid_wait "$_dp"
fi
for _pdir in /proc/[0-9]*; do
  _pid="${_pdir##*/}"
  if is_own_daemon_pid "$_pid"; then
    _stop_pid_wait "$_pid"
  fi
done

# 清理已终止守护进程遗留的陈旧硬件锁与配置锁，避免 restore_all 等待或失败
_clean_stale_locks

_sys_rc=0
# 1. 立即同步恢复内核 sysfs 控充与限流节点（post-fs-data 阶段 sysfs 已就绪，绝不阻塞）
[ -f "$MODDIR/scripts/charge_lib.sh" ] && . "$MODDIR/scripts/charge_lib.sh"
if command -v apply_slow_charge_ma >/dev/null 2>&1; then
  apply_slow_charge_ma 0 >/dev/null 2>&1 || _sys_rc=1
fi
if command -v apply_charge_volt_mv >/dev/null 2>&1; then
  apply_charge_volt_mv 0 >/dev/null 2>&1 || _sys_rc=1
fi
if command -v resume_all_charging >/dev/null 2>&1; then
  resume_all_charging >/dev/null 2>&1 || _sys_rc=1
fi

# 2. 框架层还原（settings/dumpsys/cmd/pm 依赖 system_server）
# 若还原失败，保留 $CONF_DIR 中的恢复记录与日志以便重试或排查，绝不盲删。
if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
  _ra_rc=0
  if [ -f "$MODDIR/scripts/toolbox.sh" ]; then
    _ra_out=$(sh "$MODDIR/scripts/toolbox.sh" restore_all 2>&1)
    _ra_rc=$?
  else
    _ra_rc="$_sys_rc"
  fi
  if [ "$_ra_rc" -eq 0 ] && [ ! -f "$CONF_DIR/.orig_charge_limit" ] && [ ! -f "$CONF_DIR/.orig_volt_limit" ] && [ ! -f "$CONF_DIR/.chg_paused_owned" ] && [ ! -f "$CONF_DIR/.night_chg_owned" ]; then
    _sys_rc=0
  fi
  if [ "$_ra_rc" -eq 0 ] && [ "$_sys_rc" -eq 0 ]; then
    rm -rf "$CONF_DIR"
  else
    mkdir -p "$CONF_DIR" 2>/dev/null
    {
      echo "[$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)] uninstall restore incomplete (sys_rc=${_sys_rc}, ra_rc=${_ra_rc})"
      [ -n "$_ra_out" ] && printf '%s\n' "$_ra_out"
    } > "$CONF_DIR/uninstall_restore_failed.log" 2>/dev/null
  fi
else
  if [ -f "$MODDIR/scripts/toolbox.sh" ] && [ -f "$MODDIR/scripts/charge_lib.sh" ]; then
    STAGE="$CONF_DIR/.uninstall_stage"
    mkdir -p "$STAGE/scripts" 2>/dev/null
    cp -f "$MODDIR/scripts/toolbox.sh" "$STAGE/scripts/toolbox.sh" 2>/dev/null
    cp -f "$MODDIR/scripts/charge_lib.sh" "$STAGE/scripts/charge_lib.sh" 2>/dev/null
    chmod 0755 "$STAGE/scripts/toolbox.sh" "$STAGE/scripts/charge_lib.sh" 2>/dev/null
    (
      _waited=0
      while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_waited" -lt 180 ]; do
        sleep 2
        _waited=$((_waited + 2))
      done
      # 若用户在等待期间重新刷入了模块，放弃清理，仅移除暂存目录
      if [ -f "/data/adb/modules/universal_toolbox/module.prop" ] && [ ! -f "/data/adb/modules/universal_toolbox/remove" ]; then
        rm -rf "$STAGE" 2>/dev/null
        exit 0
      fi
      _ra_rc=1; _ra_out="boot_completed timeout (${_waited}s)"
      if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
        sleep 5
        _ra_out=$(sh "$STAGE/scripts/toolbox.sh" restore_all 2>&1)
        _ra_rc=$?
      fi
      if [ ! -f "/data/adb/modules/universal_toolbox/module.prop" ] || [ -f "/data/adb/modules/universal_toolbox/remove" ]; then
        if [ "$_ra_rc" -eq 0 ] && [ ! -f "$CONF_DIR/.orig_charge_limit" ] && [ ! -f "$CONF_DIR/.orig_volt_limit" ] && [ ! -f "$CONF_DIR/.chg_paused_owned" ] && [ ! -f "$CONF_DIR/.night_chg_owned" ]; then
          _sys_rc=0
        fi
        if [ "$_ra_rc" -eq 0 ] && [ "$_sys_rc" -eq 0 ]; then
          rm -rf "$CONF_DIR"
        else
          rm -rf "$STAGE" 2>/dev/null
          {
            echo "[$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)] deferred uninstall restore incomplete (sys_rc=${_sys_rc}, ra_rc=${_ra_rc})"
            printf '%s\n' "$_ra_out"
          } > "$CONF_DIR/uninstall_restore_failed.log" 2>/dev/null
        fi
      else
        rm -rf "$STAGE" 2>/dev/null
      fi
    ) </dev/null >/dev/null 2>&1 &
  else
    [ "$_sys_rc" -eq 0 ] && rm -rf "$CONF_DIR"
  fi
fi
