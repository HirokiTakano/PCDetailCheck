@echo off
setlocal EnableExtensions
chcp 65001 >nul
title PC Spec Viewer

echo PC Spec Viewer を起動しています...

set "WORKDIR=%TEMP%\PcSpecViewer"
set "PSSCRIPT=%WORKDIR%\PcSpecViewer.ps1"

if not exist "%WORKDIR%" (
  mkdir "%WORKDIR%" >nul 2>&1
)

if not exist "%WORKDIR%" (
  echo 一時フォルダーを作成できませんでした。
  pause
  endlocal
  exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& { param([string]$source, [string]$dest) try { $marker = '__POWER' + 'SHELL__'; $text = [System.IO.File]::ReadAllText($source, [System.Text.Encoding]::UTF8); $idx = $text.LastIndexOf($marker); if ($idx -lt 0) { throw 'PowerShell marker not found.' }; $script = $text.Substring($idx + $marker.Length); $script = $script -replace '^\r?\n', ''; $utf8Bom = New-Object System.Text.UTF8Encoding($true); [System.IO.File]::WriteAllText($dest, $script, $utf8Bom); exit 0 } catch { Write-Error $_; exit 1 } }" "%~f0" "%PSSCRIPT%"

if errorlevel 1 (
  echo PowerShellスクリプトの準備中にエラーが発生しました。
  pause
  endlocal
  exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PSSCRIPT%"
set "RUN_CODE=%ERRORLEVEL%"

if %RUN_CODE% EQU 0 (
  echo.
  echo ブラウザでPCスペックレポートを表示しました。
  echo このウィンドウは閉じても構いません。
  timeout /t 8 /nobreak >nul 2>nul
) else (
  echo.
  echo PC情報の表示中にエラーが発生しました。
  echo デスクトップに PC-Spec-Report.txt が作成されているか確認してください。
  pause
)

endlocal
exit /b %RUN_CODE%

__POWERSHELL__
$ErrorActionPreference = 'Continue'

function Get-DisplayValue {
    param($Value)

    if ($null -eq $Value) {
        return 'N/A'
    }

    if ($Value -is [array]) {
        if ($Value.Count -eq 0) {
            return 'N/A'
        }
        return (($Value | ForEach-Object { Get-DisplayValue $_ }) -join ', ')
    }

    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) {
        return 'N/A'
    }

    return $text.Trim()
}

function ConvertTo-HtmlText {
    param($Value)
    return [System.Net.WebUtility]::HtmlEncode((Get-DisplayValue $Value))
}

function Get-RedactedText {
    return '非表示（共有保護）'
}

function ConvertTo-PublicSafeName {
    param($Value)

    $text = Get-DisplayValue $Value
    if ($text -eq 'N/A') {
        return 'N/A'
    }

    return Get-RedactedText
}

function ConvertTo-PublicSafeIp {
    param($Value)

    if ($null -eq $Value) {
        return 'N/A'
    }

    if ($Value -is [array]) {
        $items = @()
        foreach ($item in $Value) {
            $items += ConvertTo-PublicSafeIp $item
        }
        $items = @($items | Where-Object { $_ -ne 'N/A' } | Select-Object -Unique)
        if ($items.Count -eq 0) {
            return 'N/A'
        }
        return ($items -join ', ')
    }

    $text = Get-DisplayValue $Value
    if ($text -eq 'N/A') {
        return 'N/A'
    }

    if ($text -match ',') {
        $items = @()
        foreach ($item in ($text -split '\s*,\s*')) {
            $items += ConvertTo-PublicSafeIp $item
        }
        $items = @($items | Where-Object { $_ -ne 'N/A' } | Select-Object -Unique)
        if ($items.Count -eq 0) {
            return 'N/A'
        }
        return ($items -join ', ')
    }

    if ($text -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') {
        return ('{0}.{1}.x.x' -f $Matches[1], $Matches[2])
    }

    if ($text -match ':') {
        return 'IPv6（非表示）'
    }

    return Get-RedactedText
}

function Protect-PcSpecDataForPublic {
    param($Report)

    $Report.Computer.Name = ConvertTo-PublicSafeName $Report.Computer.Name
    $Report.Computer.User = ConvertTo-PublicSafeName $Report.Computer.User

    foreach ($disk in $Report.Disks) {
        if ((Get-DisplayValue $disk.Label) -ne 'N/A') {
            $disk.Label = Get-RedactedText
        }
    }

    foreach ($net in $Report.Network) {
        $net.IPv4 = ConvertTo-PublicSafeIp $net.IPv4
        $net.IPv6 = ConvertTo-PublicSafeIp $net.IPv6
        $net.Gateway = ConvertTo-PublicSafeIp $net.Gateway
        $net.DNS = ConvertTo-PublicSafeIp $net.DNS
        $net.MACAddress = Get-RedactedText
    }

    $Report.BIOS.SerialNumber = '標準では非表示'
    return $Report
}

function Convert-BytesToReadableSize {
    param($Bytes)

    if ($null -eq $Bytes) {
        return 'N/A'
    }

    try {
        $size = [double]$Bytes
        if ($size -lt 0) {
            return 'N/A'
        }

        $units = @('B', 'KB', 'MB', 'GB', 'TB', 'PB')
        $index = 0
        while (($size -ge 1024) -and ($index -lt ($units.Length - 1))) {
            $size = $size / 1024
            $index++
        }

        if ($index -eq 0) {
            return ('{0:N0} {1}' -f $size, $units[$index])
        }

        return ('{0:N1} {1}' -f $size, $units[$index])
    } catch {
        return 'N/A'
    }
}

function Convert-CimToDateTime {
    param($Value)

    if ($null -eq $Value) {
        return $null
    }

    try {
        if ($Value -is [datetime]) {
            return $Value
        }

        $text = [string]$Value
        if ([string]::IsNullOrWhiteSpace($text)) {
            return $null
        }

        if ($text -match '^\d{14}') {
            return [System.Management.ManagementDateTimeConverter]::ToDateTime($text)
        }

        return [datetime]$text
    } catch {
        return $null
    }
}

function Convert-DateTimeFromCim {
    param($Value)

    $date = Convert-CimToDateTime $Value
    if ($null -eq $date) {
        return 'N/A'
    }

    return $date.ToString('yyyy-MM-dd HH:mm:ss')
}

function Convert-TimeSpanToReadable {
    param([TimeSpan]$TimeSpan)

    if ($null -eq $TimeSpan) {
        return 'N/A'
    }

    return ('{0}日 {1}時間 {2}分' -f [int]$TimeSpan.TotalDays, $TimeSpan.Hours, $TimeSpan.Minutes)
}

function Get-SafePercent {
    param($Used, $Total)

    try {
        $usedValue = [double]$Used
        $totalValue = [double]$Total
        if ($totalValue -le 0) {
            return 0
        }
        $percent = [math]::Round(($usedValue / $totalValue) * 100, 0)
        if ($percent -lt 0) { return 0 }
        if ($percent -gt 100) { return 100 }
        return [int]$percent
    } catch {
        return 0
    }
}

function Get-BatteryStatusText {
    param($Status)

    if ($null -eq $Status) {
        return 'N/A'
    }

    try {
        switch ([int]$Status) {
            1 { return '放電中' }
            2 { return 'AC電源に接続中' }
            3 { return '満充電' }
            4 { return '残量低下' }
            5 { return '残量わずか' }
            6 { return '充電中' }
            7 { return '充電中（高残量）' }
            8 { return '充電中（低残量）' }
            9 { return '充電中（残量わずか）' }
            10 { return '不明' }
            11 { return '一部充電済み' }
            default { return 'N/A' }
        }
    } catch {
        return 'N/A'
    }
}

function Add-CollectionError {
    param(
        [System.Collections.ArrayList]$Errors,
        [string]$Area,
        $Exception
    )

    $message = '不明なエラー'
    if ($null -ne $Exception) {
        if ($null -ne $Exception.Exception) {
            $message = $Exception.Exception.Message
        } else {
            $message = [string]$Exception
        }
    }

    [void]$Errors.Add(('{0}: {1}' -f $Area, $message))
}

function Get-PcSpecData {
    $errors = New-Object System.Collections.ArrayList

    $report = [pscustomobject][ordered]@{
        GeneratedAt = Get-Date
        PowerShell = [pscustomobject][ordered]@{
            Version = $PSVersionTable.PSVersion.ToString()
            Edition = (Get-DisplayValue $PSVersionTable.PSEdition)
        }
        Computer = [pscustomobject][ordered]@{
            Name = (Get-DisplayValue $env:COMPUTERNAME)
            User = (Get-DisplayValue $env:USERNAME)
            Manufacturer = 'N/A'
            Model = 'N/A'
            SystemType = 'N/A'
            Locale = (Get-DisplayValue (Get-Culture).Name)
        }
        OS = [pscustomobject][ordered]@{
            Caption = 'N/A'
            Version = 'N/A'
            BuildNumber = 'N/A'
            Architecture = 'N/A'
            InstallDate = 'N/A'
            LastBootUpTime = 'N/A'
            Uptime = 'N/A'
            SystemDrive = 'N/A'
            Locale = (Get-DisplayValue (Get-Culture).DisplayName)
        }
        CPU = [pscustomobject][ordered]@{
            Name = 'N/A'
            Manufacturer = 'N/A'
            Cores = 'N/A'
            LogicalProcessors = 'N/A'
            MaxClockMHz = 'N/A'
        }
        Memory = [pscustomobject][ordered]@{
            TotalBytes = 0
            FreeBytes = 0
            UsedBytes = 0
            Total = 'N/A'
            Free = 'N/A'
            Used = 'N/A'
            UsedPercent = 0
            SlotSummary = 'N/A'
        }
        MemoryModules = @()
        Disks = @()
        PhysicalDisks = @()
        GPUs = @()
        Network = @()
        Battery = [pscustomobject][ordered]@{
            Present = $false
            Summary = '検出されませんでした'
            ChargePercent = 'N/A'
            Status = 'N/A'
        }
        BIOS = [pscustomobject][ordered]@{
            Manufacturer = 'N/A'
            Version = 'N/A'
            ReleaseDate = 'N/A'
            SerialNumber = '標準では非表示'
        }
        Display = [pscustomobject][ordered]@{
            Resolution = 'N/A'
        }
        CollectionErrors = @()
    }

    try {
        $computerSystem = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $report.Computer.Manufacturer = Get-DisplayValue $computerSystem.Manufacturer
        $report.Computer.Model = Get-DisplayValue $computerSystem.Model
        $report.Computer.SystemType = Get-DisplayValue $computerSystem.SystemType
    } catch {
        Add-CollectionError $errors 'PC基本情報' $_
    }

    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $report.OS.Caption = Get-DisplayValue $os.Caption
        $report.OS.Version = Get-DisplayValue $os.Version
        $report.OS.BuildNumber = Get-DisplayValue $os.BuildNumber
        $report.OS.Architecture = Get-DisplayValue $os.OSArchitecture
        $report.OS.InstallDate = Convert-DateTimeFromCim $os.InstallDate
        $report.OS.LastBootUpTime = Convert-DateTimeFromCim $os.LastBootUpTime
        $report.OS.SystemDrive = Get-DisplayValue $os.SystemDrive

        $bootDate = Convert-CimToDateTime $os.LastBootUpTime
        if ($null -ne $bootDate) {
            $report.OS.Uptime = Convert-TimeSpanToReadable ((Get-Date) - $bootDate)
        }

        $totalBytes = [double]$os.TotalVisibleMemorySize * 1KB
        $freeBytes = [double]$os.FreePhysicalMemory * 1KB
        $usedBytes = [math]::Max(0.0, ($totalBytes - $freeBytes))
        $report.Memory.TotalBytes = $totalBytes
        $report.Memory.FreeBytes = $freeBytes
        $report.Memory.UsedBytes = $usedBytes
        $report.Memory.Total = Convert-BytesToReadableSize $totalBytes
        $report.Memory.Free = Convert-BytesToReadableSize $freeBytes
        $report.Memory.Used = Convert-BytesToReadableSize $usedBytes
        $report.Memory.UsedPercent = Get-SafePercent $usedBytes $totalBytes
    } catch {
        Add-CollectionError $errors 'OS・メモリ情報' $_
    }

    try {
        $processor = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        if ($null -ne $processor) {
            $report.CPU.Name = Get-DisplayValue $processor.Name
            $report.CPU.Manufacturer = Get-DisplayValue $processor.Manufacturer
            $report.CPU.Cores = Get-DisplayValue $processor.NumberOfCores
            $report.CPU.LogicalProcessors = Get-DisplayValue $processor.NumberOfLogicalProcessors
            $report.CPU.MaxClockMHz = Get-DisplayValue $processor.MaxClockSpeed
        }
    } catch {
        Add-CollectionError $errors 'CPU情報' $_
    }

    try {
        $modules = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $moduleItems = @()
        foreach ($module in $modules) {
            $moduleItems += [pscustomobject][ordered]@{
                Bank = Get-DisplayValue $module.BankLabel
                Slot = Get-DisplayValue $module.DeviceLocator
                Capacity = Convert-BytesToReadableSize $module.Capacity
                SpeedMHz = Get-DisplayValue $module.Speed
                Manufacturer = Get-DisplayValue $module.Manufacturer
                PartNumber = Get-DisplayValue $module.PartNumber
            }
        }
        $report.MemoryModules = @($moduleItems)
        if ($moduleItems.Count -gt 0) {
            $report.Memory.SlotSummary = ('{0}枚' -f $moduleItems.Count)
        }
    } catch {
        Add-CollectionError $errors 'メモリスロット情報' $_
    }

    try {
        $logicalDisks = @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop)
        $diskItems = @()
        foreach ($disk in $logicalDisks) {
            $size = 0
            $free = 0
            if ($null -ne $disk.Size) { $size = [double]$disk.Size }
            if ($null -ne $disk.FreeSpace) { $free = [double]$disk.FreeSpace }
            $used = [math]::Max(0.0, ($size - $free))
            $diskItems += [pscustomobject][ordered]@{
                DriveLetter = Get-DisplayValue $disk.DeviceID
                Label = Get-DisplayValue $disk.VolumeName
                FileSystem = Get-DisplayValue $disk.FileSystem
                TotalBytes = $size
                FreeBytes = $free
                UsedBytes = $used
                Total = Convert-BytesToReadableSize $size
                Free = Convert-BytesToReadableSize $free
                Used = Convert-BytesToReadableSize $used
                UsedPercent = Get-SafePercent $used $size
            }
        }
        $report.Disks = @($diskItems)
    } catch {
        Add-CollectionError $errors 'ディスク情報' $_
    }

    try {
        $physicalDisks = @(Get-CimInstance Win32_DiskDrive -ErrorAction Stop)
        $physicalDiskItems = @()
        foreach ($drive in $physicalDisks) {
            $physicalDiskItems += [pscustomobject][ordered]@{
                Model = Get-DisplayValue $drive.Model
                InterfaceType = Get-DisplayValue $drive.InterfaceType
                MediaType = Get-DisplayValue $drive.MediaType
                Size = Convert-BytesToReadableSize $drive.Size
            }
        }
        $report.PhysicalDisks = @($physicalDiskItems)
    } catch {
        Add-CollectionError $errors '物理ディスク情報' $_
    }

    try {
        $videoControllers = @(Get-CimInstance Win32_VideoController -ErrorAction Stop)
        $gpuItems = @()
        $resolutions = @()
        foreach ($gpu in $videoControllers) {
            $adapterRam = 'N/A'
            if ($null -ne $gpu.AdapterRAM) {
                try {
                    $adapterRamValue = [double]$gpu.AdapterRAM
                    if ($adapterRamValue -gt 0) {
                        $adapterRam = Convert-BytesToReadableSize $adapterRamValue
                    }
                } catch {
                    $adapterRam = 'N/A'
                }
            }

            $resolution = 'N/A'
            if (($null -ne $gpu.CurrentHorizontalResolution) -and ($null -ne $gpu.CurrentVerticalResolution)) {
                $resolution = ('{0} x {1}' -f $gpu.CurrentHorizontalResolution, $gpu.CurrentVerticalResolution)
                $resolutions += $resolution
            }

            $gpuItems += [pscustomobject][ordered]@{
                Name = Get-DisplayValue $gpu.Name
                Manufacturer = Get-DisplayValue $gpu.AdapterCompatibility
                DriverVersion = Get-DisplayValue $gpu.DriverVersion
                VideoMemory = $adapterRam
                Resolution = $resolution
            }
        }
        $report.GPUs = @($gpuItems)
        if ($resolutions.Count -gt 0) {
            $report.Display.Resolution = (($resolutions | Select-Object -Unique) -join ', ')
        }
    } catch {
        Add-CollectionError $errors 'GPU・ディスプレイ情報' $_
    }

    try {
        $networkConfigs = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "IPEnabled=True" -ErrorAction Stop)
        $networkItems = @()
        foreach ($net in $networkConfigs) {
            $addresses = @($net.IPAddress)
            $ipv4 = @($addresses | Where-Object { ($_ -notmatch ':') -and ($_ -notmatch '^169\.254\.') })
            $ipv6 = @($addresses | Where-Object { $_ -match ':' })
            $networkItems += [pscustomobject][ordered]@{
                Description = Get-DisplayValue $net.Description
                IPv4 = Get-DisplayValue $ipv4
                IPv6 = Get-DisplayValue $ipv6
                Gateway = Get-DisplayValue $net.DefaultIPGateway
                DNS = Get-DisplayValue $net.DNSServerSearchOrder
                MACAddress = Get-DisplayValue $net.MACAddress
                DHCPEnabled = Get-DisplayValue $net.DHCPEnabled
            }
        }
        $report.Network = @($networkItems)
    } catch {
        Add-CollectionError $errors 'ネットワーク情報' $_
    }

    try {
        $batteries = @(Get-CimInstance Win32_Battery -ErrorAction Stop)
        if ($batteries.Count -gt 0) {
            $battery = $batteries | Select-Object -First 1
            $charge = Get-DisplayValue $battery.EstimatedChargeRemaining
            $status = Get-BatteryStatusText $battery.BatteryStatus
            $report.Battery.Present = $true
            $report.Battery.ChargePercent = $charge
            $report.Battery.Status = $status
            $report.Battery.Summary = ('{0}% - {1}' -f $charge, $status)
        }
    } catch {
        $report.Battery.Summary = '検出されませんでした'
    }

    try {
        $bios = Get-CimInstance Win32_BIOS -ErrorAction Stop
        $report.BIOS.Manufacturer = Get-DisplayValue $bios.Manufacturer
        $report.BIOS.Version = Get-DisplayValue $bios.SMBIOSBIOSVersion
        if ($report.BIOS.Version -eq 'N/A') {
            $report.BIOS.Version = Get-DisplayValue $bios.BIOSVersion
        }
        $report.BIOS.ReleaseDate = Convert-DateTimeFromCim $bios.ReleaseDate
        $report.BIOS.SerialNumber = '標準では非表示'
    } catch {
        Add-CollectionError $errors 'BIOS情報' $_
    }

    $report.CollectionErrors = @($errors)
    return (Protect-PcSpecDataForPublic $report)
}

