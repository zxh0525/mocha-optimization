#!/usr/bin/env bash
# =============================================================================
# mocha 16GB 重分区 · Linux 一键脚本
#
#   设备：小米平板 1（mocha，16GB，Tegra K1）
#   作用：把 APP(system) 扩到 3 GiB，重建 p26..p29（APP/AP1/CAC/UDA）并格式化为 ext4
#   破坏性：会清空 system、cache 与全部用户数据（p26..p29）。
#
# 用法：
#   ./repartition-16gb.sh                 # 自动检测；如不在 TWRP 会引导进入
#   ./repartition-16gb.sh --dry-run       # 只读检查（不写盘）
#   ./repartition-16gb.sh --twrp twrp.img # 指定 TWRP 镜像（不在 TWRP 时用）
#   ./repartition-16gb.sh --yes           # 跳过确认（自动化，危险）
#
# 需要：adb、fastboot；TWRP 镜像（从 https://twrp.me/xiaomi/xiaomimipad.html 下载）。
# 同目录必须有 repartition-device.sh（设备端阶段脚本，由本脚本推送到 TWRP 执行）。
# =============================================================================
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEVICE_SCRIPT="$SCRIPT_DIR/repartition-device.sh"
[ -f "$DEVICE_SCRIPT" ] || DEVICE_SCRIPT="$SCRIPT_DIR/../repartition-device.sh"

ADB="${ADB:-adb}"
FASTBOOT="${FASTBOOT:-fastboot}"
TWRP_IMG="${TWRP_IMG:-}"
ASSUME_YES=0
DRY_RUN=0
BACKUP_DIR=""

usage() {
  cat <<'EOF'
用法: repartition-16gb.sh [选项]

  --twrp PATH        TWRP 镜像路径（设备不在 TWRP 时用 fastboot boot 临时启动）
  --dry-run          只做只读检查与 sgdisk 试运行，不写盘
  --yes              跳过写盘前的交互确认（谨慎使用）
  --backup-dir DIR   原 GPT 备份保存目录（默认 ./mocha-repartition-backup-<时间>）
  -h, --help         显示本帮助

前提：mocha 16GB、Bootloader 已解锁、只连接一台设备。
TWRP 镜像请从官方页面下载（不提供直链）：https://twrp.me/xiaomi/xiaomimipad.html
EOF
}

die()  { printf '\n\033[31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }
log()  { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
step() { printf '\n\033[1m===== %s =====\033[0m\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --twrp)       [ $# -ge 2 ] || die "--twrp 需要参数"; TWRP_IMG="$2"; shift 2 ;;
    --dry-run)    DRY_RUN=1; shift ;;
    --yes|-y)     ASSUME_YES=1; shift ;;
    --backup-dir) [ $# -ge 2 ] || die "--backup-dir 需要参数"; BACKUP_DIR="$2"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage; die "未知参数: $1" ;;
  esac
done

[ -f "$DEVICE_SCRIPT" ] || die "找不到 repartition-device.sh（应与本脚本放在同一目录）"
command -v "$ADB" >/dev/null 2>&1 || die "找不到 adb。请先安装 Android SDK Platform-Tools 并加入 PATH。"

adb_state() {
  local out
  out="$("$ADB" get-state 2>/dev/null | tr -d '\r\n' || true)"
  case "$out" in device|recovery) printf '%s' "$out" ;; *) printf 'none' ;; esac
}

adb_prop() {
  "$ADB" shell getprop "$1" 2>/dev/null | tr -d '\r\n'
}

adb_count() {
  "$ADB" devices 2>/dev/null | awk 'NR>1 && ($2=="device" || $2=="recovery") {c++} END{print c+0}'
}

fastboot_serials() {
  command -v "$FASTBOOT" >/dev/null 2>&1 || return 0
  "$FASTBOOT" devices 2>/dev/null | awk 'NF>=2 {print $1}'
}

resolve_twrp_image() {
  if [ -n "$TWRP_IMG" ] && [ -f "$TWRP_IMG" ]; then return 0; fi
  if [ -n "$TWRP_IMG" ]; then die "TWRP 镜像不存在：$TWRP_IMG"; fi
  for c in "$SCRIPT_DIR/twrp.img" "$PWD/twrp.img"; do
    if [ -f "$c" ]; then TWRP_IMG="$c"; return 0; fi
  done
  echo "请从 TWRP 官方页面下载 mocha 的 recovery 镜像：https://twrp.me/xiaomi/xiaomimipad.html"
  if [ -t 0 ]; then
    printf '输入 TWRP 镜像路径（或把 twrp.img 放到脚本同目录后直接回车重试；输入 q 退出）：'
    local input
    read -r input || true
    input="${input#\"}"; input="${input%\"}"
    input="${input#\'}"; input="${input%\'}"
    [ "$input" = "q" ] && die "已取消"
    if [ -n "$input" ] && [ -f "$input" ]; then TWRP_IMG="$input"; return 0; fi
  fi
  die "缺少 TWRP 镜像。请用 --twrp /path/to/twrp.img 指定，或把 twrp.img 放到脚本目录。下载：https://twrp.me/xiaomi/xiaomimipad.html"
}

