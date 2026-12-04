#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d -t utb_v2_test_XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

assert_has() {
  local haystack="$1" needle="$2" label="${3:-assertion}"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "FAIL [$label]: expected '$needle' in output:" >&2
    printf '%s\n' "$haystack" >&2
    exit 1
  fi
}

echo "=== [1/9] Shell syntax checks (sh / dash / bash) & text-only CRLF/BOM scan ==="
for f in action.sh customize.sh service.sh uninstall.sh scripts/charge_lib.sh scripts/toolbox.sh; do
  sh -n "$ROOT_DIR/$f"
  bash -n "$ROOT_DIR/$f"
  command -v dash >/dev/null 2>&1 && dash -n "$ROOT_DIR/$f"
done
python3 - "$ROOT_DIR" << 'PY'
import sys, os
root = sys.argv[1]
for dirpath, dirnames, fnames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in (".git", "bin")]
    for fn in fnames:
        p = os.path.join(dirpath, fn)
        raw = open(p, "rb").read()
        if b"\x00" in raw:
            continue
        assert not raw.startswith(b"\xef\xbb\xbf"), f"BOM in {p}"
        assert b"\r\n" not in raw, f"CRLF in {p}"
PY
echo "  PASS"

echo "=== [2/9] Strict C11 compile + POSIX toybox-safe zero-popen check + CLI arg safety (P2-9/P2-10) ==="
gcc -O2 -std=c11 -Wall -Wextra -Werror -Wformat-truncation=2 -Wshadow -Wstrict-prototypes -Wformat=2 \
  "$ROOT_DIR/native/utb_chgd.c" -o "$TMP_DIR/utb_chgd"
VER_OUT=$("$TMP_DIR/utb_chgd" --version)
assert_has "$VER_OUT" "utb_chgd 2.0.0" "utb_chgd version"
HELP_OUT=$("$TMP_DIR/utb_chgd" --help)
assert_has "$HELP_OUT" "Usage: utb_chgd" "utb_chgd --help"
# P2-9: Unknown option & missing arg value MUST exit 2 without starting daemon!
BAD_RC=0; "$TMP_DIR/utb_chgd" --unknown-flag >/dev/null 2>&1 || BAD_RC=$?
[ "$BAD_RC" -eq 2 ]
MISS_RC=0; "$TMP_DIR/utb_chgd" --conf-dir >/dev/null 2>&1 || MISS_RC=$?
[ "$MISS_RC" -eq 2 ]
# P2-10: Explicit exit code check (only rc==1 means clean no-match; rc==2 regex error fails!)
POPEN_RC=0
grep -qE '(^|[^A-Za-z0-9_])popen[[:space:]]*\(' "$ROOT_DIR/native/utb_chgd.c" || POPEN_RC=$?
[ "$POPEN_RC" -eq 1 ]
# r2 P2-1: Reject GNU-only octal-range tr (broken on Android toybox 0.8.13)
TR_OCT_RC=0
grep -q '\\000-\\037' "$ROOT_DIR/scripts/toolbox.sh" "$ROOT_DIR/scripts/charge_lib.sh" || TR_OCT_RC=$?
[ "$TR_OCT_RC" -eq 1 ]
echo "  PASS"

echo "=== [3/9] Static HTML <-> JS <-> toolbox.sh <-> module.prop <-> update.json integrity ==="
python3 - "$ROOT_DIR" << 'PY'
import sys, os, re, json
root = sys.argv[1]
mp = dict(l.split("=", 1) for l in open(os.path.join(root, "module.prop")).read().strip().splitlines())
uj = json.loads(open(os.path.join(root, "update.json")).read())
assert mp["version"] == uj["version"] == "v2.0.0"
assert int(mp["versionCode"]) == uj["versionCode"] == 200

html = open(os.path.join(root, "webroot/index.html")).read()
js = re.search(r"<script>(.*)</script>", html, re.S).group(1)
defined_fns = set(re.findall(r"(?:async\s+)?function\s+([A-Za-z0-9_]+)\s*\(", js))
called_handlers = set(re.findall(r'on(?:click|change|input|toggle)="[^"]*?\b([A-Za-z_][A-Za-z0-9_]*)\s*\(', html)) - {"if", "return", "this", "event"}
assert not (called_handlers - defined_fns), f"Missing JS handlers: {called_handlers - defined_fns}"
dom_ids = set(re.findall(r'id="([^"]+)"', html))
js_ids = set(re.findall(r'getElementById\("([^"]+)"\)', js))
assert not (js_ids - dom_ids), f"Missing DOM IDs: {js_ids - dom_ids}"

tb = open(os.path.join(root, "scripts/toolbox.sh")).read()
case_sec = tb[tb.index('case "$ACTION" in'):]
tb_cmds = set()
for line in case_sec.splitlines():
    m = re.match(r"^\s{2}([a-zA-Z0-9_|]+)\)", line)
    if m:
        for c in m.group(1).split("|"):
            tb_cmds.add(c)
js_cmds = set(re.findall(r'(?:safeExec|runToolbox|runAction)\(\s*["\'`]([a-zA-Z0-9_]+)', js)) - {"fast_status"}
assert not (js_cmds - tb_cmds), f"Missing toolbox cmds: {js_cmds - tb_cmds}"
PY
echo "  PASS"