function Get-OverallStatus {
    param($Report)

    $memoryBytes = 0
    try { $memoryBytes = [double]$Report.Memory.TotalBytes } catch { $memoryBytes = 0 }
    $memoryGB = $memoryBytes / 1GB

    $systemDisk = $Report.Disks | Where-Object { $_.DriveLetter -eq 'C:' } | Select-Object -First 1
    if ($null -eq $systemDisk) {
        $systemDisk = $Report.Disks | Select-Object -First 1
    }

    $freeGB = 0
    if ($null -ne $systemDisk) {
        try { $freeGB = [double]$systemDisk.FreeBytes / 1GB } catch { $freeGB = 0 }
    }

    if (($memoryGB -ge 16) -and ($freeGB -ge 100)) {
        return '快適'
    }

    if (($memoryGB -ge 8) -and ($freeGB -ge 30)) {
        return '標準'
    }

    return '確認推奨'
}

function New-TableRows {
    param($Values)

    $rows = @()
    foreach ($entry in $Values.GetEnumerator()) {
        $rows += ('<tr><th>{0}</th><td>{1}</td></tr>' -f (ConvertTo-HtmlText $entry.Key), (ConvertTo-HtmlText $entry.Value))
    }

    if ($rows.Count -eq 0) {
        return '<tr><td colspan="2">N/A</td></tr>'
    }

    return ($rows -join "`r`n")
}

