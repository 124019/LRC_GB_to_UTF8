#Requires -Version 7.0
# ============================================================
# LRC 编码转换工具 (GB → UTF-8)
# - 扫描阶段：严格 UTF-8 文件直接跳过（不写 LRCS、不移动、不备份）
# - 仅 GB18030/GBK/GB2312 文件转码为 UTF-8，写入 ./LRCS
# - 确认后：LRCS 中所有文件（含上次残留）逐个处理：
#     * 原目录已是相同 UTF-8 → 跳过，清理 LRCS 残留
#     * 原目录是 GB / 不同 UTF-8 → 先备份到 LRCS_BACKUP，再移回
#     * 原目录编码无法识别 → 保留不动，报告
#     * 原目录无同名 → 直接移回
# - 原本的 UTF-8 文件不会进入 LRCS_BACKUP
# ============================================================

try {
    [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
} catch {
    Add-Type -AssemblyName System.Text.Encoding.CodePages -ErrorAction Stop
    [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
}

$utf8NoBom  = [System.Text.UTF8Encoding]::new($false)
$utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
$gbStrict   = [System.Text.Encoding]::GetEncoding(
    'GB18030',
    [System.Text.EncoderFallback]::ExceptionFallback,
    [System.Text.DecoderFallback]::ExceptionFallback
)

function Write-Info    { param([string]$Msg) Write-Host $Msg }
function Write-Err     { param([string]$Msg) Write-Host $Msg -ForegroundColor Red }

function Write-Section { param([string]$Title)
    Write-Host ""
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
}

function Read-Confirm {
    param([string]$Prompt)
    Write-Host ""
    Write-Host $Prompt -ForegroundColor Yellow -NoNewline
    $ans = Read-Host
    return ($ans -match '^[yY]')
}

function Test-StrictUtf8 {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return $true }
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        try { [void]$utf8Strict.GetString($Bytes, 3, $Bytes.Length - 3); return $true } catch { return $false }
    }
    try { [void]$utf8Strict.GetString($Bytes); return $true } catch { return $false }
}

function Get-Utf8TextStrict {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes) { return $null }
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        try { return $utf8Strict.GetString($Bytes, 3, $Bytes.Length - 3) } catch { return $null }
    }
    try { return $utf8Strict.GetString($Bytes) } catch { return $null }
}

function ConvertFrom-GbStrict {
    param([byte[]]$Bytes)
    try { return $gbStrict.GetString($Bytes) } catch { return $null }
}

# ============================================================
Write-Section "LRC transcoding tool (GB → UTF-8)"

$dirInput = Read-Host "Transcode PATH"
$dirInput = $dirInput.Trim().Trim('"', "'")
if ([string]::IsNullOrWhiteSpace($dirInput)) { Write-Err "Needs to input a path"; exit 1 }
if (-not (Test-Path $dirInput -PathType Container)) { Write-Err "Input path not exists: $dirInput"; exit 1 }

$rootDir   = (Resolve-Path $dirInput).Path
$lrcsDir   = Join-Path $rootDir 'LRCS'
$backupDir = Join-Path $rootDir 'LRCS_BACKUP'
Write-Info "目标目录: $rootDir"

# ---------- 扫描原目录 ----------
Write-Host "正在扫描 .lrc 文件..."
$allFiles = @(Get-ChildItem -Path $rootDir -Filter *.lrc -Recurse -File -ErrorAction Stop | Where-Object {
    $rel = [System.IO.Path]::GetRelativePath($rootDir, $_.FullName)
    $first = ($rel -split '[\\/]')[0]
    $first -ne 'LRCS' -and $first -ne 'LRCS_BACKUP'
} | Sort-Object FullName)

if ($allFiles.Count -eq 0) { Write-Host "未找到 .lrc 文件" -ForegroundColor Yellow; exit 0 }
Write-Host "找到 $($allFiles.Count) 个 .lrc 文件"

$gbFiles    = [System.Collections.Generic.List[object]]::new()
$errorFiles = [System.Collections.Generic.List[object]]::new()
$skippedUtf8 = 0

