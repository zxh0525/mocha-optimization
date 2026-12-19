#!/usr/bin/env bash
# =============================================================================
# Phase 2 P0 收尾链：gsf 重测 -> vending -> droidguard -> p0-complete 锚点
#
# 任一项非 0 退出就停，不跳过继续。每项都走 clean-step.sh（门禁 + 脏窗口重来）。
# 日志：logs/phase2/steps/_chain.log
# =============================================================================
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CHAIN_LOG="$ROOT/logs/phase2/steps/_chain.log"
STEP_DIR="$ROOT/logs/phase2/steps"
BENCH_DIR="$ROOT/logs/phase2/bench"
mkdir -p -- "$STEP_DIR" "$BENCH_DIR"
: > "$CHAIN_LOG"

say() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$CHAIN_LOG" >&2; }

run_step() { # run_step <id> <pkg> [extra args...]
  local id="$1" pkg="$2"; shift 2
  say "=== 开始 $id ($pkg) ==="
  local rc=0
  "$ROOT/scripts/clean-step.sh" --id "$id" --pkg "$pkg" \
    --rounds 3 --settle 30 --attempts 3 --idle-max 900 "$@" >> "$CHAIN_LOG" 2>&1 || rc=$?
  say "=== $id 结束 rc=$rc ==="
  if (( rc != 0 )); then
    say "!!! $id 未通过（rc=$rc），链条停止，不跳过继续"
    return 1
  fi
  return 0
}

# 1. gsf 重测（上次 3 次 attempt 全被 check3 误杀；阈值已标定为 7.0%）
#    用 --enable-first 保证 before 是真 before（上一次链条结尾已 enable，这里再确认一次）
run_step "gms-gsf-clean" "com.google.android.gsf" --enable-first \
  --note "重测：先前 3 次 attempt 被 check3 绝对阈值 3% 误杀，已标定为本机实测 7.0%" \
  || exit 1

# 2. FakeStore 假商店
run_step "gms-vending" "com.android.vending" --enable-first \
  --note "microG 套壳的假商店（/system/priv-app/FakeStore）" \
  || exit 1

# 3. microG DroidGuard
run_step "microg-droidguard" "org.microg.gms.droidguard" --enable-first \
  --note "microG 套壳的 DroidGuard（/system/priv-app/DroidGuard）" \
  || exit 1

# 4. P0 锚点基准（必须过门禁）
say "=== 开始 p0-complete 锚点基准 ==="
rc=0
"$ROOT/scripts/benchmark.sh" --label "p0-complete" --rounds 3 --interval 15 \
  --wait-idle --wait-idle-max 900 --out "$BENCH_DIR" >> "$CHAIN_LOG" 2>&1 || rc=$?
say "=== p0-complete 结束 rc=$rc ==="
if (( rc != 0 )); then
  say "!!! p0-complete 未取得干净窗口（rc=$rc），链条停止"
  exit 1
fi

say "=== 链条全部完成 ==="