run_c_daemon_suite() {
  local BIN="$1"
  local TAG="$2"
  local BASE="$TMP_DIR/c_suite_${TAG}"
  local CONF_C="$BASE/conf_c"
  local SYS_C="$BASE/sys_c"
  local PROC_C="$BASE/proc_c"
  local CPUSET_C="$BASE/cpuset_c"
  mkdir -p "$CONF_C" "$SYS_C/class/qcom-battery" "$SYS_C/class/power_supply/battery" \
           "$SYS_C/class/power_supply/usb" "$SYS_C/class/backlight/panel0" \
           "$SYS_C/devices/platform/charger" "$PROC_C/4242" "$CPUSET_C/top-app"

  echo 0 > "$SYS_C/class/qcom-battery/input_suspend"
  echo 1 > "$SYS_C/class/power_supply/battery/batt_slate_mode"
  echo 0 > "$SYS_C/devices/platform/charger/bypass_charger"
  echo 0 > "$PROC_C/bypass_charging"
  echo 5000000 > "$SYS_C/class/power_supply/battery/constant_charge_current_max"
  echo 0 > "$SYS_C/class/power_supply/battery/voltage_max"
  echo 50 > "$SYS_C/class/power_supply/battery/capacity"
  echo 395 > "$SYS_C/class/power_supply/battery/temp"
  echo -2500000 > "$SYS_C/class/power_supply/battery/current_now"
  echo 4200000 > "$SYS_C/class/power_supply/battery/voltage_now"
  echo Charging > "$SYS_C/class/power_supply/battery/status"
  echo 1 > "$SYS_C/class/power_supply/usb/present"
  echo 1 > "$SYS_C/class/power_supply/usb/online"
  echo "Unknown [PD_PPS]" > "$SYS_C/class/power_supply/usb/usb_type"
  echo 120 > "$SYS_C/class/backlight/panel0/brightness"

  # P2-8: Put 80 packages in game_pkgs.list with target at line 75 (exceeds old 64 limit!)
  : > "$CONF_C/game_pkgs.list"
  for n in $(seq 1 74); do echo "com.dummy.game${n}" >> "$CONF_C/game_pkgs.list"; done
  echo "com.miHoYo.Yuanshen" >> "$CONF_C/game_pkgs.list"
  for n in $(seq 76 80); do echo "com.dummy.game${n}" >> "$CONF_C/game_pkgs.list"; done
  echo "4242" > "$CPUSET_C/top-app/cgroup.procs"
  printf 'com.miHoYo.Yuanshen\0' > "$PROC_C/4242/cmdline"

  cat << 'EOF' > "$CONF_C/config.conf"
CHARGE_LIMIT=80
CHARGE_RESUME_DELTA=5
CHARGE_VOLT_MV=4100
CHARGE_BACKEND=auto
THERMAL_GUARD=0
THERMAL_BYPASS_TEMP=0
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=0
SLOW_CHARGE_MA=1500
OVERRIDE_FULL=0
LOW_BAT_GUARD=0
REFRESH_MODE=keep
STEP_THERMAL_LIMIT=0
THERMAL_TARGET_TEMP=38
SLEEP_CHARGE_WIN=off
EOF

  # P1-2: voltage_max==0 -> MUST refuse write and leave voltage_max=0 with no .orig_volt_limit!
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "0" ]
  [ ! -e "$CONF_C/.orig_volt_limit" ]

  # Reset slow_charge before P1-1 read-only conf dir test
  rm -f "$CONF_C/.orig_charge_limit" "$CONF_C/.slow_node_cache" "$CONF_C/.slow_node_max"
  echo 5000000 > "$SYS_C/class/power_supply/battery/constant_charge_current_max"
  echo 4450000 > "$SYS_C/class/power_supply/battery/voltage_max"

  # P1-1: Make conf_dir read-only (0555) when running as non-root, OR verify via unwritable snapshot path
  if [ "$(id -u)" != "0" ]; then
    chmod 0555 "$CONF_C"
    "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
    chmod 0755 "$CONF_C"
    [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" = "5000000" ]
    [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4450000" ]
  else
    # Even as root (CAP_DAC_OVERRIDE), pre-create .orig_* as directories so rename/open fails -> MUST NOT mutate nodes!
    mkdir -p "$CONF_C/.orig_charge_limit" "$CONF_C/.orig_volt_limit"
    "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
    rmdir "$CONF_C/.orig_charge_limit" "$CONF_C/.orig_volt_limit"
    [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" = "5000000" ]
    [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4450000" ]
  fi

  # 1) Voltage lower-only clamp check: factory voltage_max=4100000, config asks 4200 -> MUST NOT raise!
  echo 4100000 > "$SYS_C/class/power_supply/battery/voltage_max"
  sed -i 's/^SLOW_CHARGE_MA=1500/SLOW_CHARGE_MA=0/; s/^CHARGE_VOLT_MV=4100/CHARGE_VOLT_MV=4200/' "$CONF_C/config.conf"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4100000" ]
  [ ! -e "$CONF_C/.orig_volt_limit" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" -lt 5000000 ]

  # Raise factory voltage_max to 4450000 and set 4150mV -> MUST lower to 4150000 & keep PI active
  echo 4450000 > "$SYS_C/class/power_supply/battery/voltage_max"
  sed -i 's/^CHARGE_VOLT_MV=4200/CHARGE_VOLT_MV=4150/' "$CONF_C/config.conf"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4150000" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" -lt 5000000 ]

  local FS_JSON
  FS_JSON=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["bat_level"]==50 and d["real_type"]=="PD_PPS" and d["pi_state"]=="active"' "$FS_JSON"

  # 2) Charge limit pause & external ownership adoption resume (preserving OEM batt_slate_mode=1)
  echo 85 > "$SYS_C/class/power_supply/battery/capacity"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/qcom-battery/input_suspend")" = "1" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/batt_slate_mode")" = "1" ]

  echo 74 > "$SYS_C/class/power_supply/battery/capacity"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/qcom-battery/input_suspend")" = "0" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/batt_slate_mode")" = "1" ]

  # 3) Zero-fork cpuset/top-app game detection with 80-item list (P2-8)!
  echo 50 > "$SYS_C/class/power_supply/battery/capacity"
  sed -i 's/^GAME_BYPASS=0/GAME_BYPASS=1/' "$CONF_C/config.conf"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/devices/platform/charger/bypass_charger")" = "1" ]
  printf 'com.android.launcher3\0' > "$PROC_C/4242/cmdline"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/devices/platform/charger/bypass_charger")" = "0" ]

  # 4) Live Daemon: AF_UNIX UDS + P2-3 change-only disk mirror + P3-4 --ping readiness poll + OEM fight + inotify
  sed -i 's/^GAME_BYPASS=1/GAME_BYPASS=0/; s/^CHARGE_BACKEND=auto/CHARGE_BACKEND=proc_bypass/' "$CONF_C/config.conf"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" &
  local DPID=$!
  local UDS_UP=0
  for _ in $(seq 1 30); do
    if "$BIN" --conf-dir "$CONF_C" --ping >/dev/null 2>&1; then
      UDS_UP=1; break
    fi
    sleep 0.1
  done
  [ "$UDS_UP" = "1" ]
  kill -0 "$DPID"

  # P2-3: Disk mirror files MUST exist with accurate active PI state even when UDS is active!
  [ -s "$CONF_C/.daemon_state" ]
  [ -s "$CONF_C/.active_slow_ma" ]
  grep -q "^active|" "$CONF_C/.daemon_state"

  local UDS_FS UDS_KV
  UDS_FS=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  UDS_KV=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --state-kv)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); kv=sys.argv[2].split("|"); assert d["pi_state"]=="active" and d["active_slow_ma"]>0 and int(kv[0])==d["active_slow_ma"] and kv[1]=="active"' "$UDS_FS" "$UDS_KV"

  # r2 P2-2: Unplug (2x) -> .active_slow_ma deleted -> replug -> .active_slow_ma MUST be recreated!
  echo 0 > "$SYS_C/class/power_supply/usb/present"
  echo 0 > "$SYS_C/class/power_supply/usb/online"
  echo Discharging > "$SYS_C/class/power_supply/battery/status"
  kill -USR1 "$DPID"; sleep 0.15
  kill -USR1 "$DPID"; sleep 0.15
  [ ! -e "$CONF_C/.active_slow_ma" ]
  echo 1 > "$SYS_C/class/power_supply/usb/present"
  echo 1 > "$SYS_C/class/power_supply/usb/online"
  echo Charging > "$SYS_C/class/power_supply/battery/status"
  kill -USR1 "$DPID"; sleep 0.2
  [ -s "$CONF_C/.active_slow_ma" ]
  [ "$(cat "$CONF_C/.active_slow_ma")" -gt 0 ]

  # Trigger proc_bypass pause at cap=85 and simulate OEM fighting proc_bypass 3 times!
  echo 85 > "$SYS_C/class/power_supply/battery/capacity"
  kill -USR1 "$DPID"
  sleep 0.2
  [ "$(cat "$PROC_C/bypass_charging")" = "1" ]
  for _ in 1 2 3; do
    echo 0 > "$PROC_C/bypass_charging"
    kill -USR1 "$DPID"
    sleep 0.15
  done
  grep -q "OEM_FIGHT" "$CONF_C/charge_events.log"
  local FS_FIGHT
  FS_FIGHT=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["override_warn"]==1' "$FS_FIGHT"
  # r3 P2: Early return on OVERRIDE_FULL=1 MUST sync cleared override_warn=0 to .daemon_state!
  sed -i 's/^OVERRIDE_FULL=0/OVERRIDE_FULL=1/' "$CONF_C/config.conf"
  kill -USR1 "$DPID"; sleep 0.2
  grep -q '|0$' "$CONF_C/.daemon_state"
  sed -i 's/^OVERRIDE_FULL=1/OVERRIDE_FULL=0/' "$CONF_C/config.conf"
  kill -USR1 "$DPID"; sleep 0.2

  # Hot-reload reset via inotify -> cleanly restores proc_bypass, voltage_max, slow_charge, keeps OEM slate=1
  sed -i 's/^CHARGE_LIMIT=80/CHARGE_LIMIT=0/; s/^CHARGE_VOLT_MV=4150/CHARGE_VOLT_MV=0/; s/^THERMAL_TARGET_TEMP=38/THERMAL_TARGET_TEMP=0/' "$CONF_C/config.conf"
  for _ in $(seq 1 25); do
    if [ "$(cat "$PROC_C/bypass_charging")" = "0" ] && \
       [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4450000" ] && \
       [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" = "5000000" ]; then
      break
    fi
    sleep 0.1
  done
  [ "$(cat "$PROC_C/bypass_charging")" = "0" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/batt_slate_mode")" = "1" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4450000" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" = "5000000" ]
  kill -TERM "$DPID"
  wait "$DPID"

  # 5) P2-4: Unplug detection immunity against residual 5V voltage_now & stale PD_PPS real_type!
  echo 0 > "$SYS_C/class/power_supply/usb/present"
  echo 0 > "$SYS_C/class/power_supply/usb/online"
  echo Discharging > "$SYS_C/class/power_supply/battery/status"
  echo 5000000 > "$SYS_C/class/power_supply/usb/voltage_now"
  echo "PD_PPS" > "$SYS_C/class/qcom-battery/real_type"
  echo "Unknown [PD_PPS]" > "$SYS_C/class/power_supply/usb/usb_type"
  local FS_UNPLUG
  FS_UNPLUG=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["cable_attached"]==0' "$FS_UNPLUG"

  # 6) Cold-start orphan pause cleanup EVEN WITH residual 5V + stale PD_PPS & NO typec_mode (usb/present=0 wins!)
  echo 1 > "$SYS_C/class/qcom-battery/input_suspend"
  printf '%s|0\n' "$SYS_C/class/qcom-battery/input_suspend" > "$CONF_C/.chg_paused_owned"
  rm -f "$SYS_C/class/qcom-battery/typec_mode"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --once
  [ "$(cat "$SYS_C/class/qcom-battery/input_suspend")" = "0" ]
  [ ! -e "$CONF_C/.chg_paused_owned" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/batt_slate_mode")" = "1" ]

  # 7) r4 P2: Cold-boot .low_bat_refresh_owned=120 MUST restore "120" (not "auto"!) on plug-in
  local MOCK_TB="$BASE/mock_tb.sh"
  local REF_LOG="$BASE/ref_called.log"
  cat << EOF > "$MOCK_TB"