ensure_twrp() {
  local st dev_count fc img
  st="$(adb_state)"
  if [ "$st" = "device" ] || [ "$st" = "recovery" ]; then
    if [ -n "$(adb_prop ro.twrp.version)" ]; then
      dev_count="$(adb_count)"
      [ "$dev_count" = "1" ] || die "检测到 $dev_count 台 ADB 设备，请只连接这台平板。"
      [ "$(adb_prop ro.product.device)" = "mocha" ] || die "连接的设备是 '$(adb_prop ro.product.device)'，不是 mocha。"
      log "已在 TWRP：$(adb_prop ro.twrp.version)（mocha）"
      return 0
    fi
    if [ "$st" = "recovery" ]; then
      die "设备在 Recovery 但读不到 TWRP 版本（不是 TWRP？）。请重启到系统后再运行，或手动进入 TWRP。"
    fi
    [ "$(adb_prop ro.product.device)" = "mocha" ] || die "连接的设备是 '$(adb_prop ro.product.device)'，不是 mocha。"
    command -v "$FASTBOOT" >/dev/null 2>&1 || die "设备不在 TWRP，且找不到 fastboot。请装 platform-tools，或手动进入 TWRP 后重跑。"
    log "设备当前在 Android，正在重启到 bootloader..."
    WAIT_BOOTLOADER=1
    "$ADB" reboot bootloader >/dev/null 2>&1 || die "adb reboot bootloader 失败"
  fi

  if [ "${WAIT_BOOTLOADER:-0}" != "1" ] && [ -z "$(fastboot_serials)" ]; then
    die "没有找到 ADB 或 Fastboot 设备。请连接平板、开启 USB 调试，或手动进入 bootloader/TWRP 后重试。"
  fi
  # 等 fastboot（或检测到已经手动进入了 bootloader）
  local n=0
  while [ -z "$(fastboot_serials)" ]; do
    n=$((n+1))
    [ "$n" -le 40 ] || die "等待设备进入 fastboot 超时。"
    sleep 2
  done
  fc="$(fastboot_serials | wc -l | tr -d ' ')"
  [ "$fc" = "1" ] || die "检测到 $fc 台 fastboot 设备，请只连接这台平板。"

  command -v "$FASTBOOT" >/dev/null 2>&1 || die "找不到 fastboot"
  resolve_twrp_image
  log "fastboot boot $(basename "$TWRP_IMG") （临时启动 TWRP，不写 recovery 分区）..."
  if ! "$FASTBOOT" boot "$TWRP_IMG"; then
    die "fastboot boot 失败。请确认 Bootloader 已解锁（fastboot oem device-info），且该镜像是 mocha 的 TWRP。"
  fi

  log "等待 TWRP 启动（最多 4 分钟，首次可能较慢）..."
  n=0
  while :; do
    st="$(adb_state)"
    if [ "$st" = "device" ] || [ "$st" = "recovery" ]; then
      local ver model
      ver="$(adb_prop ro.twrp.version)"
      if [ -n "$ver" ]; then
        model="$(adb_prop ro.product.device)"
        [ "$model" = "mocha" ] || die "TWRP 识别到的设备是 '$model'，不是 mocha。已停止。"
        log "TWRP 已启动：$ver（mocha）"
        return 0
      fi
    fi
    n=$((n+1))
    [ "$n" -le 120 ] || die "等待 TWRP 超时。请查看平板屏幕（是否停在 bootloader/警告界面）。"
    sleep 2
  done
}

push_device_script() {
  "$ADB" push "$DEVICE_SCRIPT" /tmp/mocha_repartition.sh >/dev/null 2>&1 || die "adb push repartition-device.sh 失败"
}

stage_result() {
  "$ADB" shell cat /tmp/mocha-repart/result 2>/dev/null | tr -d '\r\n'
}

run_stage() { # stage hint
  "$ADB" shell sh /tmp/mocha_repartition.sh "$1"
  local rc=$? res
  res="$(stage_result)"
  case "$res" in
    "OK $1"*) return 0 ;;
  esac
  die "阶段 $1 失败：${res:-无结果返回}（adb rc=$rc）。$2"
}

