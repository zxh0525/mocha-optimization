#!/usr/bin/env bash
# =============================================================================
# repartition-16gb-reviewed.sh
# 小米平板 1 (mocha, 16GB, Tegra124 K1)  —  16GB 重分区（经审查版）
#
# 与开发者原脚本 ORIGINAL-repartition16.sh-UNREVIEWED 的区别：
#   1. 全部边界用【显式扇区号】，不依赖 parted 的 MB/GB 十进制语义
#   2. 终点不越界（last_usable = 30773247，不侵占备份 GPT）
#   3. set -euo pipefail + 每步显式校验，失败立即中止
#   4. 写盘前必做 sgdisk --pretend 干跑，并逐项比对结果
#   5. 写盘前备份 GPT（唯一可回滚的分区表副本）
#   6. 写盘后强制重启回 Recovery，再核对分区节点与 by-name 映射
#   7. AP1(5MiB) 用 1KiB 块格式化，避免 4KiB 块下建不出日志
#   8. 保留 p1..p25 的名称/typecode/分区GUID/磁盘GUID，不做无谓改动
#   9. --resize-table=128：把 GPT 条目数组改为标准 128 条（32 扇区整除）。
#      原表 29 条 = 3712 B = 7.25 扇区，sgdisk 写备份表时按 floor 只留 7 扇区，
#      最后一条 p29 被备份表头覆盖 —— 这正是本机备份 GPT 原本就损坏的根因。
#      改 128 条后备份数组 = 16384 B = 32 扇区，布局精确，备份表可自洽。
#
# 用法：
#   ./repartition-16gb-reviewed.sh --dry-run   只做全部只读检查与干跑，不写盘
#   ./repartition-16gb-reviewed.sh             实际执行（含写盘，需已获用户确认）
#
# 破坏性：会清除 p26(APP/system) p27(AP1) p28(CAC) p29(UDA/data) 全部内容。
# =============================================================================
set -euo pipefail

# ------------------------------------------------------------------ 配置
SERIAL="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"                 # 目标设备序列号
DEV="/dev/block/mmcblk0"          # 目标设备
BY_NAME="/dev/block/platform/sdhci-tegra.3/by-name"
EXPECT_SECTORS=30777344          # 实测 /sys/block/mmcblk0/size（15,757,760,128 B）
EXPECT_MODEL="mocha"
EXPECT_TWRP_PREFIX="3.4"          # 已确认的 TWRP 版本前缀

# ROM 需要的 APP 最小字节数（来自 ROM 内 ext4 superblock：732672 块 × 4096）
REQUIRED_APP_BYTES=3001024512

# 目标布局（扇区，闭区间）
APP_START=524288;  APP_END=6815743     # 6291456 扇区 = 3.000 GiB
AP1_START=6815744; AP1_END=6825983     #  10240 扇区 = 5.0 MiB
CAC_START=6825984; CAC_END=7649279     # 823296 扇区 = 402.0 MiB
UDA_START=7649280; UDA_END=30773247    # 23123968 扇区 = 11.026 GiB

LAST_USABLE=30773247                  # GPT 头中的 last usable sector

# 原分区 GUID（写回以完全复刻现状元数据）
GUID_APP="d2f07897-3473-4d61-ab03-51c15a35dd9d"
GUID_AP1="63346e96-e539-425e-80e6-331b320725f9"
GUID_CAC="243a737a-01c5-32f3-bea2-8af75e39432a"
GUID_UDA="abd9ced1-0a50-4d5c-ff11-b12adeee97c1"
DISK_GUID_EXPECT="FF293EB3-70DC-5055-70ED-EED51CBED4D8"

WORKDIR="${WORKDIR:-$HOME/mipad1-upgrade}"
ART="$WORKDIR/artifacts"
DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

# ------------------------------------------------------------------ 工具
ts() { date '+%Y-%m-%d %H:%M:%S'; }
log()  { printf '[%s] %s\n' "$(ts)" "$*"; }
step() { printf '\n[%s] ===== %s =====\n' "$(ts)" "$*"; }
die()  { printf '[%s] *** 中止: %s\n' "$(ts)" "$*" >&2; exit 1; }