function New-PcSpecHtml {
    param($Report)

    $generatedAt = ConvertTo-HtmlText $Report.GeneratedAt.ToString('yyyy-MM-dd HH:mm:ss')
    $deviceName = ConvertTo-HtmlText $Report.Computer.Name
    $userName = ConvertTo-HtmlText $Report.Computer.User
    $osCaption = ConvertTo-HtmlText $Report.OS.Caption
    $osVersion = ConvertTo-HtmlText ('バージョン {0} / ビルド {1}' -f (Get-DisplayValue $Report.OS.Version), (Get-DisplayValue $Report.OS.BuildNumber))
    $status = ConvertTo-HtmlText (Get-OverallStatus $Report)

    $cpuName = ConvertTo-HtmlText $Report.CPU.Name
    $cpuSpec = ConvertTo-HtmlText ('{0}コア / {1}スレッド' -f (Get-DisplayValue $Report.CPU.Cores), (Get-DisplayValue $Report.CPU.LogicalProcessors))
    $memoryTotal = ConvertTo-HtmlText $Report.Memory.Total
    $memoryUsed = ConvertTo-HtmlText ('使用中 {0} ({1}%)' -f (Get-DisplayValue $Report.Memory.Used), (Get-DisplayValue $Report.Memory.UsedPercent))
    $memoryPercent = [int]$Report.Memory.UsedPercent

    $systemDisk = $Report.Disks | Where-Object { $_.DriveLetter -eq 'C:' } | Select-Object -First 1
    if ($null -eq $systemDisk) {
        $systemDisk = $Report.Disks | Select-Object -First 1
    }

    if ($null -ne $systemDisk) {
        $diskTitle = ConvertTo-HtmlText ('{0} {1}' -f (Get-DisplayValue $systemDisk.DriveLetter), (Get-DisplayValue $systemDisk.Total))
        $diskSub = ConvertTo-HtmlText ('空き {0} / 使用率 {1}%' -f (Get-DisplayValue $systemDisk.Free), (Get-DisplayValue $systemDisk.UsedPercent))
        $diskPercent = [int]$systemDisk.UsedPercent
    } else {
        $diskTitle = 'N/A'
        $diskSub = 'N/A'
        $diskPercent = 0
    }

    $gpu = $Report.GPUs | Select-Object -First 1
    if ($null -ne $gpu) {
        $gpuTitle = ConvertTo-HtmlText $gpu.Name
        $gpuSub = ConvertTo-HtmlText ('ドライバー {0}' -f (Get-DisplayValue $gpu.DriverVersion))
    } else {
        $gpuTitle = 'N/A'
        $gpuSub = 'N/A'
    }

    $network = $Report.Network | Select-Object -First 1
    if ($null -ne $network) {
        $networkTitle = ConvertTo-HtmlText $network.Description
        $networkSub = ConvertTo-HtmlText ('IPv4 {0}' -f (Get-DisplayValue $network.IPv4))
    } else {
        $networkTitle = 'N/A'
        $networkSub = 'N/A'
    }

    $displayResolution = ConvertTo-HtmlText $Report.Display.Resolution
    $batterySummary = ConvertTo-HtmlText $Report.Battery.Summary

    $osRows = New-TableRows ([ordered]@{
        'Windows' = $Report.OS.Caption
        'バージョン' = $Report.OS.Version
        'ビルド番号' = $Report.OS.BuildNumber
        'アーキテクチャ' = $Report.OS.Architecture
        'インストール日時' = $Report.OS.InstallDate
        '最終起動日時' = $Report.OS.LastBootUpTime
        '稼働時間' = $Report.OS.Uptime
        'システムドライブ' = $Report.OS.SystemDrive
        'ロケール' = $Report.OS.Locale
        'PowerShell' = ('{0} ({1})' -f (Get-DisplayValue $Report.PowerShell.Version), (Get-DisplayValue $Report.PowerShell.Edition))
    })

    $computerRows = New-TableRows ([ordered]@{
        'PC名' = $Report.Computer.Name
        'ユーザー名' = $Report.Computer.User
        'メーカー' = $Report.Computer.Manufacturer
        'モデル' = $Report.Computer.Model
        'システム種別' = $Report.Computer.SystemType
        'システムロケール' = $Report.Computer.Locale
    })

    $cpuRows = New-TableRows ([ordered]@{
        '名前' = $Report.CPU.Name
        'メーカー' = $Report.CPU.Manufacturer
        '物理コア数' = $Report.CPU.Cores
        '論理プロセッサ数' = $Report.CPU.LogicalProcessors
        '最大クロック' = ('{0} MHz' -f (Get-DisplayValue $Report.CPU.MaxClockMHz))
    })

    $memoryRows = New-TableRows ([ordered]@{
        '合計' = $Report.Memory.Total
        '使用中' = $Report.Memory.Used
        '空き' = $Report.Memory.Free
        '使用率' = ('{0}%' -f (Get-DisplayValue $Report.Memory.UsedPercent))
        'スロット' = $Report.Memory.SlotSummary
    })

    $memoryModuleRows = @()
    foreach ($module in $Report.MemoryModules) {
        $memoryModuleRows += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f (ConvertTo-HtmlText $module.Slot), (ConvertTo-HtmlText $module.Capacity), (ConvertTo-HtmlText $module.SpeedMHz), (ConvertTo-HtmlText $module.Manufacturer), (ConvertTo-HtmlText $module.PartNumber))
    }
    if ($memoryModuleRows.Count -eq 0) {
        $memoryModuleRows = @('<tr><td colspan="5">N/A</td></tr>')
    }
    $memoryModuleRowsHtml = $memoryModuleRows -join "`r`n"

    $diskRows = @()
    foreach ($disk in $Report.Disks) {
        $diskRows += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td><div class="mini-bar"><span style="width:{5}%"></span></div>{5}%</td></tr>' -f (ConvertTo-HtmlText $disk.DriveLetter), (ConvertTo-HtmlText $disk.Label), (ConvertTo-HtmlText $disk.FileSystem), (ConvertTo-HtmlText $disk.Total), (ConvertTo-HtmlText $disk.Free), (ConvertTo-HtmlText $disk.UsedPercent))
    }
    if ($diskRows.Count -eq 0) {
        $diskRows = @('<tr><td colspan="6">N/A</td></tr>')
    }
    $diskRowsHtml = $diskRows -join "`r`n"

    $physicalDiskRows = @()
    foreach ($drive in $Report.PhysicalDisks) {
        $physicalDiskRows += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (ConvertTo-HtmlText $drive.Model), (ConvertTo-HtmlText $drive.InterfaceType), (ConvertTo-HtmlText $drive.MediaType), (ConvertTo-HtmlText $drive.Size))
    }
    if ($physicalDiskRows.Count -eq 0) {
        $physicalDiskRows = @('<tr><td colspan="4">N/A</td></tr>')
    }
    $physicalDiskRowsHtml = $physicalDiskRows -join "`r`n"

    $gpuRows = @()
    foreach ($item in $Report.GPUs) {
        $gpuRows += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f (ConvertTo-HtmlText $item.Name), (ConvertTo-HtmlText $item.Manufacturer), (ConvertTo-HtmlText $item.DriverVersion), (ConvertTo-HtmlText $item.VideoMemory), (ConvertTo-HtmlText $item.Resolution))
    }
    if ($gpuRows.Count -eq 0) {
        $gpuRows = @('<tr><td colspan="5">N/A</td></tr>')
    }
    $gpuRowsHtml = $gpuRows -join "`r`n"

    $networkRows = @()
    foreach ($item in $Report.Network) {
        $networkRows += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td></tr>' -f (ConvertTo-HtmlText $item.Description), (ConvertTo-HtmlText $item.IPv4), (ConvertTo-HtmlText $item.Gateway), (ConvertTo-HtmlText $item.DNS), (ConvertTo-HtmlText $item.MACAddress), (ConvertTo-HtmlText $item.DHCPEnabled))
    }
    if ($networkRows.Count -eq 0) {
        $networkRows = @('<tr><td colspan="6">N/A</td></tr>')
    }
    $networkRowsHtml = $networkRows -join "`r`n"

    $batteryRows = New-TableRows ([ordered]@{
        'バッテリー' = $Report.Battery.Summary
        '残量' = $Report.Battery.ChargePercent
        '状態' = $Report.Battery.Status
    })

    $biosRows = New-TableRows ([ordered]@{
        'メーカー' = $Report.BIOS.Manufacturer
        'バージョン' = $Report.BIOS.Version
        'リリース日' = $Report.BIOS.ReleaseDate
        'シリアル番号' = $Report.BIOS.SerialNumber
    })

    $errorRows = @()
    foreach ($message in $Report.CollectionErrors) {
        $errorRows += ('<li>{0}</li>' -f (ConvertTo-HtmlText $message))
    }
    if ($errorRows.Count -eq 0) {
        $errorRows = @('<li>取得エラーはありません。</li>')
    }
    $errorRowsHtml = $errorRows -join "`r`n"