$idx = 0
foreach ($f in $allFiles) {
    $idx++
    if ($idx % 50 -eq 0 -or $idx -eq $allFiles.Count) {
        Write-Progress -Activity "分析编码" -Status "$idx / $($allFiles.Count)" -PercentComplete (($idx / $allFiles.Count) * 100)
    }
    $rel = [System.IO.Path]::GetRelativePath($rootDir, $f.FullName)
    try {
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        if (Test-StrictUtf8 -Bytes $bytes) {
            $skippedUtf8++      # 已是 UTF-8，跳过，不再解码转写
            continue
        }
        $text = ConvertFrom-GbStrict -Bytes $bytes
        if ($null -ne $text) {
            $gbFiles.Add([PSCustomObject]@{ FullPath=$f.FullName; Relative=$rel; Text=$text })
        } else {
            $errorFiles.Add([PSCustomObject]@{ Relative=$rel; Reason="UTF-8 与 GB18030 均解码失败" })
        }
    } catch {
        $errorFiles.Add([PSCustomObject]@{ Relative=$rel; Reason="读取失败: $($_.Exception.Message)" })
    }
}
Write-Progress -Activity "分析编码" -Completed

Write-Host ""
Write-Host "分类结果:" -ForegroundColor Cyan
Write-Host ("  跳过（已 UTF-8）: {0}" -f $skippedUtf8) -ForegroundColor Green
Write-Host ("  需要转码 (GB):    {0}" -f $gbFiles.Count) -ForegroundColor Yellow
Write-Host ("  无法识别编码:     {0}" -f $errorFiles.Count) -ForegroundColor $(if ($errorFiles.Count -gt 0) { 'Red' } else { 'Green' })

# ---------- 仅对 GB 文件写入 LRCS ----------
$successGb = [System.Collections.Generic.List[object]]::new()

if ($gbFiles.Count -gt 0) {
    Write-Section "写入 ./LRCS 并校验"
    try {
        if (-not (Test-Path $lrcsDir)) {
            [void][System.IO.Directory]::CreateDirectory($lrcsDir)
            Write-Host "已创建目录: $lrcsDir"
        }
    } catch {
        Write-Host "无法创建 LRCS 目录: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    $wi = 0
    foreach ($gb in $gbFiles) {
        $wi++
        if ($wi % 50 -eq 0 -or $wi -eq $gbFiles.Count) {
            Write-Progress -Activity "写入 LRCS" -Status "$wi / $($gbFiles.Count)" -PercentComplete (($wi / $gbFiles.Count) * 100)
        }
        $target    = Join-Path $lrcsDir $gb.Relative
        $targetDir = [System.IO.Path]::GetDirectoryName($target)
        try {
            if (-not (Test-Path $targetDir)) { [void][System.IO.Directory]::CreateDirectory($targetDir) }
            [System.IO.File]::WriteAllText($target, $gb.Text, $utf8NoBom)

            $rb = [System.IO.File]::ReadAllBytes($target)
            $rt = Get-Utf8TextStrict -Bytes $rb
            if ($null -eq $rt) { throw "写入后不是合法 UTF-8" }
            if ($rt.Contains([char]0xFFFD)) { throw "写入后含 U+FFFD 替换符" }
            if (-not [string]::Equals($rt, $gb.Text, [System.StringComparison]::Ordinal)) {
                throw "写入后内容与解码文本不一致"
            }
            $successGb.Add($gb)
        } catch {
            $errorFiles.Add([PSCustomObject]@{ Relative=$gb.Relative; Reason="写入 LRCS 失败: $($_.Exception.Message)" })
            try { if (Test-Path $target) { Remove-Item $target -Force } } catch { }
        }
    }
    Write-Progress -Activity "写入 LRCS" -Completed
    Write-Host ("成功写入并校验: {0}/{1}" -f $successGb.Count, $gbFiles.Count) -ForegroundColor Green
}

# ---------- 错误列表 ----------
if ($errorFiles.Count -gt 0) {
    Write-Section "错误列表（这些文件不会被处理，保持原样）"
    foreach ($e in $errorFiles) {
        Write-Host ("  {0}" -f $e.Relative) -ForegroundColor Red
        Write-Host ("    原因: {0}" -f $e.Reason) -ForegroundColor DarkRed
    }
}

# ---------- 扫描 LRCS 中所有文件（含残留） ----------
$allLrcsFiles = @()
if (Test-Path $lrcsDir) {
    $allLrcsFiles = @(Get-ChildItem -Path $lrcsDir -Filter *.lrc -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
}

if ($allLrcsFiles.Count -eq 0) {
    Write-Host ""
    if ($successGb.Count -eq 0 -and $errorFiles.Count -eq 0) {
        Write-Host "所有文件已是 UTF-8，无需处理。" -ForegroundColor Green
    } else {
        Write-Host "LRCS 目录为空，无需移回。" -ForegroundColor Yellow
    }
    exit 0
}

# ---------- 预分析执行计划 ----------
Write-Section "执行计划"
Write-Host "LRCS 中共有 $($allLrcsFiles.Count) 个文件待检查（含上次残留）"

$planSkip     = [System.Collections.Generic.List[object]]::new()  # 原目录已一致 UTF-8 → 删除 LRCS 残留
$planBackup   = [System.Collections.Generic.List[object]]::new()  # 需备份原文件后覆盖
$planNew      = [System.Collections.Generic.List[object]]::new()  # 原目录无同名 → 直接移回
$planConflict = [System.Collections.Generic.List[object]]::new()  # 原文件编码无法识别 → 跳过

foreach ($lf in $allLrcsFiles) {
    $rel        = [System.IO.Path]::GetRelativePath($lrcsDir, $lf.FullName)
    $targetPath = Join-Path $rootDir $rel

    if (-not (Test-Path $targetPath)) {
        $planNew.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath })
        continue
    }

    try {
        $targetBytes = [System.IO.File]::ReadAllBytes($targetPath)
        $lrcsBytes   = [System.IO.File]::ReadAllBytes($lf.FullName)

        if (Test-StrictUtf8 -Bytes $targetBytes) {
            $t1 = Get-Utf8TextStrict -Bytes $lrcsBytes
            $t2 = Get-Utf8TextStrict -Bytes $targetBytes
            if ($null -ne $t1 -and $null -ne $t2 -and
                [string]::Equals($t1, $t2, [System.StringComparison]::Ordinal)) {
                $planSkip.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath })
                continue
            }
            $planBackup.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath; Reason='原目录是 UTF-8 但内容不同' })
        } else {
            $gbText = ConvertFrom-GbStrict -Bytes $targetBytes
            if ($null -ne $gbText) {
                $planBackup.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath; Reason='原目录是 GB 编码' })
            } else {
                $planConflict.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath; Reason='原目录文件编码无法识别（非 UTF-8 非 GB18030）' })
            }
        }
    } catch {
        $planConflict.Add([PSCustomObject]@{ Relative=$rel; LrcsPath=$lf.FullName; TargetPath=$targetPath; Reason=$_.Exception.Message })
    }
}