sh_() { adb shell "$@"; }   # 远端命令，退出码透传

# 从 sgdisk --print 输出里取某分区： 起始 结束 名称
sg_field() {  # $1=partnum $2=field(2=start,3=end,6=name)
  adb shell sgdisk --print "$DEV" 2>/dev/null \
    | tr -d '\r' \
    | awk -v n="$1" -v f="$2" '$1==n { print ($f=="6" ? $NF : $f) }'
}

# ------------------------------------------------------------------ 阶段 B0 前置
step "B0 前置检查"

adb start-server >/dev/null 2>&1 || true
STATE=$(adb get-state 2>/dev/null || echo none)
case "$STATE" in
  device|recovery) : ;;
  *) die "设备不在可用的 adb 状态（当前: $STATE）。请确认已进入 TWRP Recovery 并连好 USB。" ;;
esac
log "adb 状态: $STATE"

DEVS=$(adb devices | awk 'NR>1 && ($2=="device" || $2=="recovery") {print $1}')
[[ "$DEVS" == "$SERIAL" ]] || die "设备序列号不符：期望 $SERIAL，实际 [$(echo "$DEVS" | tr '\n' ' ')]"

DEV_MODEL=$(sh_ getprop ro.product.device | tr -d '\r')
[[ "$DEV_MODEL" == "$EXPECT_MODEL" ]] || die "设备型号不是 $EXPECT_MODEL，实际 $DEV_MODEL"
log "ro.product.device = $DEV_MODEL"

TWRP_VER=$(sh_ getprop ro.twrp.version | tr -d '\r')
[[ "$TWRP_VER" == "$EXPECT_TWRP_PREFIX"* ]] || die "TWRP 版本不是 $EXPECT_TWRP_PREFIX.x，实际 $TWRP_VER"
log "TWRP = $TWRP_VER"

for t in sgdisk mke2fs e2fsck blkid; do
  sh_ "command -v $t" >/dev/null 2>&1 || die "设备缺少工具: $t"
done
log "工具齐备: sgdisk mke2fs e2fsck blkid"

# 容量判定：三条独立来源必须一致
S_SYSFS=$(sh_ cat /sys/block/mmcblk0/size | tr -d '\r')
S_PART=$(sh_ "cat /proc/partitions | awk '\$4==\"mmcblk0\"{print \$3}'" | tr -d '\r')
S_SGD=$(sh_ "sgdisk --print $DEV 2>/dev/null | awk '/^Disk /{print \$3; exit}'" | tr -d '\r')
log "容量: sysfs=$S_SYSFS  /proc/partitions(1KiB块)=$S_PART  sgdisk=$S_SGD"
[[ "$S_SYSFS" == "$EXPECT_SECTORS" ]] || die "sysfs 容量 $S_SYSFS != 期望 $EXPECT_SECTORS —— 设备不是本工单的那台"
[[ "$S_PART" == "$((EXPECT_SECTORS / 2))" ]] || die "/proc/partitions 容量 $S_PART != 期望 $((EXPECT_SECTORS / 2)) 个 1KiB 块"
[[ "$S_SGD" == "$EXPECT_SECTORS" ]] || die "sgdisk 容量 $S_SGD != $EXPECT_SECTORS"
log "✅ 容量三方一致：$EXPECT_SECTORS 扇区 = $((EXPECT_SECTORS * 512)) B"

# GPT 完整性
LOG=$(sh_ "sgdisk --verify $DEV 2>&1" | tr -d '\r')
if grep -q "backup partition table is invalid" <<<"$LOG"; then
  log "⚠️  检测到【备份 GPT CRC 无效】（已知状态）。主表将在本次写入时一并重建。"
else
  log "备份 GPT 校验通过"
fi

# 布局自检：APP 必须够大且全部对齐、不越界
APP_BYTES=$(( (APP_END - APP_START + 1) * 512 ))
(( APP_BYTES >= REQUIRED_APP_BYTES )) || die "APP 容量 $APP_BYTES < ROM 需求 $REQUIRED_APP_BYTES"
(( UDA_END == LAST_USABLE )) || die "UDA 终点 $UDA_END != last_usable $LAST_USABLE"
for s in $APP_START $AP1_START $CAC_START $UDA_START; do
  (( s % 2048 == 0 )) || die "起点 $s 未按 1 MiB 对齐"