#!/bin/sh
echo "\$@" >> "$REF_LOG"
exit 0
EOF
  chmod 0755 "$MOCK_TB"
  echo "120" > "$CONF_C/.low_bat_refresh_owned"
  echo 1 > "$SYS_C/class/power_supply/usb/present"
  echo 1 > "$SYS_C/class/power_supply/usb/online"
  echo Charging > "$SYS_C/class/power_supply/battery/status"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --toolbox "$MOCK_TB" --once
  [ ! -e "$CONF_C/.low_bat_refresh_owned" ]
  grep -q "_apply_refresh_raw 120" "$REF_LOG"

  # 8) r7 P2: 100W/120W fast charging in mA (7000mA / 14000mA with uV voltage_now & uAh charge_full) MUST stay curr_is_ua==0!
  echo 5000000 > "$SYS_C/class/power_supply/battery/charge_full"
  echo 4200000 > "$SYS_C/class/power_supply/battery/voltage_now"
  echo 85 > "$SYS_C/class/power_supply/battery/capacity"
  echo Charging > "$SYS_C/class/power_supply/battery/status"
  echo 7000 > "$SYS_C/class/power_supply/battery/current_now"
  FS_7A=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["curr_is_ua"]==0 and d["bat_curr"]==7000' "$FS_7A"
  echo 14000 > "$SYS_C/class/power_supply/battery/current_now"
  FS_14A=$("$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --fast-status)
  python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["curr_is_ua"]==0 and d["bat_curr"]==14000' "$FS_14A"

  # 9) r7 P3: 0444 -> chmod 0664 MUST NOT get permanently poisoned by NONE cache!
  rm -f "$CONF_C/.slow_node_cache" "$CONF_C/.volt_node_cache" "$CONF_C/.orig_charge_limit" "$CONF_C/.orig_volt_limit"
  chmod 0444 "$SYS_C/class/power_supply/battery/constant_charge_current_max" "$SYS_C/class/power_supply/battery/voltage_max"
  sed -i 's/^SLOW_CHARGE_MA=0/SLOW_CHARGE_MA=1500/; s/^CHARGE_VOLT_MV=0/CHARGE_VOLT_MV=4100/' "$CONF_C/config.conf"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ ! -e "$CONF_C/.slow_node_cache" ]
  [ ! -e "$CONF_C/.volt_node_cache" ]
  chmod 0664 "$SYS_C/class/power_supply/battery/constant_charge_current_max" "$SYS_C/class/power_supply/battery/voltage_max"
  "$BIN" --conf-dir "$CONF_C" --sysfs-root "$SYS_C" --proc-root "$PROC_C" --cpuset-root "$CPUSET_C" --once
  [ "$(cat "$SYS_C/class/power_supply/battery/constant_charge_current_max")" = "1500000" ]
  [ "$(cat "$SYS_C/class/power_supply/battery/voltage_max")" = "4100000" ]
}

