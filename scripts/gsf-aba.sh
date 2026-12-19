#!/usr/bin/env bash
# =============================================================================
# gsf A/B/A 反向验证（check6 + MemAvailable 口径）
#
# 目的：证明「停用 com.google.android.gsf 带来的内存差异」是可逆的，
#       而不是窗口间漂移。A=停用，B=启用，A=再次停用。
#
# 判读规则（写死，避免事后凑）：
#   - a1 与 a2 的 derived.mem_avail_kb 中位差 应 < 噪声阈值（3 MB = 3072 kB）
#     => 同一状态两次测量自洽
#   - (a1+a2)/2 与 b 的中位差 > 3072 kB 才算「收益可逆且可信」
#   - 否则写「无可测收益」
#
# 每个 phase 最多 3 次尝试，全部 DIRTY 就停下报告（不硬测）。
# 结束状态：gsf 恢复为 **停用**（与进入时一致）。
# =============================================================================
set -uo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
BENCH="$PROJECT_ROOT/scripts/benchmark.sh"
OUTDIR="$PROJECT_ROOT/logs/phase2/bench"
STEPDIR="$PROJECT_ROOT/logs/phase2/steps"
LOGF="$STEPDIR/_gsf-aba.log"
PKG="com.google.android.gsf"
NOISE_KB=3072

mkdir -p "$STEPDIR"
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$LOGF" >&2; }
sh() { timeout 120 "$ADB_BIN" -s "$SERIAL" shell "$*" | tr -d '\r'; }

disabled_state() {
  sh "pm list packages -d" | grep -qx "package:$PKG" && echo disabled || echo enabled
}

# measure <label> -> 0 clean / 2 gave up after retries / other fatal
measure() {
  local label="$1" try rc
  for try in 1 2 3; do
    log "measure $label attempt $try"
    "$BENCH" --label "$label" --wait-idle --wait-idle-max 900 --out "$OUTDIR" >>"$LOGF" 2>&1
    rc=$?
    case "$rc" in
      0) log "measure $label CLEAN"; return 0 ;;
      2) log "measure $label attempt $try DIRTY，重来" ;;
      3) log "FATAL: $label attempt $try 等不到干净窗口（--wait-idle 超时）"; return 3 ;;
      *) log "FATAL: $label attempt $try 异常退出 rc=$rc"; return "$rc" ;;
    esac
  done
  log "FATAL: $label 连续 3 次 DIRTY"
  return 2
}

med() { # med <label> <metric>
  awk -F'\t' -v k="$2" '$1==k{print $NF; exit}' "$OUTDIR/bench-$1-latest.tsv" 2>/dev/null
}

verify_pkg_state() {
  local want="$1" got
  got="$(disabled_state)"
  [[ "$got" == "$want" ]] || { log "FATAL: $PKG 期望 $want 实际 $got"; return 1; }
  log "状态确认: $PKG = $got"
}

ROLLBACK_ON_FAIL=1
rollback() {
  (( ROLLBACK_ON_FAIL )) || return 0
  log "回滚: 确保 $PKG 处于停用状态"
  sh "pm disable-user --user 0 $PKG" >/dev/null 2>&1 || true
}

trap 'rc=$?; if (( rc != 0 )); then rollback; fi' EXIT

log "===== gsf A/B/A 开始 ====="
verify_pkg_state disabled || exit 1

# ---- A1：停用态 ----
measure gsf-aba-a1 || exit 1

# ---- B：启用态 ----
log "pm enable $PKG"
sh "pm enable $PKG" >/dev/null 2>&1 || { log "FATAL: pm enable 失败"; exit 1; }
verify_pkg_state enabled || exit 1
log "启用后观察 30s，让进程真正起来"
sleep 30
measure gsf-aba-b || exit 1

# ---- A2：再次停用 ----
log "pm disable-user --user 0 $PKG"
sh "pm disable-user --user 0 $PKG" >/dev/null 2>&1 || { log "FATAL: pm disable 失败"; exit 1; }
verify_pkg_state disabled || exit 1
log "停用后观察 30s"
sleep 30
measure gsf-aba-a2 || exit 1