done
for e in $APP_END $AP1_END $CAC_END $UDA_END; do
  (( (e + 1) % 2048 == 0 )) || die "终点 $e+1 未按 1 MiB 对齐"
done
log "✅ 布局自检通过：APP=$APP_BYTES B (需求 $REQUIRED_APP_BYTES B, 余量 $((APP_BYTES - REQUIRED_APP_BYTES)) B)"

# 记录写盘前 p1..p25 基线（用于写盘后比对，确保固件区没被动过）
BASELINE=$(mktemp)
adb shell sgdisk --print "$DEV" 2>/dev/null | tr -d '\r' \
  | awk '$1 ~ /^[0-9]+$/ && $1+0 <= 25 { printf "%s %s %s %s\n", $1, $2, $3, $NF }' > "$BASELINE"
[[ $(wc -l < "$BASELINE") -eq 25 ]] || die "p1..p25 基线不完整（$(wc -l < "$BASELINE") 行）"
log "已记录 p1..p25 基线（$(wc -l < "$BASELINE") 行）"

# ------------------------------------------------------------------ 阶段 B1 备份
step "B1 备份 GPT（唯一可回滚副本）"
mkdir -p "$ART"
REMOTE_BAK="/tmp/gpt-backup-pre-repartition.bin"
sh_ "rm -f $REMOTE_BAK"
sh_ "sgdisk --backup=$REMOTE_BAK $DEV" >/dev/null
adb pull "$REMOTE_BAK" "$ART/gpt-primary-backup.bin" >/dev/null
[[ -s "$ART/gpt-primary-backup.bin" ]] || die "GPT 备份拉取失败"
log "✅ GPT 备份: $ART/gpt-primary-backup.bin ($(stat -c%s "$ART/gpt-primary-backup.bin") B)"
sha256sum "$ART/gpt-primary-backup.bin" | tee "$ART/gpt-primary-backup.bin.sha256"

# ------------------------------------------------------------------ 阶段 B2 干跑
step "B2 sgdisk --pretend 干跑并逐项比对"

build_cmd() {  # $1 = 额外选项（如 "--pretend"），命令串始终以 sgdisk 开头
  printf '%s' "sgdisk ${1:-} \
    --resize-table=128 \
    --delete=26 --delete=27 --delete=28 --delete=29 \
    --new=26:${APP_START}:${APP_END} \
    --new=27:${AP1_START}:${AP1_END} \
    --new=28:${CAC_START}:${CAC_END} \
    --new=29:${UDA_START}:${UDA_END} \
    --change-name=26:APP --change-name=27:AP1 --change-name=28:CAC --change-name=29:UDA \
    --typecode=26:0700 --typecode=27:0700 --typecode=28:0700 --typecode=29:0700 \
    --partition-guid=26:${GUID_APP} \
    --partition-guid=27:${GUID_AP1} \
    --partition-guid=28:${GUID_CAC} \
    --partition-guid=29:${GUID_UDA} \
    $DEV"
}

DRY_OUT=$(sh_ "$(build_cmd --pretend) --print" | tr -d '\r' || true)
if ! grep -q "APP" <<<"$DRY_OUT"; then die "干跑未产出分区表输出：$DRY_OUT"; fi

check_row() { # $1=partnum $2=start $3=end $4=name
  local row s e n
  row=$(awk -v n="$1" '$1==n' <<<"$DRY_OUT")
  [[ -n "$row" ]] || die "干跑输出缺少分区 $1"
  s=$(awk '{print $2}' <<<"$row"); e=$(awk '{print $3}' <<<"$row"); n=$(awk '{print $NF}' <<<"$row")
  [[ "$s" == "$2" ]] || die "干跑 p$1 起点 $s != 期望 $2"
  [[ "$e" == "$3" ]] || die "干跑 p$1 终点 $e != 期望 $3"
  [[ "$n" == "$4" ]] || die "干跑 p$1 名称 $n != 期望 $4"
  log "  ✅ p$1 $n  $s..$e"
}
check_row 26 "$APP_START" "$APP_END" APP
check_row 27 "$AP1_START" "$AP1_END" AP1
check_row 28 "$CAC_START" "$CAC_END" CAC
check_row 29 "$UDA_START" "$UDA_END" UDA

