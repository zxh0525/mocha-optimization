#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 —— 门禁自测（可重放、留档、完全不碰真机）
#
# 用法: scripts/selftest-gate.sh [--only A,B,C,D,E]
#
# 为什么用 adb 桩：自测要能反复跑、结果要长期留档。真机自测有两个问题——
#   1. 需要设备恰好是脏的/干净的，不可复现；
#   2. 会和正在跑的实测抢 adb、抢 CPU，反而污染真实测量窗口。
# 桩（scripts/selftest/adb）按 benchmark.sh 实际发的命令返回固定样本，
# 因此下面每个 case 都是确定性的，且不产生任何设备副作用。
#
# 产物全部落在 logs/phase2/selftest/ 下，**不清理**：
#   fixtures/  合成样本
#   samples/   本 case 实际喂给 benchmark.sh 的样本
#   bench/     桩跑出来的 tsv / gate.txt / dirty-reasons.txt
#   logs/      每个 case 的完整运行日志
#   SUMMARY.md 结论 + summary.tsv 机器可读
# =============================================================================
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ST="$ROOT/logs/phase2/selftest"
STUB="$ROOT/scripts/selftest/adb"
BENCH="$ROOT/scripts/benchmark.sh"
CLEAN="$ROOT/scripts/clean-step.sh"
SERIAL="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"