Write-Host ("  跳过（原目录已是相同 UTF-8，清理 LRCS 残留）: {0}" -f $planSkip.Count) -ForegroundColor Green
Write-Host ("  备份原文件后覆盖:                             {0}" -f $planBackup.Count) -ForegroundColor Yellow
Write-Host ("  直接移回（原目录无同名）:                     {0}" -f $planNew.Count) -ForegroundColor Cyan
if ($planConflict.Count -gt 0) {
    Write-Host ("  跳过（原文件编码无法识别，保留不动）:         {0}" -f $planConflict.Count) -ForegroundColor Red
    foreach ($c in $planConflict) { Write-Host ("    {0}: {1}" -f $c.Relative, $c.Reason) -ForegroundColor DarkRed }
}

if (($planSkip.Count + $planBackup.Count + $planNew.Count + $planConflict.Count) -eq 0) {
    Write-Host ""
    Write-Host "没有需要执行的操作。" -ForegroundColor Yellow
    exit 0
}

# 只有跳过项（或全是无法识别的冲突）时，无实质性操作，无需确认
$hasRealAction = ($planBackup.Count + $planNew.Count) -gt 0
if (-not $hasRealAction) {
    Write-Host ""
    Write-Host "无备份/移回操作，仅清理 LRCS 残留，跳过确认。" -ForegroundColor Green
} else {
    if (-not (Read-Confirm "是否确认执行? (y/N): ")) {
        Write-Host "用户取消操作。" -ForegroundColor Yellow
        exit 0
    }
}

# ---------- 执行 ----------
Write-Section "执行操作"

# 1) 跳过项：删除 LRCS 残留（原文件不动）
$cleanedSkip = 0
foreach ($s in $planSkip) {
    try { Remove-Item -Path $s.LrcsPath -Force -ErrorAction Stop; $cleanedSkip++ } catch {
        Write-Host ("  清理残留失败: {0} -> {1}" -f $s.Relative, $_.Exception.Message) -ForegroundColor Red
    }
}
if ($planSkip.Count -gt 0) {
    Write-Host ("已清理 LRCS 残留（原目录已一致）: {0}/{1}" -f $cleanedSkip, $planSkip.Count) -ForegroundColor Green
}