@"
<!DOCTYPE html>
<html lang="ja">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>PC Spec Viewer</title>
<style>
:root {
  color-scheme: dark;
  --bg0: #07090d;
  --bg1: #10131a;
  --panel: rgba(255,255,255,0.09);
  --panel-strong: rgba(255,255,255,0.13);
  --line: rgba(255,255,255,0.15);
  --text: #f5f7fb;
  --muted: #b7c0d6;
  --accent: #78b4ff;
  --accent2: #50e3c2;
  --warn: #ffd166;
  --danger: #ff8a9a;
}
* { box-sizing: border-box; }
body {
  margin: 0;
  font-family: "Segoe UI", "Yu Gothic UI", "Meiryo", sans-serif;
  background:
    radial-gradient(circle at 18% 0%, rgba(80, 227, 194, 0.22), transparent 34%),
    radial-gradient(circle at 82% 8%, rgba(120, 180, 255, 0.24), transparent 32%),
    linear-gradient(145deg, #263859, #10131a 52%, #07090d);
  color: var(--text);
  min-height: 100vh;
}
.container {
  max-width: 1180px;
  margin: 0 auto;
  padding: 32px;
}
.hero {
  border-radius: 24px;
  padding: 30px;
  background: linear-gradient(135deg, rgba(255,255,255,0.13), rgba(255,255,255,0.06));
  border: 1px solid var(--line);
  box-shadow: 0 20px 60px rgba(0,0,0,0.35);
  backdrop-filter: blur(12px);
}
.hero-top {
  display: flex;
  justify-content: space-between;
  gap: 20px;
  align-items: flex-start;
  flex-wrap: wrap;
}
h1 {
  margin: 0;
  font-size: 42px;
  line-height: 1.1;
  letter-spacing: 0;
}
.subtitle {
  margin: 10px 0 0;
  color: var(--muted);
  font-size: 18px;
}
.hero-meta {
  display: grid;
  gap: 8px;
  color: var(--muted);
  min-width: 260px;
}
.badge {
  display: inline-flex;
  align-items: center;
  width: fit-content;
  padding: 6px 11px;
  border-radius: 999px;
  background: rgba(120,180,255,0.18);
  border: 1px solid rgba(120,180,255,0.32);
  color: #dcecff;
  font-weight: 700;
  font-size: 13px;
}
.badge.warn {
  color: #fff2c2;
  background: rgba(255,209,102,0.16);
  border-color: rgba(255,209,102,0.35);
}
.grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(230px, 1fr));
  gap: 18px;
  margin-top: 22px;
}
.card {
  border-radius: 20px;
  padding: 20px;
  background: var(--panel);
  border: 1px solid var(--line);
  min-height: 150px;
  overflow: hidden;
}
.card-label {
  color: var(--muted);
  font-size: 13px;
  text-transform: uppercase;
  letter-spacing: 0;
  display: flex;
  align-items: center;
  gap: 8px;
}
.icon {
  width: 22px;
  height: 22px;
  border-radius: 8px;
  display: inline-block;
  background: linear-gradient(135deg, var(--accent), var(--accent2));
  box-shadow: 0 8px 20px rgba(80,227,194,0.2);
  flex: 0 0 auto;
}
.value {
  font-size: 27px;
  line-height: 1.18;
  font-weight: 800;
  margin-top: 14px;
  overflow-wrap: anywhere;
}
.subvalue {
  color: var(--muted);
  margin-top: 10px;
  line-height: 1.45;
  overflow-wrap: anywhere;
}
.section {
  margin-top: 28px;
}
.section h2 {
  margin: 0 0 14px;
  font-size: 22px;
  letter-spacing: 0;
}
.overview {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(280px, 1fr));
  gap: 18px;
}
.meter {
  background: rgba(0,0,0,0.22);
  border: 1px solid rgba(255,255,255,0.12);
  height: 14px;
  border-radius: 999px;
  overflow: hidden;
  margin-top: 16px;
}
.meter span,
.mini-bar span {
  display: block;
  height: 100%;
  border-radius: inherit;
  background: linear-gradient(90deg, var(--accent2), var(--accent));
}
.mini-bar {
  width: 150px;
  max-width: 100%;
  display: inline-block;
  vertical-align: middle;
  margin-right: 8px;
  height: 8px;
  border-radius: 999px;
  background: rgba(255,255,255,0.12);
  overflow: hidden;
}
details {
  border: 1px solid var(--line);
  border-radius: 16px;
  background: rgba(255,255,255,0.07);
  margin-top: 12px;
  overflow: hidden;
}
summary {
  cursor: pointer;
  padding: 16px 18px;
  font-weight: 800;
}
.detail-body {
  padding: 0 18px 18px;
}
table {
  width: 100%;
  border-collapse: collapse;
  overflow: hidden;
}
th, td {
  border-top: 1px solid rgba(255,255,255,0.1);
  padding: 11px 10px;
  text-align: left;
  vertical-align: top;
  line-height: 1.45;
  overflow-wrap: anywhere;
}
th {
  width: 220px;
  color: #dbe7ff;
  font-weight: 700;
}
td {
  color: #eef3ff;
}
.notice {
  border-radius: 18px;
  padding: 18px;
  border: 1px solid rgba(255,209,102,0.32);
  background: rgba(255,209,102,0.11);
  color: #fff6d8;
}
.notice p {
  margin: 8px 0 0;
  line-height: 1.65;
}
.muted {
  color: var(--muted);
}
ul {
  margin: 8px 0 0;
  padding-left: 22px;
  color: var(--muted);
}
@media (max-width: 680px) {
  .container { padding: 18px; }
  .hero { padding: 22px; border-radius: 20px; }
  h1 { font-size: 32px; }
  .value { font-size: 23px; }
  th, td { display: block; width: 100%; }
  td { padding-top: 0; }
}
</style>
</head>
<body>
  <main class="container">
    <section class="hero">
      <div class="hero-top">
        <div>
          <h1>PC Spec Viewer</h1>
          <p class="subtitle">公開向け・共有保護済みPCスペック診断レポート</p>
        </div>
        <div class="hero-meta">
          <span class="badge">$status</span>
          <span>作成日時: $generatedAt</span>
          <span>PC名: $deviceName</span>
          <span>$osCaption</span>
          <span>$osVersion</span>
        </div>
      </div>
    </section>

    <section class="grid" aria-label="概要カード">
      <article class="card">
        <div class="card-label"><span class="icon"></span>OS</div>
        <div class="value">$osCaption</div>
        <div class="subvalue">$osVersion</div>
      </article>
      <article class="card">
        <div class="card-label"><span class="icon"></span>CPU</div>
        <div class="value">$cpuName</div>
        <div class="subvalue">$cpuSpec</div>
      </article>
      <article class="card">
        <div class="card-label"><span class="icon"></span>メモリ</div>
        <div class="value">$memoryTotal</div>
        <div class="subvalue">$memoryUsed</div>
      </article>
      <article class="card">
        <div class="card-label"><span class="icon"></span>ディスク</div>
        <div class="value">$diskTitle</div>
        <div class="subvalue">$diskSub</div>
      </article>
      <article class="card">
        <div class="card-label"><span class="icon"></span>GPU</div>
        <div class="value">$gpuTitle</div>
        <div class="subvalue">$gpuSub</div>
      </article>
      <article class="card">
        <div class="card-label"><span class="icon"></span>ネットワーク</div>
        <div class="value">$networkTitle</div>
        <div class="subvalue">$networkSub</div>
      </article>
    </section>

    <section class="section">
      <h2>使用状況</h2>
      <div class="overview">
        <article class="card">
          <div class="card-label"><span class="icon"></span>メモリ使用率</div>
          <div class="value">$memoryPercent%</div>
          <div class="meter"><span style="width:$memoryPercent%"></span></div>
          <div class="subvalue">$memoryUsed</div>
        </article>
        <article class="card">
          <div class="card-label"><span class="icon"></span>システムディスク使用率</div>
          <div class="value">$diskPercent%</div>
          <div class="meter"><span style="width:$diskPercent%"></span></div>
          <div class="subvalue">$diskSub</div>
        </article>
        <article class="card">
          <div class="card-label"><span class="icon"></span>ディスプレイ / バッテリー</div>
          <div class="value">$displayResolution</div>
          <div class="subvalue">バッテリー: $batterySummary</div>
        </article>
      </div>
    </section>

    <section class="section">
      <h2>詳細情報</h2>

      <details open>
        <summary>基本情報と共有時の注意</summary>
        <div class="detail-body">
          <p><span class="badge warn">共有保護</span> PC名、ユーザー名、ローカルIPアドレス、MACアドレス、ディスクラベルは標準でマスクしています。</p>
          <table>$computerRows</table>
        </div>
      </details>

      <details>
        <summary>OS詳細</summary>
        <div class="detail-body"><table>$osRows</table></div>
      </details>

      <details>
        <summary>CPU詳細</summary>
        <div class="detail-body"><table>$cpuRows</table></div>
      </details>

      <details>
        <summary>メモリ詳細</summary>
        <div class="detail-body">
          <table>$memoryRows</table>
          <table>
            <tr><th>スロット</th><th>容量</th><th>速度 MHz</th><th>メーカー</th><th>型番</th></tr>
            $memoryModuleRowsHtml
          </table>
        </div>
      </details>

      <details>
        <summary>ディスク詳細</summary>
        <div class="detail-body">
          <table>
            <tr><th>ドライブ</th><th>ラベル</th><th>ファイルシステム</th><th>合計</th><th>空き</th><th>使用率</th></tr>
            $diskRowsHtml
          </table>
          <table>
            <tr><th>物理ディスク</th><th>接続方式</th><th>メディア種別</th><th>容量</th></tr>
            $physicalDiskRowsHtml
          </table>
        </div>
      </details>

      <details>
        <summary>GPU詳細</summary>
        <div class="detail-body">
          <table>
            <tr><th>名前</th><th>メーカー</th><th>ドライバー</th><th>ビデオメモリ</th><th>解像度</th></tr>
            $gpuRowsHtml
          </table>
        </div>
      </details>

      <details>
        <summary>ネットワーク詳細</summary>
        <div class="detail-body">
          <table>
            <tr><th>アダプター</th><th>IPv4</th><th>ゲートウェイ</th><th>DNS</th><th>MACアドレス</th><th>DHCP</th></tr>
            $networkRowsHtml
          </table>
        </div>
      </details>

      <details>
        <summary>バッテリー詳細</summary>
        <div class="detail-body"><table>$batteryRows</table></div>
      </details>

      <details>
        <summary>BIOS / UEFI詳細</summary>
        <div class="detail-body"><table>$biosRows</table></div>
      </details>

      <details>
        <summary>取得メモ</summary>
        <div class="detail-body"><ul>$errorRowsHtml</ul></div>
      </details>
    </section>

    <section class="section notice">
      <strong>プライバシーについて:</strong>
      <p>このレポートはこのPC内で生成されています。外部サーバーへの送信は行っていません。</p>
      <p>不特定多数へ共有される可能性を考慮し、PC名、ユーザー名、IPアドレス、MACアドレス、シリアル番号、ディスクラベルは標準で非表示または一部マスクしています。</p>
      <p>それでも環境情報や機種情報は含まれます。スクリーンショットやファイルを共有する前に内容を確認してください。</p>
    </section>
  </main>
