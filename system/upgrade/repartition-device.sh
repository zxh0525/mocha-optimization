#!/system/bin/sh
# =============================================================================
# mocha (Xiaomi Mi Pad 1, 16GB) repartition - DEVICE-SIDE script (runs in TWRP).
#
# Do NOT run this inside Android. The host wrappers push it to
# /tmp/mocha_repartition.sh and call one stage at a time:
#
#   sh /tmp/mocha_repartition.sh precheck   read-only checks + sgdisk --pretend
#                                            + GPT backup -> /tmp/mocha-gpt-backup.bin
#   sh /tmp/mocha_repartition.sh apply      write new GPT + readback verify
#                                            (no reboot / no format here; host reboots)
#   sh /tmp/mocha_repartition.sh post       after reboot back to TWRP: verify nodes
#                                            + format p26..p29 + verify ext4
#
# Result marker: /tmp/mocha-repart/result  ("OK <stage>" or "FAIL <stage>: ...")
# All messages are ASCII so Windows consoles do not garble them.
#
# Layout (sectors, inclusive) - identical to repartition-16gb-reviewed.sh:
#   p26 APP  524288..6815743    3.000 GiB   (system)
#   p27 AP1  6815744..6825983   5.0 MiB     (system1)
#   p28 CAC  6825984..7649279   402.0 MiB   (cache)
#   p29 UDA  7649280..30773247  11.026 GiB  (data)
# WARNING: clears p26..p29 (system + all user data).
# =============================================================================

DEV=/dev/block/mmcblk0
BY_NAME=/dev/block/platform/sdhci-tegra.3/by-name
EXPECT_SECTORS=30777344
EXPECT_MODEL=mocha
REQUIRED_APP_BYTES=3001024512

APP_START=524288;  APP_END=6815743
AP1_START=6815744; AP1_END=6825983
CAC_START=6825984; CAC_END=7649279
UDA_START=7649280; UDA_END=30773247
LAST_USABLE=30773247

GUID_APP="d2f07897-3473-4d61-ab03-51c15a35dd9d"
GUID_AP1="63346e96-e539-425e-80e6-331b320725f9"
GUID_CAC="243a737a-01c5-32f3-bea2-8af75e39432a"
GUID_UDA="abd9ced1-0a50-4d5c-ff11-b12adeee97c1"
DISK_GUID_EXPECT="FF293EB3-70DC-5055-70ED-EED51CBED4D8"

STATE=/tmp/mocha-repart
BAK=/tmp/mocha-gpt-backup.bin
STAGE="${1:-}"

mkdir -p "$STATE" 2>/dev/null

log() { echo "[$(date '+%H:%M:%S')] $*"; }

die() {
  echo "[$(date '+%H:%M:%S')] ERROR: $*" >&2
  echo "FAIL $STAGE: $*" > "$STATE/result"
  sync
  exit 1
}

ok() {
  echo "OK $STAGE" > "$STATE/result"
  log "=== stage $STAGE OK ==="
  exit 0
}

# ------------------------------------------------------------------ helpers
check_env() {
  TWRP_VER=$(getprop ro.twrp.version 2>/dev/null | tr -d '\r\n')
  [ -n "$TWRP_VER" ] || die "not running inside TWRP (ro.twrp.version is empty)"
  MODEL=$(getprop ro.product.device 2>/dev/null | tr -d '\r\n')
  [ "$MODEL" = "$EXPECT_MODEL" ] || die "ro.product.device is '$MODEL', expected '$EXPECT_MODEL' (wrong device?)"
  for t in sgdisk mke2fs e2fsck blkid getprop awk diff tr cat wc grep sed tail sha256sum readlink mkdir rm sync sleep; do
    command -v "$t" >/dev/null 2>&1 || die "TWRP is missing required tool: $t"
  done
  [ -b "$DEV" ] || die "block device $DEV not found"
  log "TWRP $TWRP_VER on $MODEL; tools OK"
}

get_table() {
  sgdisk --print "$DEV" 2>/dev/null | tr -d '\r'
}

