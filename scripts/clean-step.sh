#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 - single step under clean-window discipline
#
# 流程（每个包一次）：
#   1. (--enable-first) 先 pm enable，保证 before 是真的 before
#   2. benchmark.sh --wait-idle 拿 **过门禁的** before 窗口
#   3. pm disable-user --user 0 <pkg> 并立即核验 pm list packages -d 差异
#   4. settle + logcat 观察（FATAL/ANR 立即回滚并停下）
#   5. benchmark.sh --wait-idle 拿 **过门禁的** after 窗口
#   6. 任一次窗口 DIRTY -> 整项重来；最多 --attempts 次，仍脏则回滚并报 DIRTY-GIVEUP
#
# 报告必含：5 条门禁实测值、中位对中位的前后对比、收益是否可信的一句话结论。
# 噪声阈值：MemFree ±3 MB(3072 kB)、zram used ±2 MB(2097152 B)，小于阈值写「无可测收益」。
# =============================================================================
set -euo pipefail

readonly PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ADB_BIN="${ADB_BIN:-adb}"
readonly SERIAL="${SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
readonly NOISE_MEMFREE_KB=3072
readonly NOISE_ZRAM_B=2097152

STEP_ID=""
PKG=""
NOTE=""
ROUNDS=3
SETTLE=30
ATTEMPTS=3
IDLE_MAX=900
ENABLE_FIRST=0
BENCH_DIR="$PROJECT_ROOT/logs/phase2/bench"
STEP_DIR="$PROJECT_ROOT/logs/phase2/steps"
BENCH_DIR_OVERRIDE=""
STEP_DIR_OVERRIDE=""
RUNLOG=""

usage() {
  cat <<'USAGE'
用法: clean-step.sh --id STEP --pkg PACKAGE [选项]

  --id ID            步骤标识，如 gms-gsf（用于 label 与报告名）
  --pkg PACKAGE      要停用的包名
  --note TEXT        报告里的说明行
  --rounds N         每个窗口的采集轮数（默认 3）
  --settle SEC       停用后的观察秒数（默认 30）
  --attempts N       脏窗口重试次数上限（默认 3）
  --idle-max SEC     --wait-idle 的上限秒数（默认 900）
  --bench-dir DIR    基准与门禁证据输出目录（默认 logs/phase2/bench）
  --step-dir DIR     单步报告目录（默认 logs/phase2/steps）
                     两个目录选项供自测使用：自测产物要落在 logs/phase2/selftest/，
                     不能混进正式测量目录，否则会被当成真结论引用
  --enable-first     先 pm enable，用于重测已停用的包
  -h, --help
USAGE
}

die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$RUNLOG" >&2; }