echo "=== [4/9] Native C daemon: P1-1/P1-2/P2-3/P2-4/P2-8/P3-4 + UDS + cpuset + PI + OEM fight + inotify ==="
run_c_daemon_suite "$TMP_DIR/utb_chgd" "opt"
echo "  PASS"

echo "=== [5/9] Shell fast_status graceful fallback when bin/utb_chgd fails (ABI mismatch simulation) ==="
MOD_FB="$TMP_DIR/mod_fb"
CONF_FB="$TMP_DIR/conf_fb"
mkdir -p "$MOD_FB/bin" "$MOD_FB/scripts" "$CONF_FB"
printf '#!/bin/sh\nexit 126\n' > "$MOD_FB/bin/utb_chgd"
chmod 0755 "$MOD_FB/bin/utb_chgd"
sed "s|/data/adb/universal_toolbox|$CONF_FB|g" "$ROOT_DIR/scripts/toolbox.sh" > "$MOD_FB/scripts/toolbox.sh"
chmod 0755 "$MOD_FB/scripts/toolbox.sh"
FB_OUT=$(sh "$MOD_FB/scripts/toolbox.sh" fast_status)
python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert "bat_level" in d and "pi_state" in d' "$FB_OUT"
echo "  PASS"

echo "=== [6/9] Shell fallback + P1-1/P1-2/P2-4/P2-7/P3-1/P3-2 + all v2.0 features ==="
MOD_T="$TMP_DIR/mod_t"
CONF_T="$TMP_DIR/conf_t"
SYS_T="$TMP_DIR/sys_t"
PROC_T="$TMP_DIR/proc_t"
BIN_T="$TMP_DIR/bin_t"
mkdir -p "$MOD_T/scripts" "$CONF_T" "$SYS_T/class/qcom-battery" "$SYS_T/class/power_supply/battery" "$SYS_T/class/power_supply/usb" "$SYS_T/class/thermal/cooling_device0" "$SYS_T/class/wakeup/wakeup0" "$SYS_T/devices/platform/charger" "$PROC_T" "$BIN_T"
for f in action.sh customize.sh service.sh uninstall.sh scripts/charge_lib.sh scripts/toolbox.sh; do
  sed "s|/data/adb/universal_toolbox|$CONF_T|g; s|/sys/class/|$SYS_T/class/|g; s|/sys/devices/platform/charger/|$SYS_T/devices/platform/charger/|g; s|/proc/bypass_charging|$PROC_T/bypass_charging|g" "$ROOT_DIR/$f" > "$MOD_T/$f"
  chmod 0755 "$MOD_T/$f"