# 2) 备份原文件（仅 planBackup）
$backupSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($b in $planBackup) { [void]$backupSet.Add($b.Relative) }
$backupOk  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

if ($planBackup.Count -gt 0) {
    try {
        if (-not (Test-Path $backupDir)) {
            [void][System.IO.Directory]::CreateDirectory($backupDir)
            Write-Host "已创建目录: $backupDir"
        }
    } catch {
        Write-Host "无法创建备份目录: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    $bi = 0
    foreach ($b in $planBackup) {
        $bi++
        if ($bi % 20 -eq 0 -or $bi -eq $planBackup.Count) {
            Write-Progress -Activity "备份原文件" -Status "$bi / $($planBackup.Count)" -PercentComplete (($bi / $planBackup.Count) * 100)
        }
        $dst    = Join-Path $backupDir $b.Relative
        $dstDir = [System.IO.Path]::GetDirectoryName($dst)
        try {
            if (-not (Test-Path $dstDir)) { [void][System.IO.Directory]::CreateDirectory($dstDir) }
            if (Test-Path $dst) {
                $stamp = Get-Date -Format 'yyyyMMddHHmmssfff'
                $dst = "$dst.$stamp"
            }
            Move-Item -Path $b.TargetPath -Destination $dst -Force -ErrorAction Stop
            [void]$backupOk.Add($b.Relative)
        } catch {
            Write-Host ("  备份失败: {0} -> {1}" -f $b.Relative, $_.Exception.Message) -ForegroundColor Red
        }
    }
    Write-Progress -Activity "备份原文件" -Completed
    Write-Host ("已备份原文件到 LRCS_BACKUP: {0}/{1}" -f $backupOk.Count, $planBackup.Count) -ForegroundColor Green
}

# 3) 移回 LRCS 文件
$moveErrors = [System.Collections.Generic.List[object]]::new()
$movedOut   = 0
$toMove     = @($planBackup) + @($planNew)

$mi = 0
foreach ($m in $toMove) {
    $mi++
    if ($mi % 20 -eq 0 -or $mi -eq $toMove.Count) {
        Write-Progress -Activity "移回 LRCS" -Status "$mi / $($toMove.Count)" -PercentComplete (($mi / $toMove.Count) * 100)
    }

    if ($backupSet.Contains($m.Relative) -and -not $backupOk.Contains($m.Relative)) {
        $moveErrors.Add([PSCustomObject]@{ Relative=$m.Relative; Reason="备份失败，跳过移回以免覆盖原文件" })
        continue
    }

    try {
        $dstDir = [System.IO.Path]::GetDirectoryName($m.TargetPath)
        if (-not (Test-Path $dstDir)) { [void][System.IO.Directory]::CreateDirectory($dstDir) }
        Move-Item -Path $m.LrcsPath -Destination $m.TargetPath -Force -ErrorAction Stop
        $movedOut++
    } catch {
        $moveErrors.Add([PSCustomObject]@{ Relative=$m.Relative; Reason=$_.Exception.Message })
    }
}
Write-Progress -Activity "移回 LRCS" -Completed
Write-Host ("已移回原目录: {0}/{1}" -f $movedOut, $toMove.Count) -ForegroundColor Green

if ($moveErrors.Count -gt 0) {
    Write-Host ("移动失败 {0} 个:" -f $moveErrors.Count) -ForegroundColor Red
    foreach ($e in $moveErrors) { Write-Host ("  {0}: {1}" -f $e.Relative, $e.Reason) -ForegroundColor DarkRed }
}

# 4) 清理空 LRCS
try {
    if (Test-Path $lrcsDir) {
        $left = @(Get-ChildItem -Path $lrcsDir -Recurse -File -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) {
            Remove-Item -Path $lrcsDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "已清理空 LRCS 目录。" -ForegroundColor Green
        } else {
            Write-Host "LRCS 中仍有 $($left.Count) 个文件未移出。" -ForegroundColor Yellow
        }
    }
} catch { }

Write-Section "完成"
Write-Host "全部操作完成。" -ForegroundColor Green