while (( $# > 0 )); do
  case "$1" in
    --id)           [[ $# -ge 2 ]] || die "--id 需要参数"; STEP_ID="$2"; shift 2 ;;
    --pkg)          [[ $# -ge 2 ]] || die "--pkg 需要参数"; PKG="$2"; shift 2 ;;
    --note)         [[ $# -ge 2 ]] || die "--note 需要参数"; NOTE="$2"; shift 2 ;;
    --rounds)       [[ $# -ge 2 ]] || die "--rounds 需要参数"; ROUNDS="$2"; shift 2 ;;
    --settle)       [[ $# -ge 2 ]] || die "--settle 需要参数"; SETTLE="$2"; shift 2 ;;
    --attempts)     [[ $# -ge 2 ]] || die "--attempts 需要参数"; ATTEMPTS="$2"; shift 2 ;;
    --idle-max)     [[ $# -ge 2 ]] || die "--idle-max 需要参数"; IDLE_MAX="$2"; shift 2 ;;
    --bench-dir)    [[ $# -ge 2 ]] || die "--bench-dir 需要参数"; BENCH_DIR_OVERRIDE="$2"; shift 2 ;;
    --step-dir)     [[ $# -ge 2 ]] || die "--step-dir 需要参数"; STEP_DIR_OVERRIDE="$2"; shift 2 ;;
    --enable-first) ENABLE_FIRST=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              usage >&2; die "未知参数: $1" ;;
  esac
done

[[ -n "$STEP_ID" ]] || die "必须给 --id"
[[ -n "$PKG" ]] || die "必须给 --pkg"
[[ -n "$BENCH_DIR_OVERRIDE" ]] && BENCH_DIR="$BENCH_DIR_OVERRIDE"
[[ -n "$STEP_DIR_OVERRIDE" ]] && STEP_DIR="$STEP_DIR_OVERRIDE"
mkdir -p -- "$BENCH_DIR" "$STEP_DIR"

TS="$(date +%Y%m%d-%H%M%S)"
REPORT="$STEP_DIR/${STEP_ID}-${TS}.md"
RUNLOG="$STEP_DIR/_clean-step.log"

adb_() { timeout 120 "$ADB_BIN" -s "$SERIAL" shell "$@" 2>&1 | tr -d '\r'; }
disabled_list() { adb_ pm list packages -d | sed 's/^package://'; }
systemui_pid() { adb_ pidof com.android.systemui || true; }
foreground() { adb_ dumpsys activity activities | sed -n 's/.*ResumedActivity: ActivityRecord{[^ ]* u0 \([^ }]*\).*/\1/p' | head -1; }

bench() { # bench <label>
  local label="$1" rc=0
  "$PROJECT_ROOT/scripts/benchmark.sh" --label "$label" --rounds "$ROUNDS" \
    --wait-idle --wait-idle-max "$IDLE_MAX" --out "$BENCH_DIR" >>"$RUNLOG" 2>&1 || rc=$?
  echo "$rc"
}

gate_file() { # gate_file <label> -> newest gate.txt
  ls -t "$BENCH_DIR/bench-$1-"*.gate.txt 2>/dev/null | head -1
}
tsv_file() { ls -t "$BENCH_DIR/bench-$1-latest.tsv" 2>/dev/null | head -1; }
metric() { # metric <label> <key>
  local f; f="$(tsv_file "$1")"
  [[ -n "$f" ]] && awk -v k="$2" '$1==k{print $NF}' "$f" || echo NA
}

# --- 单次尝试：before -> disable -> after，返回 0=干净成功 2=脏 4=等不到 ---------
attempt_run() {
  local attempt="$1"
  if (( ENABLE_FIRST )) || (( attempt > 1 )); then
    log "attempt $attempt: pm enable $PKG（保证 before 是真 before）"
    adb_ pm enable "$PKG" >/dev/null || true
    if (( ENABLE_FIRST )); then
      # 回到启用态后再等一会儿，让进程有机会重新起来
      sleep 10
    fi
  fi

  local pre_label="pre-$STEP_ID-a$attempt" post_label="post-$STEP_ID-a$attempt"
  local rc
  rc="$(bench "$pre_label")"
  log "attempt $attempt: before 窗口 rc=$rc"
  [[ "$rc" == "3" ]] && { echo "IDLE-TIMEOUT"; return 4; }
  [[ "$rc" == "2" ]] && { echo "DIRTY-BEFORE"; return 2; }
  [[ "$rc" == "0" ]] || { echo "BENCH-ERROR"; return 1; }

  local dlist_before; dlist_before="$(disabled_list)"

  log "attempt $attempt: pm disable-user --user 0 $PKG"
  local out rc2=0
  out="$(adb_ pm disable-user --user 0 "$PKG")" || rc2=$?
  echo "$out" >&2

  local dlist_after diff
  dlist_after="$(disabled_list)"
  diff="$(comm -13 <(printf '%s\n' "$dlist_before" | sort) <(printf '%s\n' "$dlist_after" | sort) | sed '/^$/d')"

  local verified=0
  grep -qx -- "$PKG" <<< "$dlist_after" && verified=1
  echo "VERIFY_RC $rc2" >> "$RUNLOG"
  if (( ! verified )); then
    echo "DISABLE-FAILED"
    return 1
  fi

  log "attempt $attempt: 已确认停用，观察 ${SETTLE}s"
  local lc_start; lc_start="$(date +%s)"
  sleep "$SETTLE"
  local crash sysui fg
  crash="$(adb_ logcat -d -t 500 | grep -E 'FATAL EXCEPTION|ANR in ' || true)"
  sysui="$(systemui_pid)"
  fg="$(foreground)"
  {
    echo "CRASH_LINES<<EOF"; printf '%s\n' "$crash"; echo "EOF"
    echo "SYSUI_PID ${sysui:-<none>}"
    echo "FOREGROUND ${fg:-<none>}"
    echo "DISABLED_DIFF<<EOF"; printf '%s\n' "$diff"; echo "EOF"
    echo "LC_START $lc_start"
  } >> "$RUNLOG"

  if [[ -n "$crash" || -z "$sysui" ]]; then
    log "!!! 停用后出现崩溃/ANR 或 systemui 消失，立刻回滚"
    adb_ pm enable "$PKG" >/dev/null || true
    echo "BAD-STATE"
    return 1
  fi

  rc="$(bench "$post_label")"
  log "attempt $attempt: after 窗口 rc=$rc"
  [[ "$rc" == "3" ]] && { echo "IDLE-TIMEOUT"; return 4; }
  [[ "$rc" == "2" ]] && { echo "DIRTY-AFTER"; return 2; }
  [[ "$rc" == "0" ]] || { echo "BENCH-ERROR"; return 1; }

  echo "$pre_label $post_label"
  return 0
}

# --- 主循环 -------------------------------------------------------------------
DONE_PRE=""; DONE_POST=""; RESULT=""
for (( a = 1; a <= ATTEMPTS; a++ )); do
  log "=== $STEP_ID attempt $a/$ATTEMPTS ==="
  rc_attempt=0
  out_attempt="$(attempt_run "$a")" || rc_attempt=$?
  if (( rc_attempt == 0 )); then
    DONE_PRE="${out_attempt% *}"; DONE_POST="${out_attempt#* }"; RESULT="CLEAN"
    break
  fi
  case "$out_attempt" in
    IDLE-TIMEOUT)
      RESULT="IDLE-TIMEOUT"
      log "!!! ${IDLE_MAX}s 内等不到干净窗口：设备在被使用，放弃测量（不改回包状态由调用者决定）"
      break ;;
    DISABLE-FAILED|BAD-STATE|BENCH-ERROR)
      RESULT="$out_attempt"
      log "!!! $out_attempt，已回滚，停止"
      adb_ pm enable "$PKG" >/dev/null || true
      break ;;
    *)
      RESULT="DIRTY"
      log "attempt $a：窗口被污染（$out_attempt），整项重来"
      adb_ pm enable "$PKG" >/dev/null || true
      sleep 15 ;;
  esac
done

# --- 报告 ---------------------------------------------------------------------
gate_section() { # gate_section <label>
  local lbl="$1" gf
  gf="$(gate_file "$lbl")"
  if [[ -z "$gf" ]]; then echo "(无门禁证据文件)"; return; fi
  local verdict; verdict="$(awk '$1=="verdict"{print $2}' "$gf")"
  {
    echo "### \`$lbl\` — 门禁 verdict: **$verdict**"
    echo
    echo '| 门禁 | 实测值 | 判定 |'
    echo '|---|---|---|'
    local w th minage sp sf au mc cd ld
    w="$(awk '$1=="window_s"{print $2}' "$gf")"
    th="$(awk '$1=="threshold_age_s"{print $2}' "$gf")"
    minage="$(awk '$1=="min_top_age_s"{print $2}' "$gf")"
    sp="$(awk '$1=="cpu_surfaceflinger_max_pct"{print $2}' "$gf")"
    au="$(awk '$1=="cpu_audioserver_max_pct"{print $2}' "$gf")"
    mc="$(awk '$1=="cpu_media_codec_max_pct"{print $2}' "$gf")"
    cd="$(awk '$1=="cached_drop_pct"{print $2}' "$gf")"
    ld="$(awk '$1=="loadavg_spread"{print $2}' "$gf")"
    local res; res="$(awk '$1=="resumed1"{$1="";sub(/^ /,"");print}' "$gf")"
    echo "| 窗口长度 | ${w}s | — |"
    echo "| ① resumed | \`${res}\` | $(grep -qi launcher <<< "$res" && echo OK || echo 非 launcher) |"
    echo "| ② top 内最年轻进程 | ${minage}s（阈值 ${th}s） | $(awk -v a="$minage" -v b="$th" 'BEGIN{print (a=="NA")?"NA":((a+0>=b+0)?"OK":"新启动")}') |"
    echo "| ③ surfaceflinger | ${sp}% | $(awk -v v="$sp" 'BEGIN{print (v+0>3)?"忙":"OK"}') |"
    echo "| ③ audioserver | ${au}% | $(awk -v v="$au" 'BEGIN{print (v+0>3)?"忙":"OK"}') |"
    echo "| ③ media.codec | ${mc}% | $(awk -v v="$mc" 'BEGIN{print (v+0>3)?"忙":"OK"}') |"
    echo "| ④ Cached 跌幅 | ${cd}% | $(awk -v v="$cd" 'BEGIN{print (v+0>5)?"被挤":"OK"}') |"
    echo "| ⑤ loadavg 波动 | ${ld} | $(awk -v v="$ld" 'BEGIN{print (v+0>0.8)?"抖":"OK"}') |"
    local reasons; reasons="$(awk 'NR>1' "$gf" | grep '^check' || true)"
    if [[ -n "$reasons" ]]; then
      echo
      echo '命中项：'
      echo '```'
      printf '%s\n' "$reasons"
      echo '```'
    fi
  }
}

{
  echo "# Phase 2 clean step: $STEP_ID"
  echo
  echo "- package : \`$PKG\`"
  [[ -n "$NOTE" ]] && echo "- note    : $NOTE"
  echo "- time    : $(date -Is)"
  echo "- config  : rounds=$ROUNDS settle=${SETTLE}s attempts=$ATTEMPTS idle-max=${IDLE_MAX}s enable-first=$ENABLE_FIRST"
  echo "- result  : **$RESULT**"
  echo
  if [[ "$RESULT" == "CLEAN" ]]; then
    echo '## 干净窗口证据'
    echo
    gate_section "$DONE_PRE"
    echo
    gate_section "$DONE_POST"
    echo
    echo '## 中位对中位'
    echo
    echo '| 指标 | before（中位） | after（中位） | 差 |'
    echo '|---|---|---|---|'
    for k in mem.MemFree zram.mem_used_total vm.pswpin procs loadavg.1min mem.Cached; do
      b="$(metric "$DONE_PRE" "$k")"; a="$(metric "$DONE_POST" "$k")"
      d="$(awk -v x="$b" -v y="$a" 'BEGIN{ if (x=="NA"||y=="NA") print "NA"; else printf "%+d", y-x }')"
      printf '| %s | %s | %s | %s |\n' "$k" "$b" "$a" "$d"
    done
    echo
    b="$(metric "$DONE_PRE" mem.MemFree)"; a="$(metric "$DONE_POST" mem.MemFree)"
    zb="$(metric "$DONE_PRE" zram.mem_used_total)"; za="$(metric "$DONE_POST" zram.mem_used_total)"
    dmem="$(awk -v x="$b" -v y="$a" 'BEGIN{print (x=="NA"||y=="NA")?0:y-x}')"
    dzram="$(awk -v x="$zb" -v y="$za" 'BEGIN{print (x=="NA"||y=="NA")?0:y-x}')"
    echo '## 收益结论'
    echo
    if awk -v d="$dmem" -v n="$NOISE_MEMFREE_KB" 'BEGIN{exit !(d+0 >= n+0)}'; then
      echo "MemFree 增加 ${dmem} kB（> ${NOISE_MEMFREE_KB} kB 噪声阈值），**收益可信**。"
    elif awk -v d="$dzram" -v n="$NOISE_ZRAM_B" 'BEGIN{exit !(-d >= n)}'; then
      echo "MemFree 变化 ${dmem} kB 在噪声内，但 zram used 减少 ${dzram#-} B（> ${NOISE_ZRAM_B} B），收益体现在压缩内存侧。"
    else
      echo "MemFree ${dmem} kB、zram ${dzram} B，均小于噪声阈值（±${NOISE_MEMFREE_KB} kB / ±${NOISE_ZRAM_B} B）——**无可测收益**，此包只清掉残余唤醒，不作为内存收益计入。"
    fi
  else
    echo '## 未取得可用对照'
    echo
    case "$RESULT" in
      DIRTY) echo "所有 attempts 的窗口都被污染，数据全部作废；包已 enable 回滚。" ;;
      IDLE-TIMEOUT) echo "${IDLE_MAX}s 内等不到干净窗口（设备在被使用）。未做任何停用，未写入任何 latest 基准。" ;;
      *) echo "执行失败：$RESULT；包已 enable 回滚。" ;;
    esac
  fi
} > "$REPORT"

# 日志里声称写了的文件，必须真的存在且有内容——否则以后没人能信这些日志。
# （历史教训：自测时报告确实生成过，但被收尾清理误删，日志却仍声称它在。）
if [[ ! -s "$REPORT" ]]; then
  log "!!! FATAL: 报告写入失败或为空: $REPORT"
  exit 1
fi
log "report: $REPORT ($(wc -c < "$REPORT" | tr -d ' ') 字节)"
case "$RESULT" in
  CLEAN) exit 0 ;;
  DIRTY) exit 2 ;;
  IDLE-TIMEOUT) exit 3 ;;
  *) exit 1 ;;
esac