</body>
</html>
"@
}

function New-PcSpecText {
    param($Report)

    $builder = New-Object System.Text.StringBuilder
    [void]$builder.AppendLine('PC Spec Viewer')
    [void]$builder.AppendLine('公開向け・共有保護済みPCスペック診断レポート')
    [void]$builder.AppendLine(('作成日時: {0}' -f $Report.GeneratedAt.ToString('yyyy-MM-dd HH:mm:ss')))
    [void]$builder.AppendLine('')
    [void]$builder.AppendLine('プライバシーについて:')
    [void]$builder.AppendLine('このレポートはこのPC内で生成されています。外部サーバーへの送信は行っていません。')
    [void]$builder.AppendLine('不特定多数へ共有される可能性を考慮し、PC名、ユーザー名、IPアドレス、MACアドレス、シリアル番号、ディスクラベルは標準で非表示または一部マスクしています。')
    [void]$builder.AppendLine('それでも環境情報や機種情報は含まれます。共有する前に内容を確認してください。')
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[PC基本情報]')
    [void]$builder.AppendLine(('PC名: {0}' -f (Get-DisplayValue $Report.Computer.Name)))
    [void]$builder.AppendLine(('ユーザー名: {0}' -f (Get-DisplayValue $Report.Computer.User)))
    [void]$builder.AppendLine(('メーカー: {0}' -f (Get-DisplayValue $Report.Computer.Manufacturer)))
    [void]$builder.AppendLine(('モデル: {0}' -f (Get-DisplayValue $Report.Computer.Model)))
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[OS]')
    [void]$builder.AppendLine(('Windows: {0}' -f (Get-DisplayValue $Report.OS.Caption)))
    [void]$builder.AppendLine(('バージョン: {0}' -f (Get-DisplayValue $Report.OS.Version)))
    [void]$builder.AppendLine(('ビルド: {0}' -f (Get-DisplayValue $Report.OS.BuildNumber)))
    [void]$builder.AppendLine(('アーキテクチャ: {0}' -f (Get-DisplayValue $Report.OS.Architecture)))
    [void]$builder.AppendLine(('最終起動: {0}' -f (Get-DisplayValue $Report.OS.LastBootUpTime)))
    [void]$builder.AppendLine(('稼働時間: {0}' -f (Get-DisplayValue $Report.OS.Uptime)))
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[CPU]')
    [void]$builder.AppendLine(('名前: {0}' -f (Get-DisplayValue $Report.CPU.Name)))
    [void]$builder.AppendLine(('コア / スレッド: {0} / {1}' -f (Get-DisplayValue $Report.CPU.Cores), (Get-DisplayValue $Report.CPU.LogicalProcessors)))
    [void]$builder.AppendLine(('最大クロック: {0} MHz' -f (Get-DisplayValue $Report.CPU.MaxClockMHz)))
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[メモリ]')
    [void]$builder.AppendLine(('合計: {0}' -f (Get-DisplayValue $Report.Memory.Total)))
    [void]$builder.AppendLine(('使用中: {0} ({1}%)' -f (Get-DisplayValue $Report.Memory.Used), (Get-DisplayValue $Report.Memory.UsedPercent)))
    [void]$builder.AppendLine(('空き: {0}' -f (Get-DisplayValue $Report.Memory.Free)))
    foreach ($module in $Report.MemoryModules) {
        [void]$builder.AppendLine(('スロット: {0}, 容量: {1}, 速度: {2} MHz, メーカー: {3}' -f (Get-DisplayValue $module.Slot), (Get-DisplayValue $module.Capacity), (Get-DisplayValue $module.SpeedMHz), (Get-DisplayValue $module.Manufacturer)))
    }
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[ディスク]')
    foreach ($disk in $Report.Disks) {
        [void]$builder.AppendLine(('{0} 合計: {1}, 空き: {2}, 使用率: {3}%' -f (Get-DisplayValue $disk.DriveLetter), (Get-DisplayValue $disk.Total), (Get-DisplayValue $disk.Free), (Get-DisplayValue $disk.UsedPercent)))
    }
    foreach ($drive in $Report.PhysicalDisks) {
        [void]$builder.AppendLine(('物理ディスク: {0}, 接続方式: {1}, メディア: {2}, 容量: {3}' -f (Get-DisplayValue $drive.Model), (Get-DisplayValue $drive.InterfaceType), (Get-DisplayValue $drive.MediaType), (Get-DisplayValue $drive.Size)))
    }
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[GPU]')
    foreach ($gpu in $Report.GPUs) {
        [void]$builder.AppendLine(('{0}, ドライバー: {1}, ビデオメモリ: {2}, 解像度: {3}' -f (Get-DisplayValue $gpu.Name), (Get-DisplayValue $gpu.DriverVersion), (Get-DisplayValue $gpu.VideoMemory), (Get-DisplayValue $gpu.Resolution)))
    }
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[ネットワーク]')
    foreach ($net in $Report.Network) {
        [void]$builder.AppendLine(('アダプター: {0}' -f (Get-DisplayValue $net.Description)))
        [void]$builder.AppendLine(('IPv4: {0}' -f (Get-DisplayValue $net.IPv4)))
        [void]$builder.AppendLine(('ゲートウェイ: {0}' -f (Get-DisplayValue $net.Gateway)))
        [void]$builder.AppendLine(('DNS: {0}' -f (Get-DisplayValue $net.DNS)))
        [void]$builder.AppendLine(('MACアドレス: {0}' -f (Get-DisplayValue $net.MACAddress)))
    }
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[バッテリー]')
    [void]$builder.AppendLine(('概要: {0}' -f (Get-DisplayValue $Report.Battery.Summary)))
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[BIOS / UEFI]')
    [void]$builder.AppendLine(('メーカー: {0}' -f (Get-DisplayValue $Report.BIOS.Manufacturer)))
    [void]$builder.AppendLine(('バージョン: {0}' -f (Get-DisplayValue $Report.BIOS.Version)))
    [void]$builder.AppendLine(('リリース日: {0}' -f (Get-DisplayValue $Report.BIOS.ReleaseDate)))
    [void]$builder.AppendLine(('シリアル番号: {0}' -f (Get-DisplayValue $Report.BIOS.SerialNumber)))
    [void]$builder.AppendLine('')

    [void]$builder.AppendLine('[取得メモ]')
    if ($Report.CollectionErrors.Count -eq 0) {
        [void]$builder.AppendLine('取得エラーはありません。')
    } else {
        foreach ($message in $Report.CollectionErrors) {
            [void]$builder.AppendLine(('- {0}' -f (Get-DisplayValue $message)))
        }
    }

    return $builder.ToString()
}