# ---- 判读 ----
a1="$(med gsf-aba-a1 derived.mem_avail_kb)"; a2="$(med gsf-aba-a2 derived.mem_avail_kb)"
b="$(med gsf-aba-b derived.mem_avail_kb)"
a1f="$(med gsf-aba-a1 mem.MemFree)"; a2f="$(med gsf-aba-a2 mem.MemFree)"
bf="$(med gsf-aba-b mem.MemFree)"
a1p="$(med gsf-aba-a1 procs)"; a2p="$(med gsf-aba-a2 procs)"; bp="$(med gsf-aba-b procs)"
a1z="$(med gsf-aba-a1 zram.mem_used_total)"; a2z="$(med gsf-aba-a2 zram.mem_used_total)"; bz="$(med gsf-aba-b zram.mem_used_total)"

report="$STEPDIR/gsf-aba-$(date +%Y%m%d-%H%M%S).md"
{
  echo "# gsf A/B/A 反向验证"
  echo
  echo "- 时间: $(date -Is)"
  echo "- 设备: $SERIAL"
  echo "- 口径: derived.mem_avail_kb（$(awk -F'\t' '$1=="derived.mem_avail_src"{print $2; exit}' "$OUTDIR/bench-gsf-aba-a1-latest.tsv")），三段均过 6 项门禁"
  echo "- A=停用, B=启用, A=再次停用；结束状态: 停用"
  echo
  echo "| 阶段 | mem_avail (kB, 中位) | MemFree (kB) | procs | zram used (B) |"
  echo "|---|---|---|---|---|"
  echo "| A1 停用 | $a1 | $a1f | $a1p | $a1z |"
  echo "| B  启用 | $b | $bf | $bp | $bz |"
  echo "| A2 停用 | $a2 | $a2f | $a2p | $a2z |"
  echo
  rep="$(awk -v a1="${a1:-0}" -v a2="${a2:-0}" -v b="${b:-0}" -v n="$NOISE_KB" 'BEGIN{
      if(!a1||!a2||!b){print "NA"; exit}
      dr = (a1<a2) ? a2-a1 : a1-a2
      m  = (a1+a2)/2
      db = b-m
      printf "%.0f|%.0f|%.0f", dr, m, db
    }')"
  IFS='|' read -r drift midpoint delta <<<"$rep"
  echo "- A1 与 A2 漂移: ${drift} kB（阈值 ${NOISE_KB}）"
  echo "- (A1+A2)/2 = ${midpoint} kB；B − 该值 = ${delta} kB"
  echo
  if [[ "$rep" == "NA" ]]; then
    echo "**结论：数据不全，无法判读。**"
  else
    if awk -v d="$drift" -v n="$NOISE_KB" 'BEGIN{exit !(d<n)}'; then
      if awk -v d="$delta" -v n="$NOISE_KB" 'BEGIN{exit !(d>n)}'; then
        echo "**结论：收益可逆且可信。** 同一状态两次测量自洽（漂移 ${drift} kB < ${NOISE_KB}），启用态比停用态少 ${delta} kB 可用内存。"
      elif awk -v d="$delta" -v n="$NOISE_KB" 'BEGIN{d=(d<0)?-d:d; exit !(d>n)}'; then
        echo "**结论：反向成立 —— 启用态反而多 ${delta#-} kB。** 停用无收益，需重新审视。"
      else
        echo "**结论：无可测收益。** 同一状态自洽，但启用/停用差值 ${delta} kB 在 ±${NOISE_KB} kB 噪声内。"
      fi
    else
      echo "**结论：不可判读。** 同一状态两次测量漂移 ${drift} kB ≥ ${NOISE_KB}，说明窗口间漂移比效应还大。"
    fi
  fi
} > "$report"

log "报告: $report"
log "===== gsf A/B/A 结束 ====="
sed -n '1,40p' "$report"
exit 0