# -----------------------------------------------------------------------------
printf '\n\033[1m小米平板 1（mocha 16GB）16GB 重分区脚本\033[0m\n'
cat <<'EOF'
这会重建 p26..p29：
  p26 APP (system)  3.000 GiB   ← 之后的 Android 11 系统包需要 >= 2.79 GiB
  p27 AP1           5.0 MiB
  p28 CAC           402.0 MiB
  p29 UDA (data)    11.026 GiB
p26..p29 上的内容（系统、缓存、全部用户数据）都会被清除。p1..p25 不会改动。
EOF

ensure_twrp
step "1/4 只读检查与试运行（不写盘）"
push_device_script
run_stage precheck "没有写盘。若提示设备不符/容量不符，请勿继续。"

step "2/4 备份原分区表"
if [ -z "$BACKUP_DIR" ]; then
  BACKUP_DIR="$PWD/mocha-repartition-backup-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$BACKUP_DIR" || die "无法创建备份目录 $BACKUP_DIR"
BAK_LOCAL="$BACKUP_DIR/gpt-primary-backup.bin"
"$ADB" pull /tmp/mocha-gpt-backup.bin "$BAK_LOCAL" >/dev/null 2>&1 || die "拉取 GPT 备份失败，已停止（未写盘）"
[ -s "$BAK_LOCAL" ] || die "GPT 备份文件为空，已停止（未写盘）"
( cd "$BACKUP_DIR" && sha256sum gpt-primary-backup.bin | tee gpt-primary-backup.bin.sha256 )
log "原 GPT 备份已保存：$BAK_LOCAL"
log "只读检查和试运行全部通过。"

if [ "$DRY_RUN" -eq 1 ]; then
  printf '\n\033[32m--dry-run 结束：未做任何写盘操作。\033[0m\n'
  exit 0
fi

if [ "$ASSUME_YES" -ne 1 ]; then
  if [ ! -t 0 ]; then
    die "当前不是交互终端，请确认后加 --yes 运行。"
  fi
  printf '\n\033[31m下一步会真正写入分区表并格式化 p26..p29，数据将无法恢复！\033[0m\n'
  printf '确认继续请输入大写 REPARTITION 并回车：'
  read -r ans || true
  [ "$ans" = "REPARTITION" ] || die "已取消，未写盘。"
fi

step "3/4 写入新分区表并回读校验"
OLD_BOOT="$("$ADB" shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n')"
run_stage apply "如已报验证失败，可用设备上的 GPT 备份恢复：adb shell sgdisk --load-backup=/tmp/mocha-gpt-backup.bin /dev/block/mmcblk0"

log "分区表已写入并通过校验。重启回 TWRP（约需 3 分钟，请勿拔线）..."
"$ADB" shell reboot recovery >/dev/null 2>&1 || true

BACK=0
N=0
while [ "$N" -lt 220 ]; do
  sleep 2
  N=$((N+1))
  st="$(adb_state)"
  if [ "$st" = "device" ] || [ "$st" = "recovery" ]; then
    ver="$(adb_prop ro.twrp.version)"
    if [ -n "$ver" ]; then
      if [ -n "$OLD_BOOT" ]; then
        NEW_BOOT="$("$ADB" shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n')"
        if [ "$NEW_BOOT" = "$OLD_BOOT" ]; then continue; fi
      fi
      BACK=1
      log "已回到 TWRP（$ver）"
      break
    fi
  fi
done
if [ "$BACK" -ne 1 ]; then
  die "等待设备重启回 TWRP 超时（约 7 分钟）。新分区表可能已写入（GPT 备份：$BAK_LOCAL）。等 TWRP 可用后重新运行本脚本即可继续。"
fi

step "4/4 验证分区节点并格式化"
push_device_script
run_stage post "格式化阶段出错。重新运行本脚本会重新检查并再次尝试格式化。"

printf '\n\033[32m===== 完成：16GB 重分区已生效并已格式化 p26..p29 =====\033[0m\n'
cat <<EOF
原 GPT 备份：$BAK_LOCAL

下一步 — 在 TWRP 里刷系统包（实测本机 TWRP 的 adbd 不支持 adb sideload，用 twrp install）：
  adb push e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip /data/
  adb shell sha256sum /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
  adb shell twrp install /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
  adb shell twrp wipe data      # 全新开始建议再清一次 data
  adb shell reboot
也可以在 TWRP 界面 Install 里选择 zip（提示签名校验先关闭）。详见 FLASHING.md。
EOF