# 干跑后的 p1..p25 必须与基线一致
DRY_BASE=$(mktemp)
awk '$1 ~ /^[0-9]+$/ && $1+0 <= 25 { printf "%s %s %s %s\n", $1, $2, $3, $NF }' <<<"$DRY_OUT" > "$DRY_BASE"
diff -u "$BASELINE" "$DRY_BASE" >/dev/null || { diff -u "$BASELINE" "$DRY_BASE" || true; die "干跑会改动 p1..p25，拒绝执行"; }
log "✅ p1..p25 在干跑中保持不变"
rm -f "$DRY_BASE"

if (( DRY_RUN )); then
  step "DRY-RUN 结束：全部只读检查通过，未做任何写盘操作"
  exit 0
fi

# ------------------------------------------------------------------ 阶段 B3 写入
step "B3 写入新分区表（此步开始产生不可逆变更）"
log "命令: $(build_cmd)"
sh_ "$(build_cmd)" >/dev/null
log "sgdisk 已返回，检查结果…"

# ------------------------------------------------------------------ 阶段 B4 回读校验
step "B4 回读分区表并校验"
POST=$(adb shell sgdisk --print "$DEV" 2>/dev/null | tr -d '\r')

check_post() {
  local num=$1 s=$2 e=$3 n=$4
  local row ps pe pn
  row=$(awk -v x="$num" '$1==x' <<<"$POST")
  [[ -n "$row" ]] || die "回读缺少 p$num"
  ps=$(awk '{print $2}' <<<"$row"); pe=$(awk '{print $3}' <<<"$row"); pn=$(awk '{print $NF}' <<<"$row")
  [[ "$ps" == "$s" ]] || die "回读 p$num 起点 $ps != $s"
  [[ "$pe" == "$e" ]] || die "回读 p$num 终点 $pe != $e"
  [[ "$pn" == "$n" ]] || die "回读 p$num 名称 $pn != $n"
  log "  ✅ p$num $pn  $ps..$pe"
}
check_post 26 "$APP_START" "$APP_END" APP
check_post 27 "$AP1_START" "$AP1_END" AP1
check_post 28 "$CAC_START" "$CAC_END" CAC
check_post 29 "$UDA_START" "$UDA_END" UDA

POST_BASE=$(mktemp)
awk '$1 ~ /^[0-9]+$/ && $1+0 <= 25 { printf "%s %s %s %s\n", $1, $2, $3, $NF }' <<<"$POST" > "$POST_BASE"
diff -u "$BASELINE" "$POST_BASE" >/dev/null || { diff -u "$BASELINE" "$POST_BASE" || true; die "p1..p25 被改动了"; }
log "✅ p1..p25 与基线完全一致"

DISK_GUID=$(grep -o 'Disk identifier (GUID): [0-9A-F-]*' <<<"$POST" | awk '{print $4}')
[[ "$DISK_GUID" == "$DISK_GUID_EXPECT" ]] || die "磁盘 GUID 变了: $DISK_GUID"
log "✅ 磁盘 GUID 未变: $DISK_GUID"

VERIFY=$(sh_ "sgdisk --verify $DEV 2>&1" | tr -d '\r')
grep -qi "no problems found\|Identified 0 problems" <<<"$VERIFY" \
  && log "✅ sgdisk --verify: $(grep -i -m1 'no problems found' <<<"$VERIFY")" \
  || { log "$VERIFY"; die "sgdisk --verify 仍报问题 —— 用备份回滚: sgdisk --load-backup=/tmp/gpt-backup-pre-repartition.bin $DEV"; }
rm -f "$BASELINE"