function Get-FreePort {
    $candidates = @(8765, 8766, 8767, 8877, 9001) + (49152..49200)

    foreach ($candidate in $candidates) {
        $tcp = $null
        try {
            $tcp = New-Object System.Net.Sockets.TcpListener -ArgumentList @([System.Net.IPAddress]::Loopback, [int]$candidate)
            $tcp.Start()
            $tcp.Stop()
            return [int]$candidate
        } catch {
            if ($null -ne $tcp) {
                try { $tcp.Stop() } catch { }
            }
        }
    }

    return $null
}

function Send-HtmlResponse {
    param(
        $Context,
        [string]$Html
    )

    $response = $null
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Html)
        $response = $Context.Response
        $response.StatusCode = 200
        $response.ContentType = 'text/html; charset=utf-8'
        $response.ContentEncoding = [System.Text.Encoding]::UTF8
        $response.ContentLength64 = $bytes.Length
        $response.Headers['Cache-Control'] = 'no-store'
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    } finally {
        if ($null -ne $response) {
            try { $response.OutputStream.Close() } catch { }
            try { $response.Close() } catch { }
        }
    }
}

function Start-LocalhostViewer {
    param([string]$Html)

    $listener = $null
    try {
        $port = Get-FreePort
        if ($null -eq $port) {
            throw 'No free localhost port was found.'
        }

        $url = ('http://localhost:{0}/' -f $port)
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add($url)
        $listener.Start()

        Start-Process $url -ErrorAction Stop

        $contextTask = $listener.GetContextAsync()
        $served = $false
        $deadline = (Get-Date).AddSeconds(180)
        while ((Get-Date) -lt $deadline) {
            if ($contextTask.Wait(500)) {
                Send-HtmlResponse -Context $contextTask.Result -Html $Html
                $served = $true
                break
            }
        }

        if (-not $served) {
            return $false
        }

        Start-Sleep -Seconds 5
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $listener) {
            try {
                if ($listener.IsListening) {
                    $listener.Stop()
                }
            } catch { }
            try { $listener.Close() } catch { }
        }
    }
}