check_capacity() {
  S_SYSFS=$(cat /sys/block/mmcblk0/size 2>/dev/null | tr -d '\r\n')
  S_PART=$(cat /proc/partitions 2>/dev/null | awk '$4=="mmcblk0"{print $3; exit}')
  S_SGD=$(sgdisk --print "$DEV" 2>/dev/null | tr -d '\r' | awk '/^Disk /{print $3; exit}')
  log "capacity: sysfs=$S_SYSFS  proc(1K blocks)=$S_PART  sgdisk=$S_SGD"
  [ "$S_SYSFS" = "$EXPECT_SECTORS" ] || die "sysfs capacity $S_SYSFS != $EXPECT_SECTORS (not a 16GB mocha?)"
  [ "$S_PART" = "$((EXPECT_SECTORS / 2))" ] || die "/proc/partitions blocks $S_PART != $((EXPECT_SECTORS / 2))"
  [ "$S_SGD" = "$EXPECT_SECTORS" ] || die "sgdisk capacity $S_SGD != $EXPECT_SECTORS"
  log "capacity OK: $EXPECT_SECTORS sectors ($((EXPECT_SECTORS * 512)) bytes)"
}

check_layout_constants() {
  APP_BYTES=$(( (APP_END - APP_START + 1) * 512 ))
  [ "$APP_BYTES" -ge "$REQUIRED_APP_BYTES" ] || die "APP size $APP_BYTES < required $REQUIRED_APP_BYTES"
  [ "$UDA_END" -eq "$LAST_USABLE" ] || die "UDA end $UDA_END != last usable $LAST_USABLE"
  for s in $APP_START $AP1_START $CAC_START $UDA_START; do
    [ $(( s % 2048 )) -eq 0 ] || die "start $s is not 1 MiB aligned"
  done
  for e in $APP_END $AP1_END $CAC_END $UDA_END; do
    [ $(( (e + 1) % 2048 )) -eq 0 ] || die "end $e+1 is not 1 MiB aligned"
  done
  log "layout OK: APP=$APP_BYTES B (needs $REQUIRED_APP_BYTES B, slack $((APP_BYTES - REQUIRED_APP_BYTES)) B)"
}

check_row() { # file num start end name tag
  F="$1"; NUM="$2"; WANT_S="$3"; WANT_E="$4"; WANT_N="$5"; TAG="$6"
  ROW=$(awk -v n="$NUM" '$1==n {print; exit}' "$F")
  [ -n "$ROW" ] || die "$TAG: partition $NUM missing in output"
  GOT_S=$(echo "$ROW" | awk '{print $2}')
  GOT_E=$(echo "$ROW" | awk '{print $3}')
  GOT_N=$(echo "$ROW" | awk '{print $NF}')
  if [ "$GOT_S" != "$WANT_S" ] || [ "$GOT_E" != "$WANT_E" ] || [ "$GOT_N" != "$WANT_N" ]; then
    die "$TAG: p$NUM got $GOT_S..$GOT_E $GOT_N, expected $WANT_S..$WANT_E $WANT_N"
  fi
  log "  OK p$NUM $GOT_N $GOT_S..$GOT_E"
}

parts_1_25() { # table-file out-file
  awk '$1 ~ /^[0-9]+$/ && $1+0 <= 25 {printf "%s %s %s %s\n", $1, $2, $3, $NF}' "$1" > "$2"
  CNT=$(wc -l < "$2" | tr -d ' ')
  [ "$CNT" = "25" ] || die "p1..p25 baseline incomplete ($CNT lines)"
}

sgdisk_modify() { # pretend | apply
  if [ "$1" = "pretend" ]; then
    sgdisk --pretend --resize-table=128 \
      --delete=26 --delete=27 --delete=28 --delete=29 \
      --new=26:$APP_START:$APP_END \
      --new=27:$AP1_START:$AP1_END \
      --new=28:$CAC_START:$CAC_END \
      --new=29:$UDA_START:$UDA_END \
      --change-name=26:APP --change-name=27:AP1 --change-name=28:CAC --change-name=29:UDA \
      --typecode=26:0700 --typecode=27:0700 --typecode=28:0700 --typecode=29:0700 \
      --partition-guid=26:$GUID_APP \
      --partition-guid=27:$GUID_AP1 \
      --partition-guid=28:$GUID_CAC \
      --partition-guid=29:$GUID_UDA \
      "$DEV" --print 2>&1
  else
    sgdisk --resize-table=128 \
      --delete=26 --delete=27 --delete=28 --delete=29 \
      --new=26:$APP_START:$APP_END \
      --new=27:$AP1_START:$AP1_END \
      --new=28:$CAC_START:$CAC_END \
      --new=29:$UDA_START:$UDA_END \
      --change-name=26:APP --change-name=27:AP1 --change-name=28:CAC --change-name=29:UDA \
      --typecode=26:0700 --typecode=27:0700 --typecode=28:0700 --typecode=29:0700 \
      --partition-guid=26:$GUID_APP \
      --partition-guid=27:$GUID_AP1 \
      --partition-guid=28:$GUID_CAC \
      --partition-guid=29:$GUID_UDA \
      "$DEV" 2>&1
  fi
}