# ------------------------------------------------------------------ 阶段 B5 重启
step "B5 重启回 Recovery（kernel 需重建分区表与设备节点）"
log "提示：重启期间请勿拔 USB。"
sh_ "reboot recovery" || true
for i in $(seq 1 120); do
  sleep 3
  if [[ "$(adb get-state 2>/dev/null || echo none)" == "device" ]] \
     && [[ "$(sh_ getprop ro.twrp.version 2>/dev/null | tr -d '\r')" == "$EXPECT_TWRP_PREFIX"* ]]; then
    log "✅ 已回到 TWRP Recovery（等待 $((i*3)) 秒）"; break
  fi
  [[ $i -eq 120 ]] && die "360 秒内未回到 TWRP Recovery —— 停止，勿继续操作"
done

# ------------------------------------------------------------------ 阶段 B6 节点校验
step "B6 分区节点与 by-name 映射校验"
for pair in "26:$((APP_END-APP_START+1))" "27:$((AP1_END-AP1_START+1))" "28:$((CAC_END-CAC_START+1))" "29:$((UDA_END-UDA_START+1))"; do
  n=${pair%%:*}; want=${pair##*:}
  got=$(sh_ "cat /sys/block/mmcblk0/mmcblk0p$n/size" | tr -d '\r')
  [[ "$got" == "$want" ]] || die "p$n 节点大小 $got != 期望 $want（内核未重建分区表？）"
  log "  ✅ mmcblk0p$n size=$got 扇区"
done
for nm in APP AP1 CAC UDA; do
  tgt=$(sh_ "readlink -f $BY_NAME/$nm" | tr -d '\r')
  [[ -n "$tgt" ]] || die "by-name/$nm 失效"
  log "  ✅ by-name/$nm -> $tgt"
done

# ------------------------------------------------------------------ 阶段 B7 格式化
step "B7 格式化（仅在全部校验通过后执行）"
fmt() { # $1=partnum $2=blocksize
  log "  mke2fs -b $2 -T ext4 /dev/block/mmcblk0p$1"
  sh_ "mke2fs -b $2 -T ext4 /dev/block/mmcblk0p$1" 2>&1 | tr -d '\r' | sed 's/^/     /'
  sh_ "sync"
}
fmt 26 4096     # system：与 ROM 的 ext4 块大小一致
fmt 27 1024     # system1：仅 5 MiB，1KiB 块才放得下日志
fmt 28 4096     # cache
fmt 29 4096     # data

# ------------------------------------------------------------------ 阶段 B8 最终校验
step "B8 格式化结果校验"
for n in 26 27 28 29; do
  t=$(sh_ "blkid /dev/block/mmcblk0p$n | sed -n 's/.*\(TYPE=\"[^\"]*\"\).*/\1/p'" | tr -d '\r')
  [[ "$t" == 'TYPE="ext4"' ]] || die "p$n 文件系统类型 '$t' 不是 ext4"
  log "  ✅ p$n $t"
done
for n in 26 28 29; do
  sh_ "e2fsck -fn /dev/block/mmcblk0p$n" 2>&1 | tr -d '\r' | sed 's/^/     /' | tail -3
  rc=$(sh_ "e2fsck -fn /dev/block/mmcblk0p$n >/dev/null 2>&1; echo \$?")
  [[ "$rc" == "0" || "$rc" == "1" ]] || die "p$n e2fsck 返回 $rc（>1 表示文件系统有错）"
  log "  ✅ p$n e2fsck 正常（rc=$rc）"
done

step "完成"
cat <<EOF
新分区布局已生效：
  p26 APP  ${APP_START}..${APP_END}   $(( (APP_END-APP_START+1)*512 )) B  (ROM 需要 >= ${REQUIRED_APP_BYTES} B)
  p27 AP1  ${AP1_START}..${AP1_END}   $(( (AP1_END-AP1_START+1)*512 )) B
  p28 CAC  ${CAC_START}..${CAC_END}   $(( (CAC_END-CAC_START+1)*512 )) B
  p29 UDA  ${UDA_START}..${UDA_END}   $(( (UDA_END-UDA_START+1)*512 )) B

下一步（阶段 C）：
  1. TWRP 里 Wipe -> Dalvik/Cache
  2. adb sideload e-2.3-r-20261004-UNOFFICIAL-mocha.zip
  3. 盯住安装日志，出现 "E1001" 即停止
  4. Reboot -> System
EOF