function Get-DesktopPath {
    $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    if ([string]::IsNullOrWhiteSpace($desktop)) {
        $desktop = Join-Path $env:USERPROFILE 'Desktop'
    }

    if (-not (Test-Path -LiteralPath $desktop)) {
        New-Item -ItemType Directory -Path $desktop -Force | Out-Null
    }

    return $desktop
}

function Open-HtmlFallback {
    param([string]$Html)

    try {
        $path = Join-Path (Get-DesktopPath) 'PC-Spec-Report.html'
        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($path, $Html, $utf8Bom)
        Start-Process $path -ErrorAction Stop
        Write-Host ('localhost表示に失敗しました。デスクトップにHTMLレポートを作成しました: {0}' -f $path)
        return $true
    } catch {
        return $false
    }
}

function Write-TextFallback {
    param([string]$Text)

    try {
        $path = Join-Path (Get-DesktopPath) 'PC-Spec-Report.txt'
        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($path, $Text, $utf8Bom)
        Write-Host 'ブラウザ表示に失敗しました。'
        Write-Host ('デスクトップに PC-Spec-Report.txt を作成しました: {0}' -f $path)
        Write-Host 'このファイルを開いてPC情報を確認してください。'
        return $true
    } catch {
        Write-Host ('テキストレポートの作成にも失敗しました: {0}' -f $_.Exception.Message)
        return $false
    }
}

function Main {
    $report = $null
    $html = $null
    $text = $null

    try {
        Write-Host 'PC情報を収集中です...'
        $report = Get-PcSpecData

        $html = New-PcSpecHtml $report
        $text = New-PcSpecText $report

        Write-Host 'ブラウザを開いています...'
        if (Start-LocalhostViewer -Html $html) {
            return 0
        }

        if (Open-HtmlFallback -Html $html) {
            return 0
        }

        if (Write-TextFallback -Text $text) {
            return 0
        }

        return 1
    } catch {
        Write-Host ('予期しないエラーが発生しました: {0}' -f $_.Exception.Message)
        try {
            if ([string]::IsNullOrWhiteSpace($text)) {
                $text = "PC Spec Viewer`r`n予期しないエラーが発生しました。`r`n$($_.Exception.Message)`r`n"
            }
            if (Write-TextFallback -Text $text) {
                return 0
            }
        } catch { }
        return 1
    }
}

exit (Main)
