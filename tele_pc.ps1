param(
    [string]$NotifyChatId = ""
)

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScriptPath = "C:\tele_pc.ps1"
$ConfigPath = "C:\tele_config.json"

if (-not (Test-Path $ConfigPath)) { exit }
$cfg = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

$Token = $cfg.bot_token
$AllowedUserId = [long]$cfg.user_id
$Repo = $cfg.repo
$Branch = if ($cfg.branch) { $cfg.branch } else { "main" }
$GhToken = $cfg.gh_token

$BaseUrl = "https://api.telegram.org/bot$Token"
$Offset = 0

function Send-Tele($chatId, $text) {
    try {
        $body = @{ chat_id = $chatId; text = $text } | ConvertTo-Json -Compress
        Invoke-RestMethod -Uri "$BaseUrl/sendMessage" -Method Post -ContentType "application/json; charset=utf-8" -Body $body -TimeoutSec 10 | Out-Null
    } catch {}
}

function Update-FromGitHub($notifyChatId) {
    if (-not $Repo) {
        if ($notifyChatId) { Send-Tele $notifyChatId "Chua cau hinh ten repo trong tele_config.json" }
        return $false
    }
    try {
        $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $rawUrl = "https://raw.githubusercontent.com/$Repo/$Branch/tele_pc.ps1?t=$ts"
        $headers = @{ "Cache-Control" = "no-cache" }
        if ($GhToken) { $headers["Authorization"] = "token $GhToken" }

        $newCode = Invoke-RestMethod -Uri $rawUrl -Headers $headers -TimeoutSec 15
        if ($newCode -isnot [string] -or $newCode -notmatch "getUpdates" -or $newCode -notmatch "tele_config\.json") {
            if ($notifyChatId) { Send-Tele $notifyChatId "Loi: File tren GitHub khong hop le." }
            return $false
        }

        $oldCode = if (Test-Path $ScriptPath) { Get-Content $ScriptPath -Raw -Encoding UTF8 } else { "" }
        if ($newCode.Trim() -eq $oldCode.Trim()) {
            if ($notifyChatId) { Send-Tele $notifyChatId "Ban dang dung phien ban moi nhat roi!" }
            return $false
        }

        Copy-Item $ScriptPath "$ScriptPath.bak" -Force -ErrorAction SilentlyContinue
        [System.IO.File]::WriteAllText($ScriptPath, $newCode, [System.Text.UTF8Encoding]::new($false))

        $psArgs = "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`""
        if ($notifyChatId) {
            Send-Tele $notifyChatId "Da tai ban moi tu GitHub! Dang khoi dong lai bot..."
            $psArgs += " -NotifyChatId `"$notifyChatId`""
        }
        Start-Process "powershell.exe" -ArgumentList $psArgs -WindowStyle Hidden
        return $true
    } catch {
        if ($notifyChatId) { Send-Tele $notifyChatId "Cap nhat that bai (kiem tra mang/ten repo)." }
        return $false
    }
}

$script:WinRTAsTaskGeneric = $null
$script:WinRTReady = $false

function Init-WinRT {
    if ($script:WinRTReady) { return $true }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $script:WinRTAsTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and
            $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]
        if (-not $script:WinRTAsTaskGeneric) { return $false }
        $script:WinRTReady = $true
        return $true
    } catch {
        return $false
    }
}

function Await-WinRT($WinRtTask, $ResultType) {
    $asTask = $script:WinRTAsTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    return $netTask.Result
}

function Resolve-ToggleAction($arg) {
    switch ($arg) {
        { $_ -in @("bat", "on", "1") } { return "on" }
        { $_ -in @("tat", "off", "0") } { return "off" }
        { $_ -in @("tt", "status", "check") } { return "status" }
        "" { return "toggle" }
        default { return "invalid" }
    }
}

function Get-RadioState($kind) {
    if (-not (Init-WinRT)) { return "Khong ro" }
    try {
        $null = [Windows.Devices.Radios.Radio,Windows.System.Devices,ContentType=WindowsRuntime]
        $null = [Windows.Devices.Radios.RadioAccessStatus,Windows.System.Devices,ContentType=WindowsRuntime]
        $access = Await-WinRT ([Windows.Devices.Radios.Radio]::RequestAccessAsync()) ([Windows.Devices.Radios.RadioAccessStatus])
        if ("$access" -ne "Allowed") { return "Khong co quyen ($access)" }
        $radios = Await-WinRT ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]])
        $matched = @($radios | Where-Object { "$($_.Kind)" -eq $kind })
        if ($matched.Count -eq 0) { return "Khong co" }
        return "$($matched[0].State)"
    } catch {
        return "Loi"
    }
}

function Handle-Radio($chatId, $kind, $displayName, $action) {
    if (-not (Init-WinRT)) {
        Send-Tele $chatId "Loi: May khong ho tro WinRT trong PowerShell."
        return
    }
    try {
        if ($kind -eq "Bluetooth") {
            try {
                $svc = Get-Service bthserv -ErrorAction SilentlyContinue
                if ($svc -and $svc.Status -eq 'Stopped') {
                    Start-Service bthserv -ErrorAction SilentlyContinue
                }
            } catch {}
        }

        $null = [Windows.Devices.Radios.Radio,Windows.System.Devices,ContentType=WindowsRuntime]
        $null = [Windows.Devices.Radios.RadioAccessStatus,Windows.System.Devices,ContentType=WindowsRuntime]
        $null = [Windows.Devices.Radios.RadioState,Windows.System.Devices,ContentType=WindowsRuntime]

        $access = Await-WinRT ([Windows.Devices.Radios.Radio]::RequestAccessAsync()) ([Windows.Devices.Radios.RadioAccessStatus])
        if ("$access" -ne "Allowed") {
            Send-Tele $chatId "Khong co quyen dieu khien $displayName ($access)."
            return
        }

        $radios = Await-WinRT ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]])
        $matched = @($radios | Where-Object { "$($_.Kind)" -eq $kind })
        if ($matched.Count -eq 0) {
            Send-Tele $chatId "Khong tim thay thiet bi $displayName tren may."
            return
        }

        $first = $matched[0]
        $currentState = "$($first.State)"

        if ($action -eq "status") {
            $stText = if ($currentState -eq "On") { "DANG BAT" } else { "DANG TAT ($currentState)" }
            Send-Tele $chatId "${displayName}: $stText ($($first.Name))"
            return
        }

        if ($action -eq "on" -and $currentState -eq "On") {
            Send-Tele $chatId "$displayName dang bat san roi!"
            return
        }
        if ($action -eq "off" -and $currentState -eq "Off") {
            Send-Tele $chatId "$displayName dang tat san roi!"
            return
        }

        $targetState = if ($action -eq "on") {
            [Windows.Devices.Radios.RadioState]::On
        } elseif ($action -eq "off") {
            [Windows.Devices.Radios.RadioState]::Off
        } else {
            if ($currentState -eq "On") { [Windows.Devices.Radios.RadioState]::Off } else { [Windows.Devices.Radios.RadioState]::On }
        }

        $isTurningOffWifi = ($kind -eq "WiFi" -and "$targetState" -eq "Off")
        if ($isTurningOffWifi) {
            Send-Tele $chatId "Dang TAT Wi-Fi! (Bot se mat ket noi neu may khong cam day mang LAN)"
            Start-Sleep -Milliseconds 200
        }

        $allOk = $true
        $lastRes = ""
        foreach ($r in $matched) {
            $res = Await-WinRT ($r.SetStateAsync($targetState)) ([Windows.Devices.Radios.RadioAccessStatus])
            $lastRes = "$res"
            if ("$res" -ne "Allowed") { $allOk = $false }
        }

        if ($allOk) {
            if (-not $isTurningOffWifi) {
                if ("$targetState" -eq "On") {
                    Send-Tele $chatId "Da BAT $displayName!"
                } else {
                    Send-Tele $chatId "Da TAT $displayName!"
                }
            } else {
                # Neu may van con mang LAN thi gui them xac nhan
                Send-Tele $chatId "Da TAT Wi-Fi thanh cong."
            }
        } else {
            Send-Tele $chatId "Khong the doi trang thai $displayName ($lastRes)."
        }
    } catch {
        Send-Tele $chatId "Loi ${displayName}: $($_.Exception.Message)"
    }
}

function Handle-Hotspot($chatId, $action) {
    if (-not (Init-WinRT)) {
        Send-Tele $chatId "Loi: May khong ho tro WinRT trong PowerShell."
        return
    }
    try {
        $null = [Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime]
        $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager,Windows.Networking.NetworkOperators,ContentType=WindowsRuntime]
        $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult,Windows.Networking.NetworkOperators,ContentType=WindowsRuntime]

        $connProfile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
        if (-not $connProfile) {
            $profiles = [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles()
            $connProfile = $profiles | Where-Object { "$($_.GetNetworkConnectivityLevel())" -ne "None" } | Select-Object -First 1
        }
        if (-not $connProfile) {
            Send-Tele $chatId "Khong co ket noi mang (Wi-Fi/LAN) de chia se Diem phat song."
            return
        }

        $tethering = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($connProfile)
        if (-not $tethering) {
            Send-Tele $chatId "May khong ho tro hoac khong khoi tao duoc Diem phat song."
            return
        }

        $state = "$($tethering.TetheringOperationalState)"
        $ssid = ""
        try {
            $apCfg = $tethering.GetCurrentAccessPointConfiguration()
            if ($apCfg -and $apCfg.Ssid) { $ssid = $apCfg.Ssid }
        } catch {}

        if ($action -eq "status") {
            $stText = switch ($state) {
                "On" { "DANG BAT" }
                "Off" { "DANG TAT" }
                default { $state }
            }
            $info = "Diem phat song: $stText"
            if ($ssid) { $info += "`nTen Wi-Fi: $ssid" }
            $info += "`nKet noi: $($tethering.ClientCount)/$($tethering.MaxClientCount) thiet bi"
            Send-Tele $chatId $info
            return
        }

        if ($state -eq "InTransition") {
            Send-Tele $chatId "Diem phat song dang chuyen trang thai, hay thu lai sau vai giay."
            return
        }

        if ($action -eq "on" -and $state -eq "On") {
            $msgOut = "Diem phat song dang bat san roi!"
            if ($ssid) { $msgOut += " (Wi-Fi: $ssid)" }
            Send-Tele $chatId $msgOut
            return
        }
        if ($action -eq "off" -and $state -eq "Off") {
            Send-Tele $chatId "Diem phat song dang tat san roi!"
            return
        }

        $turnOn = if ($action -eq "on") { $true } elseif ($action -eq "off") { $false } else { $state -ne "On" }

        if ($turnOn) {
            $op = Await-WinRT ($tethering.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
            if ("$($op.Status)" -eq "Success") {
                $msgOut = "Da BAT Diem phat song!"
                if ($ssid) { $msgOut += " (Wi-Fi: $ssid)" }
                Send-Tele $chatId $msgOut
            } else {
                Send-Tele $chatId ("Bat Diem phat song that bai: $($op.Status) $($op.AdditionalErrorMessage)").Trim()
            }
        } else {
            $op = Await-WinRT ($tethering.StopTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
            if ("$($op.Status)" -eq "Success") {
                Send-Tele $chatId "Da TAT Diem phat song!"
            } else {
                Send-Tele $chatId ("Tat Diem phat song that bai: $($op.Status) $($op.AdditionalErrorMessage)").Trim()
            }
        }
    } catch {
        Send-Tele $chatId "Loi Diem phat song: $($_.Exception.Message)"
    }
}

function Init-WinScreen {
    if ('WinScreen' -as [type]) { return $true }
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinScreen {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern void mouse_event(int dwFlags, int dx, int dy, int dwData, IntPtr dwExtraInfo);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
}
"@ | Out-Null
        return $true
    } catch {
        return $false
    }
}

$script:SavedBrightness = -1
$script:ScreenBlackoutProc = $null

function Get-ScreenBrightness {
    try {
        $b = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1
        if ($b) { return [int]$b.CurrentBrightness }
    } catch {
        try {
            $b = Get-WmiObject -Namespace root/WMI -Class WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1
            if ($b) { return [int]$b.CurrentBrightness }
        } catch {}
    }
    return -1
}

function Set-ScreenBrightness([int]$level) {
    $level = [Math]::Max(0, [Math]::Min(100, $level))
    try {
        $m = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop | Select-Object -First 1
        if ($m) {
            Invoke-CimMethod -InputObject $m -MethodName WmiSetBrightness -Arguments @{ Brightness = $level; Timeout = 0 } -ErrorAction Stop | Out-Null
            return $true
        }
    } catch {
        try {
            $m = Get-WmiObject -Namespace root/WMI -Class WmiMonitorBrightnessMethods -ErrorAction Stop | Select-Object -First 1
            if ($m) {
                $m.WmiSetBrightness(0, $level) | Out-Null
                return $true
            }
        } catch {}
    }
    return $false
}

function Handle-Monitor($chatId, $action) {
    try {
        if ($action -eq "off") {
            if ($script:ScreenBlackoutProc -and -not $script:ScreenBlackoutProc.HasExited) {
                Send-Tele $chatId "Man hinh dang tat roi! (Nhan /batmanhinh de mo lai)"
                return
            }

            $cur = Get-ScreenBrightness
            if ($cur -gt 0) { $script:SavedBrightness = $cur }
            $restoreVal = if ($script:SavedBrightness -gt 0) { $script:SavedBrightness } else { 70 }
            $dimOk = Set-ScreenBrightness 0

            $childScript = @"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class KeepAlive { [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags); }'
[void][KeepAlive]::SetThreadExecutionState([uint32]2147483651)
`$f = New-Object System.Windows.Forms.Form
`$f.FormBorderStyle = 'None'
`$f.StartPosition = 'Manual'
`$f.Bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
`$f.BackColor = [System.Drawing.Color]::Black
`$f.TopMost = `$true
`$f.ShowInTaskbar = `$false
`$f.KeyPreview = `$true
`$f.Add_Shown({ `$f.Activate() })
`$f.Add_KeyDown({ if (`$_.KeyCode -eq 'Escape') { `$f.Close() } })
`$f.Add_DoubleClick({ `$f.Close() })
`$f.Add_FormClosed({ [System.Windows.Forms.Cursor]::Show() })
[System.Windows.Forms.Cursor]::Hide()
[System.Windows.Forms.Application]::Run(`$f)
try {
    `$m = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop | Select-Object -First 1
    if (`$m) { Invoke-CimMethod -InputObject `$m -MethodName WmiSetBrightness -Arguments @{ Brightness = $restoreVal; Timeout = 0 } | Out-Null }
} catch {}
"@
            $bytes = [System.Text.Encoding]::Unicode.GetBytes($childScript)
            $b64 = [Convert]::ToBase64String($bytes)
            $script:ScreenBlackoutProc = Start-Process "powershell.exe" -ArgumentList "-STA -WindowStyle Hidden -ExecutionPolicy Bypass -EncodedCommand $b64" -WindowStyle Hidden -PassThru

            $extra = if ($dimOk) { " (do sang 0%)" } else { "" }
            Send-Tele $chatId "Da tat toi man hinh$extra! Bot van online binh thuong. Nhan /batmanhinh de mo lai (hoac bam Esc tren may)."
        } elseif ($action -eq "on") {
            if ($script:ScreenBlackoutProc) {
                if (-not $script:ScreenBlackoutProc.HasExited) {
                    Stop-Process -Id $script:ScreenBlackoutProc.Id -Force -ErrorAction SilentlyContinue
                }
                $script:ScreenBlackoutProc = $null
            }

            if ($script:SavedBrightness -gt 0) {
                Set-ScreenBrightness $script:SavedBrightness | Out-Null
                $script:SavedBrightness = -1
            } else {
                $cur = Get-ScreenBrightness
                if ($cur -eq 0) { Set-ScreenBrightness 70 | Out-Null }
            }

            if (Init-WinScreen) {
                $WM_SYSCOMMAND = 0x0112
                $SC_MONITORPOWER = 0xF170
                $SMTO_ABORTIFHUNG = 0x0002
                [IntPtr]$res = [IntPtr]::Zero
                [WinScreen]::mouse_event(0x0001, 1, 0, 0, [IntPtr]::Zero)
                Start-Sleep -Milliseconds 50
                [WinScreen]::mouse_event(0x0001, -1, 0, 0, [IntPtr]::Zero)
                [void][WinScreen]::SendMessageTimeout([IntPtr]0xffff, $WM_SYSCOMMAND, [IntPtr]$SC_MONITORPOWER, [IntPtr]-1, $SMTO_ABORTIFHUNG, 2000, [ref]$res)
            }
            Send-Tele $chatId "Da bat sang man hinh!"
        }
    } catch {
        Send-Tele $chatId "Loi man hinh: $($_.Exception.Message)"
    }
}

function Get-LockStatusText {
    if (-not (Init-WinScreen)) {
        $logonUi = Get-Process -Name "logonui" -ErrorAction SilentlyContinue
        if ($logonUi) { return "DANG KHOA" }
        return "DANG MO"
    }
    try {
        $hwnd = [WinScreen]::GetForegroundWindow()
        if ($hwnd -eq [IntPtr]::Zero) {
            return "DANG KHOA (man hinh nhap mat khau/PIN)"
        }
        [uint32]$procId = 0
        [void][WinScreen]::GetWindowThreadProcessId($hwnd, [ref]$procId)
        $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -eq "LockApp") {
            return "DANG KHOA (man hinh cho LockScreen)"
        }
        $logonUi = Get-Process -Name "logonui" -ErrorAction SilentlyContinue
        if ($logonUi) {
            return "DANG KHOA"
        }
        return "DANG MO (dang hoat dong)"
    } catch {
        return "Khong xac dinh"
    }
}

function Get-BatterySaverThreshold {
    try {
        $qOut = (& powercfg /q SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD 2>$null) -join "`n"
        $hexMatches = [regex]::Matches($qOut, "0x([0-9a-fA-F]+)")
        if ($hexMatches.Count -ge 1) {
            return [Convert]::ToInt32($hexMatches[$hexMatches.Count - 1].Groups[1].Value, 16)
        }
    } catch {}
    return -1
}

function Handle-BatterySaver($chatId, $action) {
    $threshold = Get-BatterySaverThreshold
    if ($action -eq "status") {
        if ($threshold -lt 0) {
            Send-Tele $chatId "Khong doc duoc trang thai tiet kiem pin."
        } elseif ($threshold -ge 100) {
            Send-Tele $chatId "Tiet kiem pin: DANG BAT (nguong $threshold%)."
        } else {
            Send-Tele $chatId "Tiet kiem pin: DANG TAT (tu bat khi <= $threshold%)."
        }
        return
    }

    $turnOn = if ($action -eq "on") { $true } elseif ($action -eq "off") { $false } else { $threshold -lt 100 }
    $val = if ($turnOn) { 100 } else { 0 }

    & powercfg /setdcvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD $val 2>$null | Out-Null
    $dcExit = $LASTEXITCODE
    & powercfg /setacvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD $val 2>$null | Out-Null
    & powercfg /setactive SCHEME_CURRENT 2>$null | Out-Null
    $actExit = $LASTEXITCODE

    if ($dcExit -eq 0 -and $actExit -eq 0) {
        if ($turnOn) {
            Send-Tele $chatId "Da BAT che do tiet kiem pin! (Nguong: 100%)"
        } else {
            Send-Tele $chatId "Da TAT che do tiet kiem pin! (Nguong: 0%)"
        }
    } else {
        Send-Tele $chatId "Khong doi duoc tiet kiem pin (co the can quyen Admin hoac may khong ho tro)."
    }
}

function Handle-Status($chatId) {
    $lockText = Get-LockStatusText
    $btState = Get-RadioState "Bluetooth"
    $wifiState = Get-RadioState "WiFi"

    $batText = "Khong co pin"
    try {
        $bat = Get-WmiObject -Class Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($bat) {
            $chargeState = if ($bat.BatteryStatus -eq 2) { "Dang sac" } else { "Dung pin" }
            $batText = "$($bat.EstimatedChargeRemaining)% ($chargeState)"
        }
    } catch {}

    $saverThresh = Get-BatterySaverThreshold
    $saverText = if ($saverThresh -lt 0) { "Khong ro" } elseif ($saverThresh -ge 100) { "DANG BAT" } else { "DANG TAT ($saverThresh%)" }

    $msgOut = @(
        "Trang thai Laptop:"
        "- Man hinh: $lockText"
        "- Pin: $batText"
        "- Tiet kiem pin: $saverText"
        "- Wi-Fi: $wifiState"
        "- Bluetooth: $btState"
    ) -join "`n"
    Send-Tele $chatId $msgOut
}

function Handle-Sleep($chatId) {
    try {
        if ($script:ScreenBlackoutProc) {
            if (-not $script:ScreenBlackoutProc.HasExited) {
                Stop-Process -Id $script:ScreenBlackoutProc.Id -Force -ErrorAction SilentlyContinue
            }
            $script:ScreenBlackoutProc = $null
        }
        if ($script:SavedBrightness -gt 0) {
            Set-ScreenBrightness $script:SavedBrightness | Out-Null
            $script:SavedBrightness = -1
        }
        Send-Tele $chatId "Dang dua laptop vao che do nghi (Sleep)... (Bot va mang se tam dung cho den khi ban mo lai may)"
        Start-Sleep -Seconds 1
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.Application]::SetSuspendState([System.Windows.Forms.PowerState]::Suspend, $false, $false)
    } catch {
        Send-Tele $chatId "Loi che do nghi: $($_.Exception.Message)"
    }
}

if ($NotifyChatId) {
    Start-Sleep -Seconds 1
} else {
    # Tu kiem tra cap nhat 1 lan khi moi bat may (neu co ban moi thi tu nap lai)
    Start-Sleep -Seconds 6
    if (Update-FromGitHub $null) { exit }
}

# Bo qua tin nhan cu truoc luc bat may
try {
    $init = Invoke-RestMethod -Uri "$BaseUrl/getUpdates?timeout=1" -TimeoutSec 10
    if ($init.ok -and $init.result.Count -gt 0) {
        $Offset = $init.result[-1].update_id + 1
    }
} catch {}

if ($NotifyChatId) {
    Send-Tele $NotifyChatId "Bot da cap nhat va khoi dong lai xong! San sang nhan lenh."
}

while ($true) {
    try {
        $res = Invoke-RestMethod -Uri "$BaseUrl/getUpdates?offset=$Offset&timeout=25" -TimeoutSec 35
        if ($res.ok -and $res.result.Count -gt 0) {
            foreach ($u in $res.result) {
                $Offset = $u.update_id + 1
                $msg = $u.message
                if (-not $msg -or -not $msg.text) { continue }

                $uid = [long]$msg.from.id
                if ($uid -ne $AllowedUserId) { continue }

                $chatId = $msg.chat.id
                $parts = $msg.text.Trim() -split "\s+"
                $cmd = $parts[0].ToLower()
                if ($cmd -match "^(/[^@]+)@") { $cmd = $Matches[1] }
                $arg = if ($parts.Count -gt 1) { $parts[1].ToLower() } else { "" }

                switch ($cmd) {
                    "/ping" {
                        Send-Tele $chatId "Laptop dang bat!"
                    }
                    "/tatnguon" {
                        Send-Tele $chatId "Dang tat nguon sau 7 giay..."
                        Start-Process "shutdown.exe" -ArgumentList "/s /f /t 7" -NoNewWindow
                    }
                    "/khoamay" {
                        Send-Tele $chatId "Da khoa man hinh."
                        Start-Process "rundll32.exe" -ArgumentList "user32.dll,LockWorkStation" -NoNewWindow
                    }
                    "/restart" {
                        Send-Tele $chatId "Dang khoi dong lai sau 7 giay..."
                        Start-Process "shutdown.exe" -ArgumentList "/r /f /t 7" -NoNewWindow
                    }
                    "/huy" {
                        Start-Process "shutdown.exe" -ArgumentList "/a" -NoNewWindow
                        Send-Tele $chatId "Da huy lenh tat/khoi dong lai."
                    }
                    { $_ -in @("/sleep", "/ngu") } {
                        Handle-Sleep $chatId
                    }
                    { $_ -in @("/trangthai", "/tt", "/status") } {
                        Handle-Status $chatId
                    }
                    "/tatmanhinh" {
                        Handle-Monitor $chatId "off"
                    }
                    "/batmanhinh" {
                        Handle-Monitor $chatId "on"
                    }
                    "/manhinh" {
                        $action = Resolve-ToggleAction $arg
                        if ($action -in @("on", "off")) {
                            Handle-Monitor $chatId $action
                        } else {
                            Send-Tele $chatId "Cu phap: /manhinh bat | /manhinh tat (hoac /batmanhinh, /tatmanhinh)"
                        }
                    }
                    { $_ -in @("/tietkiempin", "/tkp", "/batterysaver") } {
                        $action = Resolve-ToggleAction $arg
                        if ($action -eq "invalid") {
                            Send-Tele $chatId "Cu phap: /tietkiempin [bat|tat|tt] (bo trong de dao trang thai)"
                        } else {
                            Handle-BatterySaver $chatId $action
                        }
                    }
                    "/battietkiempin" {
                        Handle-BatterySaver $chatId "on"
                    }
                    "/tattietkiempin" {
                        Handle-BatterySaver $chatId "off"
                    }
                    { $_ -in @("/bt", "/bluetooth") } {
                        $action = Resolve-ToggleAction $arg
                        if ($action -eq "invalid") {
                            Send-Tele $chatId "Cu phap: /bt [bat|tat|tt] (bo trong de dao trang thai)"
                        } else {
                            Handle-Radio $chatId "Bluetooth" "Bluetooth" $action
                        }
                    }
                    { $_ -in @("/batbt", "/batbluetooth") } {
                        Handle-Radio $chatId "Bluetooth" "Bluetooth" "on"
                    }
                    { $_ -in @("/tatbt", "/tatbluetooth") } {
                        Handle-Radio $chatId "Bluetooth" "Bluetooth" "off"
                    }
                    "/wifi" {
                        $action = Resolve-ToggleAction $arg
                        if ($action -eq "invalid") {
                            Send-Tele $chatId "Cu phap: /wifi [bat|tat|tt] (bo trong de dao trang thai)"
                        } else {
                            Handle-Radio $chatId "WiFi" "Wi-Fi" $action
                        }
                    }
                    "/batwifi" {
                        Handle-Radio $chatId "WiFi" "Wi-Fi" "on"
                    }
                    "/tatwifi" {
                        Handle-Radio $chatId "WiFi" "Wi-Fi" "off"
                    }
                    { $_ -in @("/hotspot", "/phatsong", "/phatwifi", "/hs") } {
                        $action = Resolve-ToggleAction $arg
                        if ($action -eq "invalid") {
                            Send-Tele $chatId "Cu phap: /phatsong [bat|tat|tt] (bo trong de dao trang thai)"
                        } else {
                            Handle-Hotspot $chatId $action
                        }
                    }
                    { $_ -in @("/bathotspot", "/batphatsong") } {
                        Handle-Hotspot $chatId "on"
                    }
                    { $_ -in @("/tathotspot", "/tatphatsong") } {
                        Handle-Hotspot $chatId "off"
                    }
                    { $_ -in @("/help", "/lenh", "/start") } {
                        $helpMsg = @(
                            "Danh sach lenh dieu khien Laptop:"
                            "/ping - Kiem tra may dang bat"
                            "/trangthai - Xem may dang khoa/mo, pin, mang..."
                            "/khoamay - Khoa man hinh"
                            "/tatmanhinh - Tat man hinh (may van chay)"
                            "/batmanhinh - Danh thuc man hinh"
                            "/sleep - Dua may vao che do nghi (/ngu)"
                            "/tatnguon - Tat may sau 7s"
                            "/restart - Khoi dong lai sau 7s"
                            "/huy - Huy tat/restart"
                            "/bt [bat|tat|tt] - Bat/tat Bluetooth (/batbt, /tatbt)"
                            "/wifi [bat|tat|tt] - Bat/tat Wi-Fi (/tatwifi)"
                            "/phatsong [bat|tat|tt] - Bat/tat Diem phat song (/bathotspot, /tathotspot)"
                            "/tietkiempin [bat|tat|tt] - Bat/tat Tiet kiem pin"
                            "/capnhat - Cap nhat bot tu GitHub"
                        ) -join "`n"
                        Send-Tele $chatId $helpMsg
                    }
                    "/capnhat" {
                        if (Update-FromGitHub $chatId) { exit }
                    }
                }
            }
        }
    } catch {
        Start-Sleep -Seconds 5
    }
}
