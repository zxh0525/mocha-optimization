#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 1 - read-only system diagnosis
#
# Target : NVIDIA SHIELD Tablet K1 (mocha), /e/OS-R 2.3 (Android 11)
# Nature : STRICTLY READ-ONLY. No package disable, no property write, no
#          resolution/DPI change, no /system write, no partition access.
#
# Every collection item records its own exit code and output line count.
# A single failing item never aborts the run.
# =============================================================================
set -euo pipefail

readonly EXPECTED_SERIAL_DEFAULT="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
readonly EXPECTED_PRODUCT_HINT="mocha"
readonly STEP_TIMEOUT_DEFAULT=90

ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-$EXPECTED_SERIAL_DEFAULT}"
EXPECTED_SERIAL="$SERIAL"
DRY_RUN=0
FORCE=0
NO_ROOT=0
STRICT=0
SKIP_DEVICE_CHECK=0
STEP_TIMEOUT="${STEP_TIMEOUT:-$STEP_TIMEOUT_DEFAULT}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

OUTDIR=""
RUNLOG=""
SUMMARY=""
ROOT=0
COUNT_OK=0
COUNT_FAIL=0
COUNT_SKIP=0
COUNT_DRY=0

usage() {
  cat <<'USAGE'
用法: diagnose.sh [选项]

Phase 1 只读诊断。默认自动识别已连接设备（可用 --serial 或 SERIAL 指定）。

  --dry-run              只打印将执行的命令，不执行
  --out DIR              自定义输出目录（默认 logs/diag-$(date +%Y%m%d-%H%M)）
  --force                输出目录已存在且非空时覆盖
  --serial S             指定 ADB 序列号
  --skip-device-check    跳过序列号/型号校验（仅调试）
  --no-root              不尝试 adb root
  --strict               有采集失败项时以非零码退出
  -h, --help             显示本帮助

环境变量: ADB_BIN, SERIAL, STEP_TIMEOUT(秒, 默认 90)
USAGE
}

die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$RUNLOG" >&2; }