verify_target_rows() { # table-file tag
  check_row "$1" 26 "$APP_START" "$APP_END" APP "$2"
  check_row "$1" 27 "$AP1_START" "$AP1_END" AP1 "$2"
  check_row "$1" 28 "$CAC_START" "$CAC_END" CAC "$2"
  check_row "$1" 29 "$UDA_START" "$UDA_END" UDA "$2"
}

do_pretend() {
  sgdisk_modify pretend > "$STATE/dry.txt" 2>&1
  if ! grep -q "APP" "$STATE/dry.txt"; then
    sed 's/^/    /' "$STATE/dry.txt"
    die "sgdisk --pretend produced no APP row"
  fi
  verify_target_rows "$STATE/dry.txt" pretend
  parts_1_25 "$STATE/dry.txt" "$STATE/dry-base.txt"
  if ! diff -u "$STATE/base.txt" "$STATE/dry-base.txt" >/dev/null 2>&1; then
    diff -u "$STATE/base.txt" "$STATE/dry-base.txt" >&2 || true
    die "pretend would modify p1..p25; refusing"
  fi
  log "p1..p25 unchanged in pretend"
}

# ------------------------------------------------------------------ stages
stage_precheck() {
  check_env
  check_capacity
  check_layout_constants

  V=$(sgdisk --verify "$DEV" 2>&1 | tr -d '\r')
  if echo "$V" | grep -qi "backup partition table is invalid"; then
    log "NOTE: backup GPT CRC is invalid (known on this device; will be rebuilt when writing)"
  else
    log "GPT verify: $(echo "$V" | head -1)"
  fi

  get_table > "$STATE/table-before.txt"
  parts_1_25 "$STATE/table-before.txt" "$STATE/base.txt"
  log "recorded p1..p25 baseline (25 lines)"

  rm -f "$BAK"
  if ! sgdisk --backup="$BAK" "$DEV" >/dev/null 2>&1; then
    die "sgdisk --backup failed"
  fi
  [ -s "$BAK" ] || die "GPT backup file missing or empty: $BAK"
  sync
  log "GPT backup saved on device: $BAK ($(wc -c < "$BAK" | tr -d ' ') bytes)"
  sha256sum "$BAK"

  do_pretend
  log "PRECHECK PASSED (nothing was written to the disk)"
  ok
}

