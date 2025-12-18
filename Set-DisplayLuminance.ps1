# Set-DisplayLuminance.ps1
# 時刻に基づいてモニター輝度を自動調整（monitor-controller互換TOML形式）

param(
    [string]$ConfigPath = "$PSScriptRoot\config.toml"
)

# TOML簡易パーサー（PowerShellネイティブ対応がないため）
function Import-TomlConfig {
    param([string]$Path)

    $content = Get-Content $Path -Raw
    $config = @{
        ddc_path = ""
        monitors = @()
        schedule = @()
    }

    $currentSection = ""
    $currentItem = @{}

    foreach ($line in $content -split "`n") {
        $line = $line.Trim()

        # コメントや空行をスキップ
        if ($line -eq "" -or $line.StartsWith("#")) { continue }

        # 配列セクション [[monitors]] or [[schedule]]
        if ($line -match '^\[\[(\w+)\]\]$') {
            if ($currentSection -and $currentItem.Count -gt 0) {
                $config[$currentSection] += [PSCustomObject]$currentItem
            }
            $currentSection = $Matches[1]
            $currentItem = @{}
            continue
        }

        # キー = 値
        if ($line -match '^(\w+)\s*=\s*(.+)$') {
            $key = $Matches[1]
            $value = $Matches[2].Trim()

            # 値の型を判定
            if ($value -match '^"(.+)"$') {
                $value = $Matches[1]
            }
            elseif ($value -eq "true") {
                $value = $true
            }
            elseif ($value -eq "false") {
                $value = $false
            }
            elseif ($value -match '^\d+$') {
                $value = [int]$value
            }

            if ($currentSection) {
                $currentItem[$key] = $value
            }
            else {
                $config[$key] = $value
            }
        }
    }

    # 最後のアイテムを追加
    if ($currentSection -and $currentItem.Count -gt 0) {
        $config[$currentSection] += [PSCustomObject]$currentItem
    }

    return [PSCustomObject]$config
}

# 設定ファイル読み込み
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Config file not found: $ConfigPath"
    exit 1
}

$config = Import-TomlConfig $ConfigPath

# ddc.exeパス確認
if (-not (Test-Path $config.ddc_path)) {
    Write-Error "ddc.exe not found: $($config.ddc_path)"
    exit 1
}

# 時刻文字列を分数に変換
function ConvertTo-Minutes {
    param([string]$TimeString)
    $parts = $TimeString -split ':'
    return [int]$parts[0] * 60 + [int]$parts[1]
}

# 線形補間で輝度を計算
function Get-InterpolatedBrightness {
    param(
        [int]$CurrentMinutes,
        [array]$Schedule
    )

    if ($Schedule.Count -eq 0) { return $null }
    if ($Schedule.Count -eq 1) { return $Schedule[0].brightness }

    # スケジュールを時刻順にソート
    $sorted = $Schedule | Sort-Object { ConvertTo-Minutes $_.time }

    # 現在時刻がどの区間にあるか探す
    for ($i = 0; $i -lt $sorted.Count; $i++) {
        $current = $sorted[$i]
        $next = if ($i -lt $sorted.Count - 1) { $sorted[$i + 1] } else { $sorted[0] }

        $currentMin = ConvertTo-Minutes $current.time
        $nextMin = ConvertTo-Minutes $next.time

        # 日をまたぐ場合の処理
        if ($nextMin -le $currentMin) {
            $nextMin += 1440  # 24時間 = 1440分
        }

        $checkTime = $CurrentMinutes
        if ($i -eq $sorted.Count - 1 -and $CurrentMinutes -lt $currentMin) {
            $checkTime += 1440
        }

        if ($checkTime -ge $currentMin -and $checkTime -lt $nextMin) {
            # 線形補間
            $ratio = ($checkTime - $currentMin) / ($nextMin - $currentMin)
            $brightness = $current.brightness + ($next.brightness - $current.brightness) * $ratio
            return [int][Math]::Round($brightness)
        }
    }

    # フォールバック: 最初のエントリの輝度
    return $sorted[0].brightness
}

# 現在時刻
$now = Get-Date
$currentMinutes = $now.Hour * 60 + $now.Minute

# 輝度計算
$targetBrightness = Get-InterpolatedBrightness -CurrentMinutes $currentMinutes -Schedule $config.schedule

if ($null -eq $targetBrightness) {
    Write-Warning "No schedule found"
    exit 0
}

# 有効なモニターのみ対象
$enabledMonitors = $config.monitors | Where-Object { $_.enabled }

Write-Host "[$($now.ToString('yyyy-MM-dd HH:mm:ss'))] Setting brightness to $targetBrightness%"

$hasError = $false

if ($enabledMonitors.Count -eq 0) {
    # モニター指定がない場合は全モニター
    & $config.ddc_path setall $targetBrightness
    if ($LASTEXITCODE -ne 0) { $hasError = $true }
}
else {
    foreach ($monitor in $enabledMonitors) {
        & $config.ddc_path set $monitor.display $targetBrightness
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Failed to set brightness for monitor $($monitor.display) ($($monitor.name))"
            $hasError = $true
        }
    }
}

if ($hasError) {
    Write-Warning "Some monitors may not support DDC-CI"
}

Write-Host "Done"