done

cat << 'EOF' > "$BIN_T/getprop"
#!/bin/sh
case "$1" in sys.boot_completed) echo 1;; ro.product.model) printf 'Test20\tTab\007End';; ro.product.device) echo t20;; ro.build.version.release) echo 16;; esac
EOF
cat << 'EOF' > "$BIN_T/settings"
#!/bin/sh
[ "$1" = "get" ] && echo "1"
exit 0
EOF
cat << 'EOF' > "$BIN_T/dumpsys"
#!/bin/sh
case "$1" in display) echo "mScreenState=ON";; esac
EOF
cat << 'EOF' > "$BIN_T/pm"
#!/bin/sh
case "$1" in path) echo "package:/app.apk";; list) echo "package:com.tencent.mm";; esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$BIN_T/cmd"
printf '#!/bin/sh\nexit 0\n' > "$BIN_T/am"
printf '#!/bin/sh\nexit 0\n' > "$BIN_T/setprop"
printf '#!/bin/sh\nexit 0\n' > "$BIN_T/ui_print"
printf '#!/bin/sh\nexit 0\n' > "$BIN_T/set_perm_recursive"
chmod 0755 "$BIN_T"/*

echo 0 > "$SYS_T/class/qcom-battery/input_suspend"
echo 1 > "$SYS_T/class/power_supply/battery/batt_slate_mode"
echo 0 > "$SYS_T/devices/platform/charger/bypass_charger"
echo 0 > "$PROC_T/bypass_charging"
echo 5000000 > "$SYS_T/class/power_supply/battery/constant_charge_current_max"
echo 4450000 > "$SYS_T/class/power_supply/battery/voltage_max"
echo 85 > "$SYS_T/class/power_supply/battery/capacity"
echo 340 > "$SYS_T/class/power_supply/battery/temp"
echo -2000000 > "$SYS_T/class/power_supply/battery/current_now"
echo 4250000 > "$SYS_T/class/power_supply/battery/voltage_now"
echo Charging > "$SYS_T/class/power_supply/battery/status"
echo 1 > "$SYS_T/class/power_supply/usb/present"
echo 1 > "$SYS_T/class/power_supply/usb/online"
echo cpu-cluster0 > "$SYS_T/class/thermal/cooling_device0/type"
echo 2 > "$SYS_T/class/thermal/cooling_device0/cur_state"
echo 10 > "$SYS_T/class/thermal/cooling_device0/max_state"
mkdir -p "$SYS_T/class/wakeup/wakeup1"
echo "wlan_rx_wake" > "$SYS_T/class/wakeup/wakeup0/name"
echo 1000 > "$SYS_T/class/wakeup/wakeup0/active_time_ms"
echo 5 > "$SYS_T/class/wakeup/wakeup0/event_count"
echo "wlan_rx_wake" > "$SYS_T/class/wakeup/wakeup1/name"
echo 500 > "$SYS_T/class/wakeup/wakeup1/active_time_ms"
echo 3 > "$SYS_T/class/wakeup/wakeup1/event_count"

PATH="$BIN_T:$PATH" MODPATH="$MOD_T" sh "$MOD_T/customize.sh" >/dev/null
# r2 P2-3: Read-only status MUST NOT write to sysfs nodes or create try-write caches!
rm -f "$CONF_T/.slow_node_cache" "$CONF_T/.volt_node_cache"
# P3-2 / r2 P2-1: model contains TAB + BEL control chars -> status JSON MUST parse cleanly on toybox!
ST_JSON=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" status)
[ ! -e "$CONF_T/.slow_node_cache" ]
[ ! -e "$CONF_T/.volt_node_cache" ]
FS2_JSON=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" fast_status)
python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["volt_supported"]==1 and d["charge_resume_delta"]==3 and "mtk_bypass" in d["charge_backends"] and "proc_bypass" in d["charge_backends"] and d["root_mgr"]; json.loads(sys.argv[2])' "$ST_JSON" "$FS2_JSON"

# P1-2 Shell: voltage_max=0 MUST fail and NOT write 4100!
echo 0 > "$SYS_T/class/power_supply/battery/voltage_max"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_volt 4100 >/dev/null 2>&1; then
  echo "FAIL: Shell set_charge_volt succeeded on voltage_max=0!" >&2; exit 1
fi
[ "$(cat "$SYS_T/class/power_supply/battery/voltage_max")" = "0" ]
echo 4450000 > "$SYS_T/class/power_supply/battery/voltage_max"

# P2-7: Path traversal `..` MUST be rejected!
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" save_custom_nodes "/sys/../../etc/passwd|1|0|0||" >/dev/null 2>&1; then
  echo "FAIL: save_custom_nodes allowed .. traversal!" >&2; exit 1
fi

OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_resume_delta 5); assert_has "$OUT" "OK:" "set_resume_delta"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_volt 4100); assert_has "$OUT" "OK:" "set_charge_volt 4100"
[ "$(cat "$SYS_T/class/power_supply/battery/voltage_max")" = "4100000" ]
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_volt 0); assert_has "$OUT" "OK:" "set_charge_volt 0"
[ "$(cat "$SYS_T/class/power_supply/battery/voltage_max")" = "4450000" ]
# Shell voltage lower-only clamp check
echo 4080000 > "$SYS_T/class/power_supply/battery/voltage_max"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_volt 4200); assert_has "$OUT" "OK:" "set_charge_volt yield"
[ "$(cat "$SYS_T/class/power_supply/battery/voltage_max")" = "4080000" ]
PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_volt 0 >/dev/null
echo 4450000 > "$SYS_T/class/power_supply/battery/voltage_max"

# P2-4 Shell: residual voltage_now + stale real_type with present=0/online=0/Discharging -> cable_attached==0!
echo 0 > "$SYS_T/class/power_supply/usb/present"
echo 0 > "$SYS_T/class/power_supply/usb/online"
echo Discharging > "$SYS_T/class/power_supply/battery/status"
echo 5000000 > "$SYS_T/class/power_supply/usb/voltage_now"
echo "PD_PPS" > "$SYS_T/class/qcom-battery/real_type"
FS_UNP=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" fast_status)
python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["cable_attached"]==0' "$FS_UNP"
echo 1 > "$SYS_T/class/power_supply/usb/present"
echo 1 > "$SYS_T/class/power_supply/usb/online"
echo Charging > "$SYS_T/class/power_supply/battery/status"

OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" sys_diag); assert_has "$OUT" "cpu-cluster0: 档位 2 / 10" "sys_diag"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" storage_health); assert_has "$OUT" "/data 分区空间" "storage_health"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" wakeup_snap); assert_has "$OUT" "已记录" "wakeup_snap"
echo 2500 > "$SYS_T/class/wakeup/wakeup0/active_time_ms"
echo 12 > "$SYS_T/class/wakeup/wakeup0/event_count"
echo 900 > "$SYS_T/class/wakeup/wakeup1/active_time_ms"
echo 6 > "$SYS_T/class/wakeup/wakeup1/event_count"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" wakeup_diff)
assert_has "$OUT" "wlan_rx_wake" "wakeup_diff"
assert_has "$OUT" "+1900 ms" "wakeup_diff aggregated ms"
assert_has "$OUT" "(+10 次)" "wakeup_diff aggregated cnt"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" scan_charge_nodes)
assert_has "$OUT" "voltage_max" "scan_charge_nodes volt"
assert_has "$OUT" "bypass_charger" "scan_charge_nodes mtk_bypass"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" charge_events); assert_has "$OUT" "最近控充状态事件日志" "charge_events"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" save_custom_nodes "/proc/my_bypass|1|0|1||"); assert_has "$OUT" "OK:" "save_custom_nodes /proc"
CN_JSON=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" get_custom_nodes)
python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["pause_node"]=="/proc/my_bypass" and d["pause_is_bypass"]==1' "$CN_JSON"

# r4 P1: restore_cfg with an older backup missing CHARGE_VOLT_MV MUST reset CHARGE_VOLT_MV=0 (not leak current 4100!) & strip injected lines
printf 'CHARGE_LIMIT=80\n$(touch /tmp/utb_pwn_test)\n' > "$CONF_T/config.backup.conf"
sed -i 's/^CHARGE_VOLT_MV=.*/CHARGE_VOLT_MV=4100/' "$CONF_T/config.conf"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" restore_cfg); assert_has "$OUT" "已通过白名单校验" "restore_cfg sanitized"
[ ! -e /tmp/utb_pwn_test ]
grep -q '^CHARGE_LIMIT=80$' "$CONF_T/config.conf"
grep -q '^CHARGE_VOLT_MV=0$' "$CONF_T/config.conf"
rm -f "$CONF_T/config.backup.conf"
PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_limit 0 >/dev/null