ONLY=""
while (( $# > 0 )); do
  case "$1" in
    --only) ONLY="$2"; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done
want() { [[ -z "$ONLY" || ",$ONLY," == *",$1,"* ]]; }

# 安全护栏：只允许清自己拥有的子目录
# 注意：logs/phase2/selftest/ 下还有 threshold-calibration/（check3 标定原始数据），
#       不能整目录 rm，只能逐个清本脚本自己的产物目录。
[[ "$ST" == "$ROOT/logs/phase2/selftest" ]] || { echo "FATAL: 拒绝操作 $ST" >&2; exit 1; }
for d in fixtures samples bench logs state steps; do rm -rf -- "$ST/$d"; done
rm -f -- "$ST/SUMMARY.md" "$ST/summary.tsv"
mkdir -p -- "$ST/fixtures" "$ST/samples" "$ST/bench" "$ST/logs" "$ST/state"

FIX="$ST/fixtures"; SAM="$ST/samples"; OUT="$ST/bench"; LOG="$ST/logs"; STA="$ST/state"
: > "$ST/summary.tsv"

PASS_N=0; FAIL_N=0
record() { # record <case> <期望> <实际> <结论>
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" | tee -a "$ST/summary.tsv" >/dev/null
  if [[ "$4" == PASS ]]; then PASS_N=$((PASS_N+1)); else FAIL_N=$((FAIL_N+1)); fi
  printf '%-28s %-42s %s\n' "$1" "$4" "$3"
}

reset_stub() { # reset_stub <plan-file>
  : > "$STA/calls.log"; echo 0 > "$STA/counter"; printf '%s\n' "$2" > "$STA/plan"
}

# ---------------------------------------------------------------------------
# 合成样本模板
# ---------------------------------------------------------------------------
mk_fixture() { # mk_fixture <outfile> <ts> <loadavg> [fresh:0|1]
  local out="$1" ts="$2" la="$3" fresh="${4:-0}"
  local fresh_ps="" fresh_top=""
  if [[ "$fresh" == "1" ]]; then
    fresh_ps="  9999    00:03 com.example.newapp"
    fresh_top="  9999 u0_a123      20   0 1.5G 120M  90M S  1.0   6.0   0:00.03 com.example.newapp"
  fi
  cat > "$out" <<EOF
META_TS $ts
META_UPTIME 1000.00
MEMINFO MemTotal 1974960
MEMINFO MemFree 120000
MEMINFO Cached 400000
MEMINFO SwapCached 30000
MEMINFO SwapTotal 786428
MEMINFO SwapFree 600000
MEMINFO Shmem 80000
MEMINFO Slab 70000
ZRAM mem_used_total 36000000
ZRAM orig_data_size 119943168
ZRAM compr_data_size 34094419
ZRAM disksize 805306368
VMSTAT pswpin 11000
VMSTAT pswpout 50873
VMSTAT pgsteal_kswapd_high 724970
VMSTAT pgscan_kswapd_high 879746
VMSTAT nr_free_pages 29675
VMSTAT nr_file_pages 108506
PROCS 205
LOADAVG1 $la
THERM_CPU 43000
BATT_LEVEL 17
BATT_TEMP 336
META_RESUMED foundation.e.blisslauncher/.features.launcher.LauncherActivity
META_SCREEN Awake
---PS---
   PID     ELAPSED NAME
     1    01:00:00 init
  8476    00:50:00 system_server
  8626    00:40:00 com.android.systemui
$fresh_ps
---PSS_TOP---
Total PSS by process:
  200000K: com.android.systemui (pid 8626)
  150000K: system_server (pid 8476)
---TOP---
Tasks: 205 total,   1 running, 204 sleeping,   0 stopped,   0 zombie
  Mem:  1974960K total,  1850000K used,   120000K free,   2224128 buffers
 Swap:   786428K total,   153988K used,   632440K free,   400928K cached
400%cpu  17%user   3%nice  27%sys 350%idle   3%iow   0%irq   0%sirq   0%host
   PID USER         PR  NI VIRT  RES  SHR S[%CPU] %MEM     TIME+ ARGS
  8476 system       18  -2 2.2G 246M 200M S  4.0  12.7   9:00.28 system_server
  8626 system       20   0 1.8G 180M 150M S  2.0   9.0   5:00.00 com.android.systemui
$fresh_top
EOF
}

mk_fixture "$FIX/clean-1.txt" 1800000000 1.10 0
mk_fixture "$FIX/clean-2.txt" 1800000015 1.12 0
mk_fixture "$FIX/clean-3.txt" 1800000030 1.09 0

mk_fixture "$FIX/dirty25-1.txt" 1800000000 1.00 1
mk_fixture "$FIX/dirty25-2.txt" 1800000015 2.50 1
mk_fixture "$FIX/dirty25-3.txt" 1800000030 1.10 1

# 真机样本：直接引用当时落盘的 raw round（原样，不改一个字节）
REAL_DIRTY=( "$ROOT/logs/phase2/bench/raw-20261128-002330/round1.txt"
             "$ROOT/logs/phase2/bench/raw-20261128-002330/round2.txt"
             "$ROOT/logs/phase2/bench/raw-20261128-002330/round3.txt" )
REAL_CLEAN=( "$ROOT/logs/phase2/bench/raw-20261128-003333/round1.txt"
             "$ROOT/logs/phase2/bench/raw-20261128-003333/round2.txt"
             "$ROOT/logs/phase2/bench/raw-20261128-003333/round3.txt" )

# ---------------------------------------------------------------------------
# 通用：用桩跑一次 benchmark.sh
# run_bench <case> <sample1> <sample2> <sample3>   -> 打印 exit code
# ---------------------------------------------------------------------------
run_bench() {
  local case="$1"; shift
  local plan; plan="$(printf '%s\n' "$1" "$2" "$3")"
  reset_stub "$case" "$plan"
  local rc=0
  ADB_BIN="$STUB" STUB_STATE="$STA" "$BENCH" \
    --label "selftest-$case" --rounds 3 --interval 0 --out "$OUT" \
    > "$LOG/$case.log" 2>&1 || rc=$?
  echo "$rc"
}

verdict_of() { # verdict_of <case>
  local gf; gf="$(ls -t "$OUT"/bench-selftest-"$1"-*.gate.txt 2>/dev/null | head -1)"
  [[ -n "$gf" ]] && awk '$1=="verdict"{print $2}' "$gf" || echo NA
}
reasons_of() {
  local rf; rf="$(ls -t "$OUT"/bench-selftest-"$1"-*.dirty-reasons.txt 2>/dev/null | head -1)"
  [[ -n "$rf" ]] && cat "$rf" || true
}
has_latest() { ls "$OUT"/bench-selftest-"$1"-latest.tsv >/dev/null 2>&1; }

# ===========================================================================
# A. 真机脏窗口重放（00:23:30 那次被 ncrust 污染的窗口）
#    期望：exit 2 / verdict DIRTY / 不写 latest / 留下 DIRTY + reasons + gate
#
#    注意：那份 raw 早于 META_RESUMED 字段加入采样脚本的时间点（00:31），
#    所以原样重放时 check1 只能报「无法读取」，点不出是哪个前台 App。
#    因此这里做两个变体：
#      A1 原样字节            -> 证明脏窗口会被拒
#      A2 同字节 + 补录前台    -> 让 check1 精确点名 ncrust
#         （补录值取自 00:32:15 真机实况日志，非杜撰；文件里注明）
# ===========================================================================
if want A; then
  # --- A1: 原样 ---
  plan="$(printf '%s\n' "${REAL_DIRTY[@]}")"
  reset_stub A1 "$plan"
  rc=0
  ADB_BIN="$STUB" STUB_STATE="$STA" "$BENCH" --label selftest-A1-real-dirty \
    --rounds 3 --interval 0 --out "$OUT" > "$LOG/A1.log" 2>&1 || rc=$?
  v="$(verdict_of A1-real-dirty)"; r1="$(reasons_of A1-real-dirty)"
  ok=1
  [[ "$rc" == "2" ]] || ok=0
  [[ "$v" == "DIRTY" ]] || ok=0
  has_latest A1-real-dirty && ok=0
  ls "$OUT"/bench-selftest-A1-real-dirty-*.DIRTY.tsv >/dev/null 2>&1 || ok=0
  ls "$OUT"/bench-selftest-A1-real-dirty-*.dirty-reasons.txt >/dev/null 2>&1 || ok=0
  [[ "$ok" == "1" ]] && record "A1 真机脏窗口重放(原样)" "exit 2 + DIRTY + 无 latest" "rc=$rc verdict=$v" PASS \
                     || record "A1 真机脏窗口重放(原样)" "exit 2 + DIRTY + 无 latest" "rc=$rc verdict=$v" FAIL
  printf '  A1 命中项:\n%s\n' "${r1:-  (无)}" >&2

  # --- A2: 同字节 + 补录当时前台 ---
  for n in 1 2 3; do
    awk '1; /^BATT_TEMP /{print "META_RESUMED com.takahashirinta.ncrust/.MainActivity"; print "META_SCREEN Awake"}' \
      "$ROOT/logs/phase2/bench/raw-20261128-002330/round$n.txt" > "$SAM/A2-round$n.txt"
  done
  plan="$(printf '%s\n' "$SAM/A2-round1.txt" "$SAM/A2-round2.txt" "$SAM/A2-round3.txt")"
  reset_stub A2 "$plan"
  rc=0
  ADB_BIN="$STUB" STUB_STATE="$STA" "$BENCH" --label selftest-A2-real-dirty-resumed \
    --rounds 3 --interval 0 --out "$OUT" > "$LOG/A2.log" 2>&1 || rc=$?
  v="$(verdict_of A2-real-dirty-resumed)"; r2="$(reasons_of A2-real-dirty-resumed)"
  ok=1; c1=0
  [[ "$rc" == "2" ]] || ok=0
  [[ "$v" == "DIRTY" ]] || ok=0
  has_latest A2-real-dirty-resumed && ok=0
  grep -q '前台非 launcher.*ncrust' <<< "$r2" && c1=1
  [[ "$c1" == "1" ]] || ok=0
  [[ "$ok" == "1" ]] && record "A2 真机脏窗口重放(补录前台)" "check1 点名 ncrust" "rc=$rc check1=$c1" PASS \
                     || record "A2 真机脏窗口重放(补录前台)" "check1 点名 ncrust" "rc=$rc check1=$c1" FAIL
  printf '  A2 命中项:\n%s\n\n' "${r2:-  (无)}" >&2
fi

# ===========================================================================
# B. 合成干净样本
#    期望：exit 0 / verdict CLEAN / 正常写 latest / 零命中
# ===========================================================================
if want B; then
  rc="$(run_bench B-clean-synth "$FIX/clean-1.txt" "$FIX/clean-2.txt" "$FIX/clean-3.txt")"
  v="$(verdict_of B-clean-synth)"; r="$(reasons_of B-clean-synth)"
  ok=1
  [[ "$rc" == "0" ]] || ok=0
  [[ "$v" == "CLEAN" ]] || ok=0
  has_latest B-clean-synth || ok=0
  [[ -z "$r" ]] || ok=0
  [[ "$ok" == "1" ]] && record "B 合成干净样本" "exit 0 + CLEAN + 写 latest" "rc=$rc verdict=$v" PASS \
                     || record "B 合成干净样本" "exit 0 + CLEAN + 写 latest" "rc=$rc verdict=$v" FAIL
fi

# ===========================================================================
# C. 合成样本精确命中 check2（窗口内新启动进程）+ check5（loadavg 波动）
#    期望：exit 2 / 只有 check2+check5 / 不误报 check1/3/4
# ===========================================================================
if want C; then
  rc="$(run_bench C-check25 "$FIX/dirty25-1.txt" "$FIX/dirty25-2.txt" "$FIX/dirty25-3.txt")"
  v="$(verdict_of C-check25)"; r="$(reasons_of C-check25)"
  c2=0; c5=0; other=0
  grep -q '^check2:' <<< "$r" && c2=1
  grep -q '^check5:' <<< "$r" && c5=1
  grep -qE '^check(1|3|4):' <<< "$r" && other=1
  ok=1
  [[ "$rc" == "2" ]] || ok=0
  [[ "$v" == "DIRTY" ]] || ok=0
  [[ "$c2" == "1" ]] || ok=0
  [[ "$c5" == "1" ]] || ok=0
  [[ "$other" == "0" ]] || ok=0
  [[ "$ok" == "1" ]] && record "C 精确命中 check2+check5" "只有 check2/check5 命中" "rc=$rc c2=$c2 c5=$c5 其它=$other" PASS \
                     || record "C 精确命中 check2+check5" "只有 check2/check5 命中" "rc=$rc c2=$c2 c5=$c5 其它=$other" FAIL
  printf '  命中项:\n%s\n\n' "$r" >&2
fi

# ===========================================================================
# D. 真机干净窗口重放（00:33:33 那次通过门禁的窗口）
#    期望：exit 0 / CLEAN —— 证明门禁不会把正常窗口误杀
# ===========================================================================
if want D; then
  rc="$(run_bench D-real-clean "${REAL_CLEAN[0]}" "${REAL_CLEAN[1]}" "${REAL_CLEAN[2]}")"
  v="$(verdict_of D-real-clean)"; r="$(reasons_of D-real-clean)"
  ok=1
  [[ "$rc" == "0" ]] || ok=0
  [[ "$v" == "CLEAN" ]] || ok=0
  has_latest D-real-clean || ok=0
  [[ "$ok" == "1" ]] && record "D 真机干净窗口重放" "exit 0 + CLEAN" "rc=$rc verdict=$v" PASS \
                     || record "D 真机干净窗口重放" "exit 0 + CLEAN" "rc=$rc verdict=$v" FAIL
  [[ -n "$r" ]] && printf '  误杀项:\n%s\n\n' "$r" >&2
fi

# ===========================================================================
# E. clean-step.sh 全链路：等不到干净窗口
#    期望：exit 3 / 报告落盘 / 从未调用 pm disable-user（包状态不变）
# ===========================================================================
if want E; then
  if ! grep -q -- '--step-dir' "$CLEAN"; then
    record "E 等不到干净窗口" "exit 3 + 报告落盘 + 未改包状态" "跳过：clean-step.sh 尚无 --step-dir" SKIP
  else
    plan="$(printf '%s\n' "$FIX/dirty25-1.txt")"
    reset_stub E "$plan"
    rc=0
    ADB_BIN="$STUB" STUB_STATE="$STA" "$CLEAN" \
      --id selftest-idle-timeout --pkg com.example.selftest.fake \
      --enable-first --rounds 1 --settle 1 --attempts 1 --idle-max 4 \
      --step-dir "$ST/steps" --bench-dir "$OUT" \
      > "$LOG/E.log" 2>&1 || rc=$?
    rep="$(ls -t "$ST/steps"/selftest-idle-timeout-*.md 2>/dev/null | head -1)"
    # 注意：grep -c 无匹配时返回码非 0，直接接 `|| echo 0` 会让变量变成两行
    dis="$(grep -c 'pm disable-user' "$STA/calls.log" 2>/dev/null || true)"
    dis="${dis:-0}"; dis="${dis%%$'\n'*}"
    ok=1
    [[ "$rc" == "3" ]] || ok=0
    [[ -n "$rep" && -s "$rep" ]] || ok=0
    [[ "$dis" == "0" ]] || ok=0
    [[ "$ok" == "1" ]] && record "E 等不到干净窗口" "exit 3 + 报告 + 未 disable" "rc=$rc report=$(basename "${rep:-无}") disable调用=$dis" PASS \
                       || record "E 等不到干净窗口" "exit 3 + 报告 + 未 disable" "rc=$rc report=$(basename "${rep:-无}") disable调用=$dis" FAIL
  fi
fi

# ---------------------------------------------------------------------------
echo
echo "PASS=$PASS_N FAIL=$FAIL_N"
[[ -f "$ST/SUMMARY.md" ]] || : > "$ST/SUMMARY.md"
{
  echo "# Phase 2 门禁自测归档"
  echo
  echo "生成时间: $(date -Is)"
  echo "方式: adb 桩（\`scripts/selftest/adb\`），**不接触真机**"
  echo
  echo '| case | 期望 | 实际 | 结论 |'
  echo '|---|---|---|---|'
  awk -F'\t' '{printf "| %s | %s | %s | %s |\n",$1,$2,$3,$4}' "$ST/summary.tsv"
  echo
  echo "文件:"
  echo '- `bench/` 每个 case 的 `*.tsv`、`*.DIRTY.tsv`、`*.dirty-reasons.txt`、`*.gate.txt`'
  echo '- `logs/` 每个 case 的完整运行日志'
  echo '- `samples`/`fixtures` 喂进去的样本原文'
} > "$ST/SUMMARY.md"

[[ "$FAIL_N" == "0" ]] && exit 0 || exit 1