# ---------------------------------------------------------------------------
# argument parsing
# ---------------------------------------------------------------------------
while (( $# > 0 )); do
  case "$1" in
    --dry-run)            DRY_RUN=1; shift ;;
    --force)              FORCE=1; shift ;;
    --no-root)            NO_ROOT=1; shift ;;
    --strict)             STRICT=1; shift ;;
    --skip-device-check)  SKIP_DEVICE_CHECK=1; shift ;;
    --out)                [[ $# -ge 2 ]] || die "--out 需要参数"; OUTDIR="$2"; shift 2 ;;
    --serial)             [[ $# -ge 2 ]] || die "--serial 需要参数"; SERIAL="$2"; EXPECTED_SERIAL="$2"; shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    *)                    usage >&2; die "未知参数: $1" ;;
  esac
done

[[ "$STEP_TIMEOUT" =~ ^[0-9]+$ ]] && (( STEP_TIMEOUT > 0 )) || die "STEP_TIMEOUT 非法: $STEP_TIMEOUT"
command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"
[[ -d "$PROJECT_ROOT" ]] || die "项目根目录不存在: $PROJECT_ROOT"

if [[ -z "$OUTDIR" ]]; then
  OUTDIR="$PROJECT_ROOT/logs/diag-$(date +%Y%m%d-%H%M)"
fi
mkdir -p -- "$OUTDIR"
if [[ -n "$(ls -A -- "$OUTDIR" 2>/dev/null)" ]] && (( ! FORCE && ! DRY_RUN )); then
  die "输出目录非空: $OUTDIR （加 --force 覆盖）"
fi

RUNLOG="$OUTDIR/_run.log"
SUMMARY="$OUTDIR/summary.tsv"
: > "$RUNLOG"
: > "$SUMMARY"

log "project root : $PROJECT_ROOT"
log "output dir   : $OUTDIR"
log "device serial: $SERIAL"
log "dry-run      : $DRY_RUN"

# ---------------------------------------------------------------------------
# device helpers
# ---------------------------------------------------------------------------
adb_raw() { "$ADB_BIN" -s "$SERIAL" shell "$1" 2>/dev/null | tr -d '\r'; }

preflight() {
  local f="$OUTDIR/00-preflight.txt"
  {
    echo "# preflight"
    echo "date            : $(date -Is)"
    echo "host            : $(uname -srm)"
    echo "adb version     : $("$ADB_BIN" version | tr '\n' ' ')"
    echo "expected serial : $EXPECTED_SERIAL"
    echo "--- adb devices -l ---"
    "$ADB_BIN" devices -l || true
  } >> "$f"

  if (( SKIP_DEVICE_CHECK )); then
    log "WARN device check skipped (--skip-device-check)"
    return 0
  fi

  local online
  online="$("$ADB_BIN" devices | awk 'NR>1 && $2=="device" {print $1}')"
  [[ -n "$online" ]] || { echo "no adb device in 'device' state" >> "$f"; log "FATAL 无 ADB 设备"; return 1; }
  if ! grep -qx -- "$EXPECTED_SERIAL" <<< "$online"; then
    echo "serial mismatch; online=[$online]" >> "$f"
    log "FATAL 序列号不匹配: 期望 $EXPECTED_SERIAL, 实际 [$(tr '\n' ' ' <<< "$online")]"
    return 1
  fi
  log "device serial matched: $EXPECTED_SERIAL"

  local pdev pname
  pdev="$(adb_raw 'getprop ro.product.device')"
  pname="$(adb_raw 'getprop ro.product.name')"
  printf 'ro.product.device : %s\nro.product.name   : %s\n' "$pdev" "$pname" >> "$f"
  if [[ "$pdev$pname" != *"$EXPECTED_PRODUCT_HINT"* ]]; then
    log "FATAL 型号校验失败: device=$pdev name=$pname 不含 '$EXPECTED_PRODUCT_HINT'"
    return 1
  fi

  local uid
  uid="$(adb_raw 'id -u')"
  if [[ "$uid" != "0" && "$NO_ROOT" -eq 0 ]]; then
    log "shell uid=$uid, 尝试 adb root（仅读取 dmesg 等只读节点）"
    "$ADB_BIN" -s "$SERIAL" root >> "$f" 2>&1 || true
    "$ADB_BIN" -s "$SERIAL" wait-for-device >> "$f" 2>&1 || true
    sleep 1
    uid="$(adb_raw 'id -u')"
  fi
  echo "shell uid : $uid" >> "$f"
  if [[ "$uid" == "0" ]]; then
    ROOT=1
    log "adb shell is root (uid=0)"
  else
    ROOT=0
    log "WARN adb shell 非 root (uid=$uid)，需要 root 的项将标记 skip"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# collection primitives
# ---------------------------------------------------------------------------
r() {
  local label="$1" dcmd="$2"
  local rc=0 lines=0 tmp="$OUTDIR/.tmp-$label"

  printf '### %s\n$ adb shell %s\n\n' "$label" "$dcmd"

  if (( DRY_RUN )); then
    printf '(dry-run) not executed\n\n'
    printf '%s\t%s\t%s\t%s\n' "$label" "dry" "0" "$dcmd" >> "$SUMMARY"
    COUNT_DRY=$((COUNT_DRY + 1))
    return 0
  fi

  if timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$dcmd" > "$tmp" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  lines="$(wc -l < "$tmp" | tr -d ' ')"
  cat "$tmp"
  printf '\n[rc=%s lines=%s]\n\n' "$rc" "$lines"

  printf '%s\t%s\t%s\t%s\n' "$label" "$rc" "$lines" "$dcmd" >> "$SUMMARY"
  if (( rc == 0 )); then COUNT_OK=$((COUNT_OK + 1)); else COUNT_FAIL=$((COUNT_FAIL + 1)); fi
  rm -f "$tmp"
  return 0
}

skip() {
  local label="$1" why="$2"
  printf '### %s\nSKIPPED: %s\n\n' "$label" "$why"
  printf '%s\t%s\t%s\t%s\n' "$label" "skip" "0" "$why" >> "$SUMMARY"
  COUNT_SKIP=$((COUNT_SKIP + 1))
  return 0
}

step() {
  local name="$1" fn="$2"
  local f="$OUTDIR/$name.txt" rc=0
  log "BEGIN $name"
  set +e
  { printf '# %s\n# generated: %s\n\n' "$name" "$(date -Is)"; "$fn"; } > "$f" 2>&1
  rc=$?
  set -e
  if (( rc != 0 )); then log "WARN $name 结束码 $rc（已保留部分输出）"; fi
  log "END   $name -> $f"
}

# ---------------------------------------------------------------------------
# 1. system
# ---------------------------------------------------------------------------
collect_system() {
  r "sys.build-props" 'getprop | grep -E "ro\.(build|product|system|vendor|odm|board|boot|hardware|debuggable|secure|adb)\." | sort'
  r "sys.kernel" 'uname -a; echo "---"; cat /proc/version; echo "---"; cat /proc/cmdline'
  r "sys.kernel-config" 'if [ -r /proc/config.gz ]; then gunzip -c /proc/config.gz 2>/dev/null || zcat /proc/config.gz 2>/dev/null || echo CANNOT_DECOMPRESS; else echo NO_PROC_CONFIG_GZ; fi'
  r "sys.security-patch" 'getprop ro.build.version.security_patch; getprop ro.vendor.build.security_patch; getprop ro.build.version.release; getprop ro.build.version.sdk; getprop ro.build.version.incremental'
  r "sys.root-and-debug" 'id; echo "---"; command -v su || echo "no su in PATH"; echo "---"; ls -l /system/bin/su /system/xbin/su /sbin/su 2>/dev/null; echo "---"; getprop ro.debuggable; getprop ro.secure; getprop ro.adb.secure; getprop service.adb.root'
  r "sys.bootloader" 'getprop ro.bootloader; getprop ro.boot.verifiedbootstate; getprop ro.boot.flash.locked; getprop ro.boot.veritymode; getprop ro.boot.vbmeta.device_state; getprop ro.boot.hardware'
  r "sys.partitions" 'cat /proc/partitions; echo "--- by-name ---"; ls -l /dev/block/bootdevice/by-name 2>/dev/null || ls -l /dev/block/by-name 2>/dev/null || echo NO_BY_NAME'
  r "sys.mounts" 'mount'
  r "sys.df" 'df -h 2>/dev/null || df'
  r "sys.filesystems" 'cat /proc/filesystems'
  r "sys.props-all" 'getprop'
  if (( ROOT )); then
    r "sys.dmesg-spam" 'dmesg | sed -e "s/^\[[^]]*\] //" | sort | uniq -c | sort -rn | head -n 25'
    r "sys.dmesg-errors" 'dmesg | grep -iE "error|fail|timeout|throttl|thermal|undervolt|watchdog|panic|oom" | tail -n 120'
    r "sys.dmesg-tail" 'dmesg | tail -n 80'
  else
    skip "sys.dmesg-spam" "requires root (dmesg)"
    skip "sys.dmesg-errors" "requires root (dmesg)"
    skip "sys.dmesg-tail" "requires root (dmesg)"
  fi
}

# ---------------------------------------------------------------------------
# 2. cpu
# ---------------------------------------------------------------------------
collect_cpu() {
  r "cpu.online" 'echo "online  = $(cat /sys/devices/system/cpu/online)"; echo "present = $(cat /sys/devices/system/cpu/present)"; echo "possible= $(cat /sys/devices/system/cpu/possible)"; for i in 0 1 2 3 4 5 6 7; do f=/sys/devices/system/cpu/cpu$i/online; [ -e "$f" ] && echo "cpu$i online=$(cat $f)"; done; true'
  r "cpu.freq-now" 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq; do [ -e "$f" ] && echo "$f=$(cat $f)"; done; echo "--- cpuinfo_cur_freq ---"; for f in /sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_cur_freq; do [ -e "$f" ] && echo "$f=$(cat $f 2>/dev/null)"; done'
  r "cpu.freq-policy" 'for d in /sys/devices/system/cpu/cpu*/cpufreq; do echo "== $d"; for k in scaling_driver scaling_governor scaling_min_freq scaling_max_freq cpuinfo_min_freq cpuinfo_max_freq available_governors available_frequencies related_cpus; do [ -e "$d/$k" ] && echo "$k=$(cat $d/$k 2>/dev/null)"; done; done'
  r "cpu.load" 'cat /proc/loadavg; echo "--- uptime ---"; cat /proc/uptime; echo "--- stat ---"; head -n 5 /proc/stat'
  r "cpu.top" 'top -b -n 1 | head -n 45'
  r "cpu.ps" 'ps -A -o PID,PPID,USER,STAT,RSS,NAME | head -n 120'
  r "cpu.kernel-threads" 'ps -A -o PID,NAME | grep -E "kworker|ksoftirqd|irq/|migration|rcu_|kcompactd|kswapd" | head -n 60'
  r "cpu.thermal-zones" 'for z in /sys/class/thermal/thermal_zone*; do echo "$z|$(cat $z/type 2>/dev/null)|$(cat $z/temp 2>/dev/null)"; done'
  r "cpu.cooling-devices" 'for c in /sys/class/thermal/cooling_device*; do echo "$c|$(cat $c/type 2>/dev/null)|cur=$(cat $c/cur_state 2>/dev/null)|max=$(cat $c/max_state 2>/dev/null)"; done'
  r "cpu.cpuidle" 'for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do echo "$s|$(cat $s/name 2>/dev/null)|usage=$(cat $s/usage 2>/dev/null)|time=$(cat $s/time 2>/dev/null)"; done'
  r "cpu.interrupts" 'head -n 90 /proc/interrupts'
  r "cpu.sched-sysctl" 'for f in /proc/sys/kernel/sched_*; do echo "$f=$(cat $f 2>/dev/null)"; done'
  r "cpu.power-hints" 'for f in /sys/devices/system/cpu/cpu0/cpufreq/*boost* /sys/module/cpu_tegra/parameters/* /sys/devices/system/cpu/cpu*/online; do [ -e "$f" ] && echo "$f=$(cat $f 2>/dev/null)"; done'
}

# ---------------------------------------------------------------------------
# 3. gpu
# ---------------------------------------------------------------------------
collect_gpu() {
  r "gpu.props" 'getprop | grep -i -E "gpu|egl|opengl|vulkan|hwcomposer|gralloc|surfaceflinger|debug\.hwui|debug\.egl|ro\.hardware" | sort'
  r "gpu.sf-version" 'dumpsys SurfaceFlinger --version 2>/dev/null; echo "---"; dumpsys SurfaceFlinger | head -n 140'
  r "gpu.sf-composition" 'dumpsys SurfaceFlinger | grep -i -E "composition|hwc|hardware composer|gles|rendere ngine|renderengine|vsync|refresh|density|xres|yres" | head -n 80'
  r "gpu.sf-layers" 'dumpsys SurfaceFlinger --list 2>/dev/null | head -n 80'
  r "gpu.sf-latency" 'dumpsys SurfaceFlinger --latency 2>/dev/null | head -n 140'
  r "gpu.display" 'dumpsys display | head -n 220'
  r "gpu.gfxinfo" 'dumpsys gfxinfo | head -n 140'
  r "gpu.devfreq" 'for d in /sys/class/devfreq/*; do echo "== $d"; for k in name cur_freq min_freq max_freq available_frequencies governor; do [ -e "$d/$k" ] && echo "$k=$(cat $d/$k 2>/dev/null)"; done; done'
  r "gpu.tegra-nodes" 'ls /sys/kernel/debug/clock/ 2>/dev/null | head -n 40; echo "--- gpu rate ---"; cat /sys/kernel/debug/clock/gpu/rate 2>/dev/null; echo "--- gpu dev ---"; ls /sys/devices/platform/gpu.0 2>/dev/null; ls /sys/devices/platform/host1x 2>/dev/null | head -n 30'
  r "gpu.egl-libs" 'ls -l /vendor/lib/egl 2>/dev/null; echo "--- system ---"; ls -l /system/lib/egl 2>/dev/null; echo "--- vendor/lib ---"; ls -l /vendor/lib/libEGL* /vendor/lib/libGLES* /vendor/lib/libnv* 2>/dev/null | head -n 40'
  r "gpu.hwui-settings" 'getprop debug.hwui.renderer; getprop debug.hwui.profile; getprop debug.hwui.show_dirty_regions; getprop debug.egl.hw; getprop debug.egl.profiler; getprop ro.hardware.hwcomposer; getprop ro.hardware.egl; getprop ro.opengles.version; getprop ro.hardware.vulkan'
  r "gpu.surfaceflinger-procs" 'ps -A -o PID,STAT,RSS,NAME | grep -E "surfaceflinger|composer|gralloc|hwc" '
  r "gpu.frame-stats" 'dumpsys SurfaceFlinger --latency 2>/dev/null | awk "NR>1 && NF==3 {d=\$2-\$1; if (d>=0) {n++; s+=d; if (d>max) max=d}} END {if (n) printf \"frames=%d avg=%.2fms max=%.2fms\n\", n, s/n/1e6, max/1e6; else print \"no latency data\"}"'
}

# ---------------------------------------------------------------------------
# 4. memory
# ---------------------------------------------------------------------------
collect_memory() {
  r "mem.meminfo" 'cat /proc/meminfo; echo "--- swaps ---"; cat /proc/swaps; echo "--- free ---"; free 2>/dev/null || echo "free unavailable"'
  r "mem.zram" 'for z in /sys/block/zram*; do echo "== $z"; for k in disksize mem_used_total mem_used_max comp_algorithm orig_data_size compr_data_size num_reads num_writes; do [ -e "$z/$k" ] && echo "$k=$(cat $z/$k 2>/dev/null)"; done; done; echo "--- props ---"; getprop | grep -i -E "zram|swap" || true'
  r "mem.pressure" 'cat /proc/pressure/memory 2>/dev/null || echo "NO_PSI"; echo "--- vmstat ---"; cat /proc/vmstat | grep -E "pgscan|pgsteal|pswpin|pswpout|oom_kill|allocstall|compact|nr_free_pages|nr_file_pages"'
  r "mem.lmkd" 'getprop | grep -i -E "lmk|lowmemory"; echo "--- lru ---"; dumpsys activity lru 2>/dev/null | head -n 80'
  if (( ROOT )); then
    r "mem.oom-dmesg" 'dmesg | grep -i -E "lowmemorykiller|out of memory|oom-kill|Killed process" | tail -n 60'
  else
    skip "mem.oom-dmesg" "requires root (dmesg)"
  fi
  r "mem.meminfo-summary" 'dumpsys meminfo | head -n 120'
  r "mem.meminfo-procs" 'dumpsys meminfo | sed -n "/Total PSS by process/,/Total PSS by OOM/p" | head -n 120'
  r "mem.art" 'getprop | grep -E "dalvik\.vm|art\.|pm\.dexopt" | sort'
  r "mem.processes" 'dumpsys activity processes | head -n 200'
  r "mem.activity-lru-full" 'dumpsys activity lru | head -n 40'
}

# ---------------------------------------------------------------------------
# 5. storage
# ---------------------------------------------------------------------------
collect_storage() {
  r "sto.block-devices" 'ls -l /dev/block/mmcblk* 2>/dev/null; echo "--- partitions ---"; cat /proc/partitions'
  r "sto.emmc-health" 'for f in name manfid oemid serial date fwrev hwrev life_time pre_eol_info; do echo "$f=$(cat /sys/block/mmcblk0/device/$f 2>/dev/null)"; done'
  r "sto.emmc-identity" 'for f in cid csd type; do echo "$f=$(cat /sys/block/mmcblk0/device/$f 2>/dev/null)"; done'
  r "sto.queue" 'for k in scheduler nr_requests read_ahead_kb rotational discard_max_bytes max_sectors_kb nomerges rq_affinity; do echo "mmcblk0/$k=$(cat /sys/block/mmcblk0/queue/$k 2>/dev/null)"; done; echo "--- partitions ---"; for p in /sys/block/mmcblk0/mmcblk0p*/queue/scheduler; do [ -e "$p" ] && echo "$p=$(cat $p)"; done; true'
  r "sto.df" 'df -h 2>/dev/null || df'
  r "sto.fs-mounts" 'mount | grep -E "ext4|f2fs|vfat|squashfs"'
  r "sto.diskstats" 'cat /proc/diskstats'
  r "sto.storaged" 'dumpsys storaged --threshold 0 2>/dev/null | head -n 120'
  r "sto.diskstats-sys" 'dumpsys diskstats 2>/dev/null | head -n 60'
  r "sto.trim" 'ls -l /system/bin/fstrim 2>/dev/null; getprop | grep -i -E "discard|trim"; cat /sys/block/mmcblk0/queue/discard_granularity 2>/dev/null'
  r "sto.io-pressure" 'cat /proc/pressure/io 2>/dev/null || echo "NO_PSI_IO"; echo "--- vmstat io ---"; cat /proc/vmstat | grep -E "pgpg|nr_dirty|nr_writeback"'
}

# ---------------------------------------------------------------------------
# 6. background services
# ---------------------------------------------------------------------------
collect_background() {
  r "bg.packages-system" 'pm list packages -s | sort'
  r "bg.packages-third" 'pm list packages -3 | sort'
  r "bg.packages-disabled" 'pm list packages -d | sort'
  r "bg.packages-all-count" 'echo "system=$(pm list packages -s | wc -l)"; echo "third=$(pm list packages -3 | wc -l)"; echo "disabled=$(pm list packages -d | wc -l)"; echo "total=$(pm list packages | wc -l)"'
  r "bg.services" 'dumpsys activity services | head -n 320'
  r "bg.processes" 'ps -A -o PID,PPID,USER,STAT,RSS,NAME | grep -v -E "^\[|NAME$" | sort -k5 | head -n 140'
  r "bg.wakelocks" 'dumpsys power | grep -i -E "wake|suspend|mScreen|mWakefulness" | head -n 90'
  r "bg.alarms" 'dumpsys alarm | head -n 140'
  r "bg.jobscheduler" 'dumpsys jobscheduler | head -n 160'
  r "bg.sync" 'dumpsys sync | head -n 90'
  r "bg.microg" 'pm list packages | grep -i -E "microg|google|vending|gsf" | sort; echo "--- gms details ---"; dumpsys package com.google.android.gms 2>/dev/null | head -n 50'
  r "bg.eos-services" 'pm list packages | grep -i -E "foundation|ecloud|bliss|e\.os|eos" | sort'
  r "bg.netstats" 'dumpsys netstats 2>/dev/null | head -n 70'
  r "bg.connectivity" 'dumpsys connectivity 2>/dev/null | head -n 70'
  r "bg.boot-completed" 'getprop | grep -i -E "boot|sys\.boot" | sort | head -n 40'
}

# ---------------------------------------------------------------------------
# 7. power
# ---------------------------------------------------------------------------
collect_power() {
  r "pwr.battery" 'dumpsys battery; echo "--- power_supply ---"; for f in /sys/class/power_supply/*; do echo "== $f"; cat "$f/uevent" 2>/dev/null | head -n 25; done'
  r "pwr.thermal-service" 'dumpsys thermalservice 2>/dev/null | head -n 100'
  r "pwr.suspend-state" 'cat /sys/power/state 2>/dev/null; echo "--- autosleep ---"; cat /sys/power/autosleep 2>/dev/null; echo "--- pm_test ---"; cat /sys/power/pm_test 2>/dev/null; echo "--- pm_freeze_timeout ---"; cat /sys/power/pm_freeze_timeout 2>/dev/null; true'
  # NOTE: reading /sys/power/wakeup_count blocks indefinitely on this kernel;
  # always guard it with a device-side timeout.
  r "pwr.wakeup-count" 'timeout 5 cat /sys/power/wakeup_count 2>/dev/null || echo READ_BLOCKED_OR_TIMEOUT; true'
  r "pwr.suspend-stats" 'cat /d/suspend_stats 2>/dev/null | head -n 40 || echo "no /d/suspend_stats"; cat /sys/kernel/debug/suspend_stats 2>/dev/null | head -n 40 || true'
  if (( ROOT )); then
    r "pwr.wakeup-sources" 'cat /sys/kernel/debug/wakeup_sources 2>/dev/null | head -n 70'
  else
    skip "pwr.wakeup-sources" "requires root (/sys/kernel/debug)"
  fi
  r "pwr.deviceidle" 'dumpsys deviceidle | head -n 90'
  r "pwr.batterystats" 'dumpsys batterystats --charged 2>/dev/null | head -n 240'
  r "pwr.cpu-temp-sensors" 'for z in /sys/class/thermal/thermal_zone*; do t=$(cat $z/type 2>/dev/null); case "$t" in *cpu*|*CPU*|*gpu*|*GPU*|*tsensor*|*therm*) echo "$t=$(cat $z/temp 2>/dev/null)";; esac; done'
}

# ---------------------------------------------------------------------------
# summary
# ---------------------------------------------------------------------------
write_summary() {
  local md="$OUTDIR/summary.md" i=0 label rc lines cmd
  {
    echo "# Phase 1 采集摘要"
    echo
    echo "- 时间：$(date -Is)"
    echo "- 设备：$SERIAL"
    echo "- 输出目录：\`$OUTDIR\`"
    echo "- root：$ROOT"
    echo "- 成功 / 失败 / 跳过 / 干跑：$COUNT_OK / $COUNT_FAIL / $COUNT_SKIP / $COUNT_DRY"
    echo
    echo "| # | 项目 | rc | 行数 | 命令 |"
    echo "|---|---|---|---|---|"
    while IFS=$'\t' read -r label rc lines cmd; do
      i=$((i + 1))
      cmd="${cmd//|/\\|}"
      printf '| %d | %s | %s | %s | `%s` |\n' "$i" "$label" "$rc" "$lines" "$cmd"
    done < "$SUMMARY"
  } > "$md"
  log "summary written: $md"
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
if (( DRY_RUN == 0 )); then
  preflight || die "预检失败，未采集任何数据"
else
  log "dry-run: 跳过设备预检"
fi

step "01-system"  collect_system
step "02-cpu"     collect_cpu
step "03-gpu"     collect_gpu
step "04-memory"  collect_memory
step "05-storage" collect_storage
step "06-background" collect_background
step "07-power"   collect_power

write_summary

log "done. ok=$COUNT_OK fail=$COUNT_FAIL skip=$COUNT_SKIP dry=$COUNT_DRY"
printf '\n采集完成：成功 %d，失败 %d，跳过 %d，干跑 %d\n输出目录：%s\n' \
  "$COUNT_OK" "$COUNT_FAIL" "$COUNT_SKIP" "$COUNT_DRY" "$OUTDIR"

if (( STRICT && COUNT_FAIL > 0 )); then exit 3; fi
exit 0