# r5 P2: save_conf failure (busy .conf.lock OR read-only conf dir) MUST NOT print OK or return 0!
mkdir -p "$CONF_T/.conf.lock"
echo "$$" > "$CONF_T/.conf.lock/pid"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_resume_delta 10 >/dev/null 2>&1; then
  rm -rf "$CONF_T/.conf.lock"
  echo "FAIL: set_resume_delta succeeded while .conf.lock was busy!" >&2; exit 1
fi
rm -rf "$CONF_T/.conf.lock"
grep -q '^CHARGE_RESUME_DELTA=3$' "$CONF_T/config.conf"
if [ "$(id -u)" != "0" ]; then
  chmod 0555 "$CONF_T"
  if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_resume_delta 5 >/dev/null 2>&1; then
    chmod 0755 "$CONF_T"
    echo "FAIL: set_resume_delta succeeded on 0555 conf dir!" >&2; exit 1
  fi
  chmod 0755 "$CONF_T"
  grep -q '^CHARGE_RESUME_DELTA=3$' "$CONF_T/config.conf"
fi

# r7 P2: 7000mA / 14000mA fast charging with uV voltage_now & uAh charge_full MUST report curr_is_ua==0; >25000 reports 1!
echo 5000000 > "$SYS_T/class/power_supply/battery/charge_full"
echo 4200000 > "$SYS_T/class/power_supply/battery/voltage_now"
echo 85 > "$SYS_T/class/power_supply/battery/capacity"
echo Charging > "$SYS_T/class/power_supply/battery/status"
echo 7000 > "$SYS_T/class/power_supply/battery/current_now"
FS_7A_SH=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" fast_status)
ST_7A_SH=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" status)
python3 -c 'import sys, json; assert json.loads(sys.argv[1])["curr_is_ua"]==0 and json.loads(sys.argv[2])["curr_is_ua"]==0' "$FS_7A_SH" "$ST_7A_SH"
echo -2000000 > "$SYS_T/class/power_supply/battery/current_now"
FS_UA_SH=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" fast_status)
python3 -c 'import sys, json; assert json.loads(sys.argv[1])["curr_is_ua"]==1' "$FS_UA_SH"