stage_apply() {
  check_env
  check_capacity
  [ -f "$STATE/base.txt" ] || die "precheck state missing ($STATE/base.txt) - run precheck first"
  [ -f "$BAK" ] || die "GPT backup missing ($BAK) - run precheck first"

  get_table > "$STATE/table-now.txt"
  parts_1_25 "$STATE/table-now.txt" "$STATE/base-now.txt"
  if ! diff -u "$STATE/base.txt" "$STATE/base-now.txt" >/dev/null 2>&1; then
    diff -u "$STATE/base.txt" "$STATE/base-now.txt" >&2 || true
    die "p1..p25 changed since precheck; aborting"
  fi

  do_pretend

  log "writing new GPT (this is the point of no return)..."
  sgdisk_modify apply > "$STATE/apply.log" 2>&1
  RC=$?
  if [ "$RC" -ne 0 ]; then
    sed 's/^/    /' "$STATE/apply.log"
    die "sgdisk write failed (rc=$RC). GPT backup: $BAK"
  fi
  sync

  log "reading back partition table..."
  get_table > "$STATE/table-post.txt"
  verify_target_rows "$STATE/table-post.txt" readback

  parts_1_25 "$STATE/table-post.txt" "$STATE/base-post.txt"
  if ! diff -u "$STATE/base.txt" "$STATE/base-post.txt" >/dev/null 2>&1; then
    diff -u "$STATE/base.txt" "$STATE/base-post.txt" >&2 || true
    die "p1..p25 changed after write! GPT backup: $BAK"
  fi
  log "p1..p25 identical to baseline"

  DISK_GUID=$(awk '/Disk identifier \(GUID\):/{print $4; exit}' "$STATE/table-post.txt")
  [ "$DISK_GUID" = "$DISK_GUID_EXPECT" ] || die "disk GUID changed: $DISK_GUID"
  log "disk GUID unchanged: $DISK_GUID"

  V=$(sgdisk --verify "$DEV" 2>&1 | tr -d '\r')
  if echo "$V" | grep -qi "no problems found"; then
    log "sgdisk --verify: OK"
  elif echo "$V" | grep -qi "Identified 0 problems"; then
    log "sgdisk --verify: OK"
  else
    echo "$V" >&2
    die "sgdisk --verify still reports problems. Restore GPT: sgdisk --load-backup=$BAK $DEV"
  fi
  log "APPLY PASSED - host must reboot to recovery and then run stage 'post'"
  ok
}

fmt_part() { # partnum blocksize
  log "mke2fs -b $2 -T ext4 /dev/block/mmcblk0p$1"
  if mke2fs -b "$2" -T ext4 "/dev/block/mmcblk0p$1" > "$STATE/mke2fs-$1.txt" 2>&1; then
    tail -4 "$STATE/mke2fs-$1.txt" | sed 's/^/    /'
  else
    tail -12 "$STATE/mke2fs-$1.txt" | sed 's/^/    /' >&2
    die "mke2fs failed on p$1"
  fi
  sync
}

stage_post() {
  check_env
  check_capacity

  for pair in "26:6291456" "27:10240" "28:823296" "29:23123968"; do
    N=${pair%%:*}; WANT=${pair##*:}
    GOT=$(cat "/sys/block/mmcblk0/mmcblk0p$N/size" 2>/dev/null | tr -d '\r\n')
    [ "$GOT" = "$WANT" ] || die "p$N node size is '$GOT', expected $WANT (kernel did not rebuild partition table?)"
    log "  OK mmcblk0p$N size=$GOT sectors"
  done
  for nm in APP AP1 CAC UDA; do
    TGT=$(readlink -f "$BY_NAME/$nm" 2>/dev/null | tr -d '\r')
    [ -n "$TGT" ] || die "by-name/$nm is missing"
    log "  OK by-name/$nm -> $TGT"
  done

  log "partition nodes verified; formatting p26..p29 now (data is being erased)..."
  fmt_part 26 4096
  fmt_part 27 1024
  fmt_part 28 4096
  fmt_part 29 4096

  for N in 26 27 28 29; do
    T=$(blkid "/dev/block/mmcblk0p$N" 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p' | tr -d '\r')
    [ "$T" = "ext4" ] || die "p$N filesystem type is '$T', expected ext4"
    log "  OK p$N TYPE=$T"
  done
  for N in 26 28 29; do
    e2fsck -fn "/dev/block/mmcblk0p$N" > "$STATE/e2fsck-$N.txt" 2>&1
    RC=$?
    if [ "$RC" -ne 0 ] && [ "$RC" -ne 1 ]; then
      tail -8 "$STATE/e2fsck-$N.txt" | sed 's/^/    /' >&2
      die "p$N e2fsck returned rc=$RC (>1 means errors)"
    fi
    log "  OK p$N e2fsck rc=$RC"
  done
  log "POST PASSED: new layout in place, p26..p29 formatted as ext4"
  ok
}

# ------------------------------------------------------------------ main
case "$STAGE" in
  precheck|apply|post) ;;
  *) echo "usage: sh $0 precheck|apply|post" >&2; exit 2 ;;
esac

echo "RUN $STAGE" > "$STATE/result"
log "=== stage $STAGE ==="

case "$STAGE" in
  precheck) stage_precheck ;;
  apply)    stage_apply ;;
  post)     stage_post ;;
esac
