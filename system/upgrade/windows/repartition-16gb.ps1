param(
    [string]$Twrp = "",
    [switch]$Yes,
    [switch]$DryRun,
    [string]$BackupDir = ""
)

$ErrorActionPreference = "Continue"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { $OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:Twrp = $Twrp
$script:Yes = [bool]$Yes
$script:DryRun = [bool]$DryRun
$script:BackupDir = $BackupDir
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-Log([string]$m) {
    Write-Host ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $m)
}

function Fail([string]$m) {
    Write-Host ""
    Write-Host ("[错误] " + $m) -ForegroundColor Red
    exit 1
}

function Find-Tool([string]$name) {
    $cands = @(
        (Join-Path $ScriptDir ($name + ".exe")),
        (Join-Path $ScriptDir ("platform-tools\" + $name + ".exe")),
        (Join-Path (Split-Path $ScriptDir -Parent) ("platform-tools\" + $name + ".exe")),
        (Join-Path (Get-Location) ("platform-tools\" + $name + ".exe")),
        (Join-Path (Get-Location) ($name + ".exe"))
    )
    foreach ($c in $cands) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    $g = Get-Command $name -ErrorAction SilentlyContinue
    if ($g) { return $g.Source }
    return $null
}

function Invoke-Cap([string]$exe, [string[]]$cmdArgs) {
    $out = & $exe @cmdArgs 2>$null
    $code = $LASTEXITCODE
    $text = (($out | Out-String) -replace "`r", "").Trim()
    return @{ Code = $code; Text = $text }
}

$script:Adb = Find-Tool "adb"
$script:Fastboot = Find-Tool "fastboot"
if (-not $script:Adb) {
    Fail "找不到 adb.exe。请下载 Android SDK Platform-Tools（https://developer.android.com/tools/releases/platform-tools），把整个 platform-tools 文件夹放到本脚本同目录，或把 adb.exe 放到本目录，或加入 PATH。"
}

$DeviceScriptPath = Join-Path $ScriptDir "repartition-device.sh"
if (-not (Test-Path -LiteralPath $DeviceScriptPath -PathType Leaf)) {
    $alt = Join-Path (Split-Path $ScriptDir -Parent) "repartition-device.sh"
    if (Test-Path -LiteralPath $alt -PathType Leaf) { $DeviceScriptPath = $alt } else { Fail "找不到 repartition-device.sh（应与本脚本放在同一目录，或在其上级目录）。" }
}

function Get-AdbState {
    $r = Invoke-Cap $script:Adb @("get-state")
    if ($r.Code -eq 0 -and ($r.Text -eq "device" -or $r.Text -eq "recovery")) { return $r.Text }
    return "none"
}

function Get-Prop([string]$name) {
    $r = Invoke-Cap $script:Adb @("shell", "getprop", $name)
    return $r.Text.Trim()
}

function Get-AdbCount {
    $r = Invoke-Cap $script:Adb @("devices")
    $n = 0
    foreach ($line in ($r.Text -split "`n")) {
        if ($line -match "^\S+\s+(device|recovery)(\s|$)") { $n++ }
    }
    return $n
}

function Get-FastbootSerials {
    $res = @()
    if (-not $script:Fastboot) { return $res }
    $out = & $script:Fastboot devices 2>$null
    foreach ($line in $out) {
        $s = ([string]$line).Trim()
        if ($s -match "^\S+") { $res += $s }
    }
    return $res
}

function Resolve-TwrpImage {
    if ($script:Twrp -ne "") {
        if (Test-Path -LiteralPath $script:Twrp -PathType Leaf) { return $script:Twrp }
        Fail ("TWRP 镜像不存在：" + $script:Twrp)
    }
    foreach ($c in @((Join-Path $ScriptDir "twrp.img"), (Join-Path (Get-Location) "twrp.img"))) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    Write-Host "请从 TWRP 官方页面下载 mocha 的 recovery 镜像：https://twrp.me/xiaomi/xiaomimipad.html"
    for ($k = 0; $k -lt 3; $k++) {
        $inp = Read-Host "输入 TWRP 镜像完整路径（或把 twrp.img 放到本目录后直接回车重试；输入 q 退出）"
        if ($null -eq $inp) { break }
        $inp = $inp.Trim().Trim('"').Trim("'")
        if ($inp -eq "q") { break }
        if ($inp -ne "" -and (Test-Path -LiteralPath $inp -PathType Leaf)) { return $inp }
        if ($inp -eq "") {
            foreach ($c in @((Join-Path $ScriptDir "twrp.img"), (Join-Path (Get-Location) "twrp.img"))) {
                if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
            }
            Write-Host "本目录下还没找到 twrp.img"
        } else {
            Write-Host ("文件不存在：" + $inp)
        }
    }
    Fail "缺少 TWRP 镜像。可把 twrp.img 放到脚本同目录，或用 -Twrp 指定路径。下载：https://twrp.me/xiaomi/xiaomimipad.html"
}

function Ensure-Twrp {
    $waitBootloader = $false
    $st = Get-AdbState
    if ($st -eq "device" -or $st -eq "recovery") {
        $ver = Get-Prop "ro.twrp.version"
        if ($ver -ne "") {
            $cnt = Get-AdbCount
            if ($cnt -ne 1) { Fail ("检测到 " + $cnt + " 台 ADB 设备，请只连接这台平板。") }
            $model = Get-Prop "ro.product.device"
            if ($model -ne "mocha") { Fail ("连接的设备是 '" + $model + "'，不是 mocha。") }
            Write-Log ("已在 TWRP：" + $ver + "（mocha）")
            return
        }
        if ($st -eq "recovery") {
            Fail "设备在 Recovery 但读不到 TWRP 版本（不是 TWRP？）。请重启到系统后再运行，或手动进入 TWRP。"
        }
        $model = Get-Prop "ro.product.device"
        if ($model -ne "mocha") { Fail ("连接的设备是 '" + $model + "'，不是 mocha。") }
        if (-not $script:Fastboot) { Fail "设备不在 TWRP，且找不到 fastboot.exe。请装 platform-tools，或手动进入 TWRP 后重跑。" }
        Write-Log "设备当前在 Android，正在重启到 bootloader..."
        $waitBootloader = $true
        & $script:Adb reboot bootloader *> $null
        Start-Sleep -Seconds 2
    }

    $serials = @(Get-FastbootSerials)
    if (-not $waitBootloader -and $serials.Count -lt 1) {
        Fail "没有找到 ADB 或 Fastboot 设备。请连接平板、开启 USB 调试，或手动进入 bootloader/TWRP 后重试。"
    }
    for ($i = 0; $i -lt 40; $i++) {
        $serials = @(Get-FastbootSerials)
        if ($serials.Count -ge 1) { break }
        Start-Sleep -Seconds 2
    }
    if ($serials.Count -lt 1) {
        Fail "等待设备进入 fastboot 超时。"
    }
    if ($serials.Count -ne 1) { Fail ("检测到 " + $serials.Count + " 台 fastboot 设备，请只连接这台平板。") }

    $img = Resolve-TwrpImage
    Write-Log ("fastboot boot " + (Split-Path -Leaf $img) + " （临时启动 TWRP，不写 recovery 分区）...")
    & $script:Fastboot boot $img
    if ($LASTEXITCODE -ne 0) {
        Fail "fastboot boot 失败。请确认 Bootloader 已解锁（fastboot oem device-info），且该镜像是 mocha 的 TWRP。"
    }

    Write-Log "等待 TWRP 启动（最多 4 分钟，首次可能较慢）..."
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 2
        $st = Get-AdbState
        if ($st -eq "device" -or $st -eq "recovery") {
            $ver = Get-Prop "ro.twrp.version"
            if ($ver -ne "") {
                $model = Get-Prop "ro.product.device"
                if ($model -ne "mocha") { Fail ("TWRP 识别到的设备是 '" + $model + "'，不是 mocha。已停止。") }
                Write-Log ("TWRP 已启动：" + $ver + "（mocha）")
                return
            }
        }
    }
    Fail "等待 TWRP 超时。请查看平板屏幕（是否停在 bootloader/警告界面）。"
}

function Push-DeviceScript {
    & $script:Adb push $DeviceScriptPath /tmp/mocha_repartition.sh *> $null
    if ($LASTEXITCODE -ne 0) { Fail "adb push repartition-device.sh 失败" }
}

function Get-StageResult {
    $r = Invoke-Cap $script:Adb @("shell", "cat", "/tmp/mocha-repart/result")
    return $r.Text.Trim()
}

function Run-Stage([string]$stage, [string]$hint) {
    & $script:Adb shell sh /tmp/mocha_repartition.sh $stage
    $rc = $LASTEXITCODE
    $res = Get-StageResult
    if ($res.StartsWith("OK " + $stage)) { return }
    Fail ("阶段 " + $stage + " 失败：" + $res + "（adb rc=" + $rc + "）。" + $hint)
}

# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "小米平板 1（mocha 16GB）16GB 重分区脚本" -ForegroundColor Cyan
Write-Host "这会重建 p26..p29："
Write-Host "  p26 APP (system)  3.000 GiB   ← 之后的 Android 11 系统包需要 >= 2.79 GiB"
Write-Host "  p27 AP1           5.0 MiB"
Write-Host "  p28 CAC           402.0 MiB"
Write-Host "  p29 UDA (data)    11.026 GiB"
Write-Host "p26..p29 上的内容（系统、缓存、全部用户数据）都会被清除。p1..p25 不会改动。"
Write-Host ""

Ensure-Twrp

Write-Host ""
Write-Host "===== 1/4 只读检查与试运行（不写盘） =====" -ForegroundColor Cyan
Push-DeviceScript
Run-Stage "precheck" "没有写盘。若提示设备不符/容量不符，请勿继续。"

Write-Host ""
Write-Host "===== 2/4 备份原分区表 =====" -ForegroundColor Cyan
if ($script:BackupDir -eq "") {
    $script:BackupDir = Join-Path (Get-Location) ("mocha-repartition-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
}
New-Item -ItemType Directory -Force -Path $script:BackupDir | Out-Null
$bakLocal = Join-Path $script:BackupDir "gpt-primary-backup.bin"
& $script:Adb pull /tmp/mocha-gpt-backup.bin $bakLocal *> $null
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $bakLocal -PathType Leaf)) {
    Fail "拉取 GPT 备份失败，已停止（未写盘）。"
}
$fi = Get-Item -LiteralPath $bakLocal
if ($fi.Length -le 0) { Fail "GPT 备份文件为空，已停止（未写盘）。" }
$hash = (Get-FileHash -LiteralPath $bakLocal -Algorithm SHA256).Hash.ToLower()
Write-Host ("{0}  gpt-primary-backup.bin" -f $hash)
Set-Content -LiteralPath ($bakLocal + ".sha256") -Value ("{0}  gpt-primary-backup.bin" -f $hash) -Encoding ASCII
Write-Log ("原 GPT 备份已保存：" + $bakLocal + "（" + $fi.Length + " 字节）")
Write-Log "只读检查和试运行全部通过。"

if ($script:DryRun) {
    Write-Host ""
    Write-Host "--dry-run 结束：未做任何写盘操作。" -ForegroundColor Green
    exit 0
}

if (-not $script:Yes) {
    Write-Host ""
    Write-Host "下一步会真正写入分区表并格式化 p26..p29，数据将无法恢复！" -ForegroundColor Red
    $ans = Read-Host "确认继续请输入大写 REPARTITION 并回车"
    if ($ans -ne "REPARTITION") { Fail "已取消，未写盘。" }
}

Write-Host ""
Write-Host "===== 3/4 写入新分区表并回读校验 =====" -ForegroundColor Cyan
$oldBoot = (Invoke-Cap $script:Adb @("shell", "cat", "/proc/sys/kernel/random/boot_id")).Text.Trim()
Run-Stage "apply" "如验证失败，可用设备上的 GPT 备份恢复：adb shell sgdisk --load-backup=/tmp/mocha-gpt-backup.bin /dev/block/mmcblk0"

Write-Log "分区表已写入并通过校验。重启回 TWRP（约需 3 分钟，请勿拔线）..."
& $script:Adb shell reboot recovery *> $null
$back = $false
for ($i = 0; $i -lt 220; $i++) {
    Start-Sleep -Seconds 2
    $st = Get-AdbState
    if ($st -eq "device" -or $st -eq "recovery") {
        $ver = Get-Prop "ro.twrp.version"
        if ($ver -ne "") {
            if ($oldBoot -ne "") {
                $nb = (Invoke-Cap $script:Adb @("shell", "cat", "/proc/sys/kernel/random/boot_id")).Text.Trim()
                if ($nb -eq $oldBoot) { continue }
            }
            Write-Log ("已回到 TWRP（" + $ver + "）")
            $back = $true
            break
        }
    }
}
if (-not $back) {
    Fail ("等待设备重启回 TWRP 超时（约 7 分钟）。新分区表可能已写入（GPT 备份：" + $bakLocal + "）。等 TWRP 可用后重新运行本脚本即可继续。")
}

Write-Host ""
Write-Host "===== 4/4 验证分区节点并格式化 =====" -ForegroundColor Cyan
Push-DeviceScript
Run-Stage "post" "格式化阶段出错。重新运行本脚本会重新检查并再次尝试格式化。"

Write-Host ""
Write-Host "===== 完成：16GB 重分区已生效并已格式化 p26..p29 =====" -ForegroundColor Green
Write-Host ("原 GPT 备份：" + $bakLocal)
Write-Host ""
Write-Host "下一步 — 在 TWRP 里刷系统包（实测本机 TWRP 的 adbd 不支持 adb sideload，用 twrp install）："
Write-Host "  adb push e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip /data/"
Write-Host "  adb shell sha256sum /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip"
Write-Host "  adb shell twrp install /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip"
Write-Host "  adb shell twrp wipe data"
Write-Host "  adb shell reboot"
Write-Host "也可以在 TWRP 界面 Install 里选择 zip（提示签名校验先关闭）。详见 FLASHING.md。"