# r7 P3: 0444 -> chmod 0664 Shell probe MUST NOT poison cache with NONE, and expired NONE|<old_ts> MUST recover!
rm -f "$CONF_T/.slow_node_cache" "$CONF_T/.volt_node_cache"
chmod 0444 "$SYS_T/class/power_supply/battery/constant_charge_current_max"
if PATH="$BIN_T:$PATH" sh -c '. "$1"; probe_slow_charge_node >/dev/null' _ "$MOD_T/scripts/charge_lib.sh"; then
  chmod 0664 "$SYS_T/class/power_supply/battery/constant_charge_current_max"
  echo "FAIL: probe_slow_charge_node succeeded on 0444!" >&2; exit 1
fi
[ ! -e "$CONF_T/.slow_node_cache" ]
chmod 0664 "$SYS_T/class/power_supply/battery/constant_charge_current_max"
PS_OK=$(PATH="$BIN_T:$PATH" sh -c '. "$1"; probe_slow_charge_node' _ "$MOD_T/scripts/charge_lib.sh")
assert_has "$PS_OK" "constant_charge_current_max" "r7 P3 0444->0664 recovery"
BID_T=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo boot)
printf '%s:|NONE|1\n' "$BID_T" > "$CONF_T/.slow_node_cache"
PS_EXP=$(PATH="$BIN_T:$PATH" sh -c '. "$1"; probe_slow_charge_node' _ "$MOD_T/scripts/charge_lib.sh")
assert_has "$PS_EXP" "constant_charge_current_max" "r7 P3 expired NONE recovery"

# r5 P3-4: get_custom_nodes reports pause_ready=0 for non-existent /proc/my_bypass!
python3 -c 'import sys, json; d=json.loads(sys.argv[1]); assert d["pause_ready"]==0 and d["slow_ready"]==1 and d["volt_ready"]==1' "$CN_JSON"

# r7 P4-2: Test BOTH zero-intrusion (keep->keep) AND real apply->save_conf-fail->rollback (60->120 & 60->keep)!
SET_CALLS="$TMP_DIR/settings_r7.log"
cat << EOF > "$BIN_T/settings"
#!/bin/sh
echo "\$@" >> "$SET_CALLS"
[ "\$1" = "get" ] && echo "1"
exit 0
EOF
chmod 0755 "$BIN_T/settings"
mkdir -p "$CONF_T/.conf.lock"; echo "$$" > "$CONF_T/.conf.lock/pid"
rm -f "$SET_CALLS"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_refresh keep >/dev/null 2>&1; then
  rm -rf "$CONF_T/.conf.lock"; echo "FAIL: set_refresh keep succeeded under lock!" >&2; exit 1
fi
rm -rf "$CONF_T/.conf.lock"
[ ! -e "$SET_CALLS" ]

# Real apply+rollback: set_refresh 60 -> lock -> set_refresh 120 fails & rolls back to 60 -> set_refresh keep fails & rolls back to 60
PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_refresh 60 >/dev/null
grep -q '^REFRESH_MODE=60$' "$CONF_T/config.conf"
mkdir -p "$CONF_T/.conf.lock"; echo "$$" > "$CONF_T/.conf.lock/pid"
rm -f "$SET_CALLS"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_refresh 120 >/dev/null 2>&1; then
  rm -rf "$CONF_T/.conf.lock"; echo "FAIL: set_refresh 120 succeeded under lock!" >&2; exit 1
fi
grep -q '^put system user_refresh_rate 120$' "$SET_CALLS"
[ "$(tail -n 1 "$SET_CALLS")" = "put system peak_refresh_rate 60" ]
grep -q '^REFRESH_MODE=60$' "$CONF_T/config.conf"
rm -f "$SET_CALLS"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_refresh keep >/dev/null 2>&1; then
  rm -rf "$CONF_T/.conf.lock"; echo "FAIL: set_refresh keep (from 60) succeeded under lock!" >&2; exit 1
fi
[ "$(tail -n 1 "$SET_CALLS")" = "put system peak_refresh_rate 60" ]
grep -q '^REFRESH_MODE=60$' "$CONF_T/config.conf"

# r7 P4-1: restore_all when hardware restores OK but save_conf fails MUST report config write error distinctly!
RA_LOCK_OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" restore_all 2>&1 || true)
assert_has "$RA_LOCK_OUT" "硬件与系统项已全部还原，但配置写盘失败" "r7 P4-1 restore_all wording"
rm -rf "$CONF_T/.conf.lock"
PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_refresh keep >/dev/null
echo "  PASS"

echo "=== [7/9] P1-1 / P1-2 / P2 invariants preserved in Shell path ==="
: > "$CONF_T/custom_nodes.conf"
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_limit 80); assert_has "$OUT" "OK:" "set_charge_limit 80"
[ "$(cat "$SYS_T/class/qcom-battery/input_suspend")" = "1" ]
[ "$(cat "$SYS_T/class/power_supply/battery/batt_slate_mode")" = "1" ]
chmod 0444 "$SYS_T/class/qcom-battery/input_suspend"
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_limit 0 >/dev/null 2>&1; then
  echo "FAIL: set_charge_limit 0 succeeded on 0444 node!" >&2; exit 1
fi
# r3 P2: Switching backend while old paused node is 0444 MUST fail and NOT pause a second backend!
if PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" set_charge_backend proc_bypass >/dev/null 2>&1; then
  echo "FAIL: set_charge_backend switched despite 0444 old paused node!" >&2; exit 1
fi
[ "$(cat "$PROC_T/bypass_charging")" = "0" ]
[ -s "$CONF_T/.chg_paused_owned" ]
grep -q "^CHARGE_LIMIT=80$" "$CONF_T/config.conf"
PATH="$BIN_T:$PATH" sh "$MOD_T/uninstall.sh"
[ -d "$CONF_T" ] && [ -f "$CONF_T/uninstall_restore_failed.log" ]
chmod 0644 "$SYS_T/class/qcom-battery/input_suspend"
PATH="$BIN_T:$PATH" sh "$MOD_T/scripts/toolbox.sh" restore_all >/dev/null
[ "$(cat "$SYS_T/class/qcom-battery/input_suspend")" = "0" ]
[ "$(cat "$SYS_T/class/power_supply/battery/batt_slate_mode")" = "1" ]
echo "  PASS"

echo "=== [8/9] Clean action.sh & uninstall.sh lifecycle (incl. P2-6 no-collateral-kill check) ==="
OUT=$(PATH="$BIN_T:$PATH" sh "$MOD_T/action.sh"); assert_has "$OUT" "v2.0.0" "action.sh"
sh -c 'sleep 15' -- fake_utb_chgd_helper &
FAKE_PID=$!
sleep 0.1
PATH="$BIN_T:$PATH" sh "$MOD_T/uninstall.sh"
[ ! -d "$CONF_T" ]
kill -0 "$FAKE_PID"
kill "$FAKE_PID" 2>/dev/null || true
wait "$FAKE_PID" 2>/dev/null || true
echo "  PASS"

echo "=== [9/9] ASan + UBSan full C daemon sanitizer verification ==="
gcc -O1 -g -std=c11 -Wall -Wextra -Werror -Wformat-truncation=2 -Wshadow -Wstrict-prototypes \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  "$ROOT_DIR/native/utb_chgd.c" -o "$TMP_DIR/utb_chgd_asan"
run_c_daemon_suite "$TMP_DIR/utb_chgd_asan" "asan"
echo "  PASS"

echo "ALL 9 v2.0.0 REGRESSION & SANITIZER SUITES PASSED!"
