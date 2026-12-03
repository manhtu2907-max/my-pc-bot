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

# Dung cac tien trinh bot cu neu dang chay trung de tranh xung dot getUpdates
try {
    Get-WmiObject -Class Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like "*tele_pc.ps1*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch {}

$script:SuppressSendTele = $false
$script:LastTeleMsg = ""
$script:AwaitingVolChat = @{}

function Em([int]$cp) {
    return [char]::ConvertFromUtf32($cp)
}

function Btn([string]$text, [string]$data) {
    return @{ text = $text; callback_data = $data }
}

function Send-Tele($chatId, $text) {
    $script:LastTeleMsg = $text
    if ($script:SuppressSendTele) { return }
    try {
        $body = @{ chat_id = $chatId; text = $text } | ConvertTo-Json -Compress
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$BaseUrl/sendMessage" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Body -TimeoutSec 10 | Out-Null
    } catch {}
}

function Send-TeleMarkup($chatId, $text, $markup) {
    try {
        $payload = @{ chat_id = $chatId; text = $text }
        if ($markup) { $payload["reply_markup"] = $markup }
        $body = $payload | ConvertTo-Json -Depth 10 -Compress
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$BaseUrl/sendMessage" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Body -TimeoutSec 10 | Out-Null
    } catch {}
}

function Edit-TeleMarkup($chatId, $msgId, $text, $markup) {
    try {
        $payload = @{ chat_id = $chatId; message_id = $msgId; text = $text }
        if ($markup) { $payload["reply_markup"] = $markup }
        $body = $payload | ConvertTo-Json -Depth 10 -Compress
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$BaseUrl/editMessageText" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Body -TimeoutSec 10 | Out-Null
    } catch {}
}

function Answer-Callback($cbId, $text) {
    try {
        $payload = @{ callback_query_id = $cbId }
        if ($text) {
            if ($text.Length -gt 180) { $text = $text.Substring(0, 177) + "..." }
            $payload["text"] = $text
        }
        $body = $payload | ConvertTo-Json -Compress
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$BaseUrl/answerCallbackQuery" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Body -TimeoutSec 5 | Out-Null
    } catch {}
}

function Register-BotCommands {
    try {
        $cmds = @(
            @{ command = "menu"; description = "Mo bang dieu khien nut bam" }
            @{ command = "media"; description = "Bang dieu khien nhac va loa" }
            @{ command = "trangthai"; description = "Xem trang thai laptop" }
            @{ command = "nhac"; description = "Play / Pause nhac" }
            @{ command = "dangphat"; description = "Xem bai dang phat" }
            @{ command = "help"; description = "Danh sach tat ca lenh" }
            @{ command = "capnhat"; description = "Cap nhat bot tu GitHub" }
        )
        $body = @{ commands = $cmds } | ConvertTo-Json -Depth 5 -Compress
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$BaseUrl/setMyCommands" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Body -TimeoutSec 10 | Out-Null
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
        $apiUrl = "https://api.github.com/repos/$Repo/contents/tele_pc.ps1?ref=$Branch&t=$ts"

        $newCode = $null
        $lastErr = ""
        $attempts = @()
        if ($GhToken) {
            $attempts += @{ Url = $rawUrl; Timeout = 8; Headers = @{ "Cache-Control" = "no-cache"; "Authorization" = "token $GhToken" } }
            $attempts += @{ Url = $apiUrl; Timeout = 12; Headers = @{ "Accept" = "application/vnd.github.v3.raw"; "User-Agent" = "my-pc-bot"; "Cache-Control" = "no-cache"; "Authorization" = "token $GhToken" } }
        }
        $attempts += @{ Url = $rawUrl; Timeout = 8; Headers = @{ "Cache-Control" = "no-cache" } }
        $attempts += @{ Url = $apiUrl; Timeout = 12; Headers = @{ "Accept" = "application/vnd.github.v3.raw"; "User-Agent" = "my-pc-bot"; "Cache-Control" = "no-cache" } }

        foreach ($att in $attempts) {
            try {
                $resp = Invoke-RestMethod -Uri $att.Url -Headers $att.Headers -TimeoutSec $att.Timeout
                if ($resp -is [string] -and $resp -match "getUpdates" -and $resp -match "tele_config\.json") {
                    $newCode = $resp
                    break
                }
            } catch {
                $lastErr = $_.Exception.Message
            }
        }

        if (-not $newCode) {
            if ($notifyChatId) {
                $errDetail = if ($lastErr) { " ($lastErr)" } else { "" }
                Send-Tele $notifyChatId "Cap nhat that bai$errDetail"
            }
            return $false
        }

        $oldCode = if (Test-Path $ScriptPath) { Get-Content $ScriptPath -Raw -Encoding UTF8 } else { "" }
        if ($newCode.Trim() -eq $oldCode.Trim()) {
            if ($notifyChatId) { Send-Tele $notifyChatId "Ban dang dung phien ban moi nhat roi!" }
            return $false
        }

        try {
            $bakDir = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $env:TEMP }
            if ($bakDir -and (Test-Path $ScriptPath)) {
                Copy-Item $ScriptPath (Join-Path $bakDir "tele_pc.ps1.bak") -Force -ErrorAction SilentlyContinue
            }
        } catch {}

        try {
            [System.IO.File]::WriteAllText($ScriptPath, $newCode, [System.Text.UTF8Encoding]::new($false))
        } catch [System.UnauthorizedAccessException] {
            if ($notifyChatId) {
                Send-Tele $notifyChatId "Cap nhat that bai: Khong du quyen ghi file $ScriptPath (Access denied). Hay mo PowerShell (Run as Administrator) 1 lan va chay: icacls `"$ScriptPath`" /grant `"$($env:USERNAME):(F)`""
            }
            return $false
        }

        $psArgs = "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`""
        if ($notifyChatId) {
            Send-Tele $notifyChatId "Da tai ban moi tu GitHub! Dang khoi dong lai bot..."
            $psArgs += " -NotifyChatId `"$notifyChatId`""
        }
        Start-Process "powershell.exe" -ArgumentList $psArgs -WindowStyle Hidden
        return $true
    } catch {
        if ($notifyChatId) { Send-Tele $notifyChatId "Cap nhat that bai: $($_.Exception.Message)" }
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
[StructLayout(LayoutKind.Sequential)]
public struct WinPowerStatus {
    public byte ACLineStatus;
    public byte BatteryFlag;
    public byte BatteryLifePercent;
    public byte SystemStatusFlag;
    public uint BatteryLifeTime;
    public uint BatteryFullLifeTime;
}
public static class WinScreen {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern void mouse_event(int dwFlags, int dx, int dy, int dwData, IntPtr dwExtraInfo);
    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, int dwFlags, IntPtr dwExtraInfo);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("kernel32.dll")]
    public static extern bool GetSystemPowerStatus(out WinPowerStatus sps);
    [DllImport("ntdll.dll")]
    public static extern int RtlPublishWnfStateData(ulong StateName, IntPtr TypeId, byte[] Buffer, int Length, IntPtr ExplicitScope);
    public static int SetEnergySaverWnf(bool enable) {
        try {
            byte[] buf = BitConverter.GetBytes(enable ? 1 : 2);
            return RtlPublishWnfStateData(0x41C6013DA3BC3075UL, IntPtr.Zero, buf, 4, IntPtr.Zero);
        } catch {
            return -1;
        }
    }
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
    $queries = @(
        @("SUB_ENERGYSAVER", "ESBATTTHRESHOLD"),
        @("de830923-a562-41af-a086-e3a2c6bad2da", "e69653ca-cf7f-4f05-aa73-cb833fa90ad4")
    )
    foreach ($q in $queries) {
        try {
            $qOut = (& powercfg /q SCHEME_CURRENT $q[0] $q[1] 2>$null) -join "`n"
            $hexMatches = [regex]::Matches($qOut, "0x([0-9a-fA-F]+)")
            if ($hexMatches.Count -ge 1) {
                return [Convert]::ToInt32($hexMatches[$hexMatches.Count - 1].Groups[1].Value, 16)
            }
        } catch {}
    }
    return -1
}

function Get-WindowsBuildNumber {
    try {
        $b = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name "CurrentBuildNumber" -ErrorAction Stop).CurrentBuildNumber
        return [int]$b
    } catch {}
    return [Environment]::OSVersion.Version.Build
}

function Get-EnergySaverRegState {
    try {
        $v = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Power" -Name "EnergySaverState" -ErrorAction Stop).EnergySaverState
        if ($null -ne $v) { return [int]$v }
    } catch {}
    return -1
}

function Get-BatterySaverLabel([switch]$Short) {
    $esReg = Get-EnergySaverRegState
    $sysFlag = -1
    $acLine = -1
    if (Init-WinScreen) {
        try {
            $sps = New-Object WinPowerStatus
            if ([WinScreen]::GetSystemPowerStatus([ref]$sps)) {
                $sysFlag = [int]$sps.SystemStatusFlag
                $acLine = [int]$sps.ACLineStatus
            }
        } catch {}
    }
    $rtStatus = ""
    try {
        $null = [Windows.System.Power.PowerManager,Windows.System.Power,ContentType=WindowsRuntime]
        $rtStatus = "$([Windows.System.Power.PowerManager]::EnergySaverStatus)"
    } catch {}

    $isWin24H2Plus = ((Get-WindowsBuildNumber) -ge 26002) -or ($esReg -in @(1, 2))

    if ($esReg -eq 1 -or $sysFlag -eq 1 -or $rtStatus -eq "On") {
        return $(if ($Short) { "BAT" } else { "DANG BAT" })
    }
    if ($esReg -eq 2) {
        return $(if ($Short) { "TAT" } else { "DANG TAT" })
    }

    $thresh = -1
    if (-not $isWin24H2Plus -or ($sysFlag -lt 0 -and -not $rtStatus)) {
        $thresh = Get-BatterySaverThreshold
    }

    if (-not $isWin24H2Plus -and $acLine -ne 1 -and $thresh -ge 100) {
        return $(if ($Short) { "BAT" } else { "DANG BAT" })
    }
    if ($sysFlag -eq 0 -or $rtStatus -in @("Off", "Disabled") -or $thresh -ge 0) {
        if ($Short) { return "TAT" }
        if (-not $isWin24H2Plus -and $thresh -ge 0) { return "DANG TAT (nguong $thresh%)" }
        return "DANG TAT"
    }
    return $(if ($Short) { "?" } else { "Khong ro" })
}

function Handle-BatterySaver($chatId, $action) {
    if ($action -eq "status") {
        $lbl = Get-BatterySaverLabel
        Send-Tele $chatId "Tiet kiem pin (Energy Saver): $lbl"
        return
    }

    $isOnNow = ((Get-BatterySaverLabel -Short) -eq "BAT")
    $turnOn = if ($action -eq "on") { $true } elseif ($action -eq "off") { $false } else { -not $isOnNow }
    $desiredVal = if ($turnOn) { 1 } else { 2 }
    $build = Get-WindowsBuildNumber
    $esRegBefore = Get-EnergySaverRegState
    $isWin24H2Plus = ($build -ge 26002) -or ($esRegBefore -in @(1, 2))

    $wnfStatus = -1
    $wnfWorked = $false
    $curReg = $esRegBefore
    if (Init-WinScreen) {
        $wnfStatus = [WinScreen]::SetEnergySaverWnf($turnOn)
        if ($wnfStatus -eq 0) {
            for ($i = 0; $i -lt 10; $i++) {
                Start-Sleep -Milliseconds 70
                $curReg = Get-EnergySaverRegState
                if ($curReg -eq $desiredVal) {
                    $wnfWorked = $true
                    break
                }
                if (-not $isWin24H2Plus) {
                    try {
                        $spsCheck = New-Object WinPowerStatus
                        if ([WinScreen]::GetSystemPowerStatus([ref]$spsCheck) -and $spsCheck.ACLineStatus -ne 1) {
                            $onNowCheck = ($spsCheck.SystemStatusFlag -eq 1)
                            if ($onNowCheck -eq $turnOn) {
                                $wnfWorked = $true
                                break
                            }
                        }
                    } catch {}
                }
            }
            if (-not $wnfWorked -and $isWin24H2Plus -and $esRegBefore -notin @(1, 2)) {
                $wnfWorked = $true
            }
        }
    }

    if ($wnfWorked) {
        if ($turnOn) {
            Send-Tele $chatId "Da BAT Tiet kiem pin (Energy Saver)!"
        } else {
            Send-Tele $chatId "Da TAT Tiet kiem pin (Energy Saver)!"
        }
        return
    }

    if ($isWin24H2Plus) {
        $wnfHex = if ($wnfStatus -ne -1) { "0x{0:X8}" -f $wnfStatus } else { "N/A" }
        Send-Tele $chatId "Khong doi duoc Energy Saver (WNF: $wnfHex, Reg: $curReg). Co the bi Policy khoa hoac can quyen Admin."
        return
    }

    $val = if ($turnOn) { 100 } else { 0 }
    $ok = $false
    $pairs = @(
        @("SUB_ENERGYSAVER", "ESBATTTHRESHOLD"),
        @("de830923-a562-41af-a086-e3a2c6bad2da", "e69653ca-cf7f-4f05-aa73-cb833fa90ad4")
    )
    foreach ($p in $pairs) {
        & powercfg /setdcvalueindex SCHEME_CURRENT $p[0] $p[1] $val 2>$null | Out-Null
        $dcExit = $LASTEXITCODE
        & powercfg /setacvalueindex SCHEME_CURRENT $p[0] $p[1] $val 2>$null | Out-Null
        & powercfg /setactive SCHEME_CURRENT 2>$null | Out-Null
        $actExit = $LASTEXITCODE
        if ($dcExit -eq 0 -and $actExit -eq 0) {
            $ok = $true
            break
        }
    }

    if ($ok) {
        $acNote = ""
        try {
            $sps = New-Object WinPowerStatus
            if ([WinScreen]::GetSystemPowerStatus([ref]$sps) -and $sps.ACLineStatus -eq 1 -and $turnOn) {
                $acNote = " (Luu y: Dang cam sac nen nguong $val% chi hoat dong khi dung pin)"
            }
        } catch {}
        if ($turnOn) {
            Send-Tele $chatId "Da dat nguong tiet kiem pin: 100%$acNote"
        } else {
            Send-Tele $chatId "Da tat nguong tiet kiem pin (0%)!"
        }
    } else {
        Send-Tele $chatId "Khong doi duoc tiet kiem pin (co the can quyen Admin hoac dang cam sac)."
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

    $saverText = Get-BatterySaverLabel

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

function Init-WinAudio {
    if ('WinAudio' -as [type]) { return $true }
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
    [PreserveSig] int RegisterControlChangeNotify(IntPtr pNotify);
    [PreserveSig] int UnregisterControlChangeNotify(IntPtr pNotify);
    [PreserveSig] int GetChannelCount(out int pnChannelCount);
    [PreserveSig] int SetMasterVolumeLevel(float fLevelDB, IntPtr pguidEventContext);
    [PreserveSig] int SetMasterVolumeLevelScalar(float fLevel, IntPtr pguidEventContext);
    [PreserveSig] int GetMasterVolumeLevel(out float pfLevelDB);
    [PreserveSig] int GetMasterVolumeLevelScalar(out float pfLevel);
    [PreserveSig] int SetChannelVolumeLevel(uint nChannel, float fLevelDB, IntPtr pguidEventContext);
    [PreserveSig] int SetChannelVolumeLevelScalar(uint nChannel, float fLevel, IntPtr pguidEventContext);
    [PreserveSig] int GetChannelVolumeLevel(uint nChannel, out float pfLevelDB);
    [PreserveSig] int GetChannelVolumeLevelScalar(uint nChannel, out float pfLevel);
    [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, IntPtr pguidEventContext);
    [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool pbMute);
}

[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    [PreserveSig] int Activate(ref Guid id, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object aev);
}

[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
}

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
class MMDeviceEnumeratorComObject { }

public static class WinAudio {
    private static IAudioEndpointVolume OpenEndpoint(out IMMDeviceEnumerator enumerator, out IMMDevice dev) {
        enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        dev = null;
        int hr = enumerator.GetDefaultAudioEndpoint(0, 1, out dev);
        if (hr != 0 || dev == null) {
            hr = enumerator.GetDefaultAudioEndpoint(0, 0, out dev);
        }
        Marshal.ThrowExceptionForHR(hr);
        object obj = null;
        Guid epvid = typeof(IAudioEndpointVolume).GUID;
        Marshal.ThrowExceptionForHR(dev.Activate(ref epvid, 23, IntPtr.Zero, out obj));
        return (IAudioEndpointVolume)obj;
    }
    private static void CloseCom(object a, object b, object c) {
        if (a != null && Marshal.IsComObject(a)) Marshal.ReleaseComObject(a);
        if (b != null && Marshal.IsComObject(b)) Marshal.ReleaseComObject(b);
        if (c != null && Marshal.IsComObject(c)) Marshal.ReleaseComObject(c);
    }
    public static float GetVolume() {
        IMMDeviceEnumerator enumerator = null;
        IMMDevice dev = null;
        IAudioEndpointVolume epv = null;
        try {
            epv = OpenEndpoint(out enumerator, out dev);
            float v = 0;
            Marshal.ThrowExceptionForHR(epv.GetMasterVolumeLevelScalar(out v));
            return v;
        } finally {
            CloseCom(epv, dev, enumerator);
        }
    }
    public static void SetVolume(float v) {
        if (v < 0f) v = 0f;
        if (v > 1f) v = 1f;
        IMMDeviceEnumerator enumerator = null;
        IMMDevice dev = null;
        IAudioEndpointVolume epv = null;
        try {
            epv = OpenEndpoint(out enumerator, out dev);
            Marshal.ThrowExceptionForHR(epv.SetMasterVolumeLevelScalar(v, IntPtr.Zero));
        } finally {
            CloseCom(epv, dev, enumerator);
        }
    }
    public static bool GetMute() {
        IMMDeviceEnumerator enumerator = null;
        IMMDevice dev = null;
        IAudioEndpointVolume epv = null;
        try {
            epv = OpenEndpoint(out enumerator, out dev);
            bool m = false;
            Marshal.ThrowExceptionForHR(epv.GetMute(out m));
            return m;
        } finally {
            CloseCom(epv, dev, enumerator);
        }
    }
    public static void SetMute(bool m) {
        IMMDeviceEnumerator enumerator = null;
        IMMDevice dev = null;
        IAudioEndpointVolume epv = null;
        try {
            epv = OpenEndpoint(out enumerator, out dev);
            Marshal.ThrowExceptionForHR(epv.SetMute(m, IntPtr.Zero));
        } finally {
            CloseCom(epv, dev, enumerator);
        }
    }
}
"@ | Out-Null
        return $true
    } catch {
        return $false
    }
}

function Get-VolumeBar([int]$pct, [bool]$muted) {
    $pct = [Math]::Max(0, [Math]::Min(100, $pct))
    $filled = [int][Math]::Round($pct / 10.0)
    if ($pct -gt 0 -and $filled -eq 0) { $filled = 1 }
    if ($pct -lt 100 -and $filled -eq 10) { $filled = 9 }
    $bar = (1..10 | ForEach-Object { if ($_ -le $filled) { [char]0x25B0 } else { [char]0x25B1 } }) -join ""
    if ($muted) {
        return "$(Em 0x1F507) [$bar] $pct% (TAT TIENG)"
    }
    $icon = if ($pct -eq 0) { Em 0x1F507 } elseif ($pct -le 35) { Em 0x1F508 } elseif ($pct -le 70) { Em 0x1F509 } else { Em 0x1F50A }
    return "$icon [$bar] $pct%"
}

function Handle-Audio($chatId, $mode, $arg) {
    if (-not (Init-WinAudio)) {
        Send-Tele $chatId "Loi: Khong khoi tao duoc bo dieu khien am thanh Windows."
        return
    }
    try {
        if ($mode -eq "mute") {
            [WinAudio]::SetMute($true)
            Send-Tele $chatId "Da TAT TIENG (Mute) toan bo may!"
            return
        }
        if ($mode -eq "unmute") {
            [WinAudio]::SetMute($false)
            $pct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
            $bar = Get-VolumeBar $pct $false
            Send-Tele $chatId "Da BAT TIENG (Unmute)! Am luong: $pct%`n$bar"
            return
        }
        if ($mode -eq "toggle_mute") {
            $newMute = -not ([WinAudio]::GetMute())
            [WinAudio]::SetMute($newMute)
            if ($newMute) {
                Send-Tele $chatId "Da TAT TIENG (Mute)!"
            } else {
                $pct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
                Send-Tele $chatId "Da BAT TIENG! Am luong: $pct%"
            }
            return
        }

        $curPct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
        $isMuted = [WinAudio]::GetMute()

        if ([string]::IsNullOrWhiteSpace($arg) -or $arg -in @("tt", "status", "check")) {
            $bar = Get-VolumeBar $curPct $isMuted
            $mText = if ($isMuted) { "Dang TAT TIENG" } else { "Dang bat tieng" }
            Send-Tele $chatId "Am luong hien tai: $curPct% ($mText)`n$bar"
            return
        }

        $newPct = $null
        if ($arg -in @("tang", "up", "+")) {
            $newPct = $curPct + 10
        } elseif ($arg -in @("giam", "down", "-")) {
            $newPct = $curPct - 10
        } elseif ($arg -match '^([+-]\d+)%?$') {
            $newPct = $curPct + [int]$Matches[1]
        } elseif ($arg -match '^(\d+)%?$') {
            $newPct = [int]$Matches[1]
        } else {
            Send-Tele $chatId "Cu phap: /amluong [0-100 | +5 | -5 | tang | giam | tt]"
            return
        }

        $newPct = [Math]::Max(0, [Math]::Min(100, $newPct))
        [WinAudio]::SetVolume([float]($newPct / 100.0))
        if ($newPct -gt 0 -and $isMuted) {
            [WinAudio]::SetMute($false)
            $isMuted = $false
        }
        $actualPct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
        $bar = Get-VolumeBar $actualPct $isMuted
        Send-Tele $chatId "Da dat am luong: $actualPct%`n$bar"
    } catch {
        Send-Tele $chatId "Loi am thanh: $($_.Exception.Message)"
    }
}

function Send-MediaKey([byte]$vk) {
    if (-not (Init-WinScreen)) { return $false }
    try {
        [WinScreen]::keybd_event($vk, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 30
        [WinScreen]::keybd_event($vk, 0, 2, [IntPtr]::Zero)
        return $true
    } catch {
        return $false
    }
}

function Get-MediaSession {
    if (-not (Init-WinRT)) { return $null }
    try {
        $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager,Windows.Media.Control,ContentType=WindowsRuntime]
        $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties,Windows.Media.Control,ContentType=WindowsRuntime]
        $mgr = Await-WinRT ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
        if (-not $mgr) { return $null }
        return $mgr.GetCurrentSession()
    } catch {
        return $null
    }
}

function Handle-Media($chatId, $action) {
    try {
        $session = Get-MediaSession

        if ($action -eq "status") {
            $volLine = ""
            if (Init-WinAudio) {
                $pct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
                $mText = if ([WinAudio]::GetMute()) { "Dang Mute" } else { "Bat tieng" }
                $volLine = "`nAm luong: $pct% ($mText)"
            }
            if (-not $session) {
                Send-Tele $chatId "Khong co trinh phat nhac nao dang mo.$volLine"
                return
            }
            $info = $session.GetPlaybackInfo()
            $st = if ($info) { "$($info.PlaybackStatus)" } else { "Khong ro" }
            $props = Await-WinRT ($session.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
            $title = if ($props -and $props.Title) { $props.Title.Trim() } else { "" }
            $artist = if ($props -and $props.Artist) { $props.Artist.Trim() } else { "" }
            $track = if ($title -and $artist) { "$title - $artist" } elseif ($title) { $title } else { "(Khong co ten bai)" }
            Send-Tele $chatId "Trang thai: $st`nBai: $track$volLine"
            return
        }

        $vkMap = @{
            "playpause" = [byte]0xB3
            "play"      = [byte]0xB3
            "pause"     = [byte]0xB3
            "next"      = [byte]0xB0
            "prev"      = [byte]0xB1
            "stop"      = [byte]0xB2
        }

        $smtcOk = $false
        if ($session) {
            try {
                $smtcOk = switch ($action) {
                    "playpause" { Await-WinRT ($session.TryTogglePlayPauseAsync()) ([bool]) }
                    "play"      { Await-WinRT ($session.TryPlayAsync()) ([bool]) }
                    "pause"     { Await-WinRT ($session.TryPauseAsync()) ([bool]) }
                    "next"      { Await-WinRT ($session.TrySkipNextAsync()) ([bool]) }
                    "prev"      { Await-WinRT ($session.TrySkipPreviousAsync()) ([bool]) }
                    "stop"      { Await-WinRT ($session.TryStopAsync()) ([bool]) }
                    default     { $false }
                }
            } catch {
                $smtcOk = $false
            }
        }

        if (-not $smtcOk) {
            $vk = $vkMap[$action]
            if ($vk) {
                $null = Send-MediaKey $vk
            }
        }

        Start-Sleep -Milliseconds 350
        $sessionAfter = Get-MediaSession
        $label = switch ($action) {
            "playpause" { "Da chuyen Play/Pause" }
            "play"      { "Da bam Play" }
            "pause"     { "Da tam dung" }
            "next"      { "Da chuyen bai tiep theo" }
            "prev"      { "Da lui bai truoc" }
            "stop"      { "Da dung phat" }
        }

        if ($sessionAfter) {
            $info = $sessionAfter.GetPlaybackInfo()
            $st = if ($info) { "$($info.PlaybackStatus)" } else { "" }
            $props = Await-WinRT ($sessionAfter.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
            $title = if ($props -and $props.Title) { $props.Title.Trim() } else { "" }
            $artist = if ($props -and $props.Artist) { $props.Artist.Trim() } else { "" }
            $track = if ($title -and $artist) { "$title - $artist" } elseif ($title) { $title } else { "" }
            $out = "$label"
            if ($st) { $out += " ($st)" }
            if ($track) { $out += "`nBai: $track" }
            Send-Tele $chatId $out
        } else {
            Send-Tele $chatId "$label!"
        }
    } catch {
        Send-Tele $chatId "Loi dieu khien nhac: $($_.Exception.Message)"
    }
}

function Get-HotspotState {
    if (-not (Init-WinRT)) { return "Khong ro" }
    try {
        $null = [Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime]
        $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager,Windows.Networking.NetworkOperators,ContentType=WindowsRuntime]
        $connProfile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
        if (-not $connProfile) { return "Khong mang" }
        $tethering = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($connProfile)
        if (-not $tethering) { return "Khong ho tro" }
        return "$($tethering.TetheringOperationalState)"
    } catch {
        return "Khong ro"
    }
}

function Get-MainPanelText {
    $lockText = Get-LockStatusText
    $btState = Get-RadioState "Bluetooth"
    $wifiState = Get-RadioState "WiFi"
    $hsState = Get-HotspotState
    $saverText = Get-BatterySaverLabel -Short

    $batText = "N/A"
    try {
        $bat = Get-WmiObject -Class Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($bat) {
            $chg = if ($bat.BatteryStatus -eq 2) { "Sac" } else { "Pin" }
            $batText = "$($bat.EstimatedChargeRemaining)% ($chg)"
        }
    } catch {}

    $volText = "?"
    if (Init-WinAudio) {
        $pct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
        $volText = if ([WinAudio]::GetMute()) { "Mute ($pct%)" } else { "$pct%" }
    }

    $monText = if ($script:ScreenBlackoutProc -and -not $script:ScreenBlackoutProc.HasExited) { "Dang tat toi" } else { "Dang bat" }
    $now = (Get-Date).ToString("HH:mm:ss")

    $ePc = Em 0x1F4BB
    $eLock = Em 0x1F512
    $eBat = Em 0x1F50B
    $eNet = Em 0x1F4F6
    $eBt = Em 0x1F535
    $eHs = Em 0x1F4E1
    $eLeaf = Em 0x1F343
    $eVol = Em 0x1F50A
    $eMon = Em 0x1F5A5

    return @(
        "$ePc BANG DIEU KHIEN LAPTOP"
        "$eLock Trang thai: $lockText"
        "$eMon Man hinh: $monText | $eBat Pin: $batText"
        "$eNet Wi-Fi: $wifiState | $eBt BT: $btState | $eHs Phat song: $hsState"
        "$eLeaf Tiet kiem pin: $saverText | $eVol Am luong: $volText"
        "Cap nhat: $now"
    ) -join "`n"
}

function Get-MediaPanelText {
    $eMusic = Em 0x1F3B5
    $eVol = Em 0x1F50A
    $now = (Get-Date).ToString("HH:mm:ss")

    $volLine = "$eVol Am luong: ?"
    if (Init-WinAudio) {
        try {
            $pct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
            $isMuted = [WinAudio]::GetMute()
            $volLine = Get-VolumeBar $pct $isMuted
        } catch {
            $volLine = "$eVol Am luong: Loi doc"
        }
    }

    $st = "Khong co trinh phat"
    $track = "(Chua phat bai nao)"
    $session = Get-MediaSession
    if ($session) {
        try {
            $info = $session.GetPlaybackInfo()
            if ($info) { $st = "$($info.PlaybackStatus)" }
            $props = Await-WinRT ($session.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
            $title = if ($props -and $props.Title) { $props.Title.Trim() } else { "" }
            $artist = if ($props -and $props.Artist) { $props.Artist.Trim() } else { "" }
            if ($title -and $artist) { $track = "$title - $artist" }
            elseif ($title) { $track = $title }
        } catch {}
    }

    return @(
        "$eMusic DIEU KHIEN NHAC & AM THANH"
        "Trang thai: $st"
        "Bai: $track"
        "$volLine"
        "Cap nhat: $now"
    ) -join "`n"
}

function Get-MainKeyboard {
    $rows = @(
        @( (Btn "$(Em 0x1F3B5) Nhac & Loa" "ui:media"), (Btn "$(Em 0x1F504) Lam moi" "ui:main") ),
        @( (Btn "$(Em 0x1F535) Bluetooth" "act:bt"), (Btn "$(Em 0x1F4E1) Phat song" "act:hs") ),
        @( (Btn "$(Em 0x1F343) Tiet kiem pin" "act:tkp"), (Btn "$(Em 0x1F4F6) Tat Wi-Fi" "act:wifi_ask") ),
        @( (Btn "$(Em 0x1F5A5) Tat man hinh" "act:mon_off"), (Btn "$(Em 0x1F4A1) Bat man hinh" "act:mon_on") ),
        @( (Btn "$(Em 0x1F512) Khoa may" "act:lock"), (Btn "$(Em 0x1F634) Sleep" "act:sleep_ask") ),
        @( (Btn "$(Em 0x1F501) Restart (7s)" "act:restart_ask"), (Btn "$(Em 0x1F534) Tat nguon (7s)" "act:shut_ask") )
    )
    return @{ inline_keyboard = $rows }
}

function Get-MediaKeyboard {
    $curPct = -1
    $isMuted = $false
    if (Init-WinAudio) {
        try {
            $curPct = [int][Math]::Round([WinAudio]::GetVolume() * 100)
            $isMuted = [WinAudio]::GetMute()
        } catch {}
    }

    $rowScale1 = @()
    foreach ($p in @(0, 10, 20, 30, 40, 50)) {
        $label = if ($curPct -eq $p) { "[$p%]" } else { "$p%" }
        $rowScale1 += (Btn $label "aud:v:$p")
    }

    $rowScale2 = @()
    foreach ($p in @(60, 70, 80, 90, 100)) {
        $label = if ($curPct -eq $p) { "[$p%]" } else { "$p%" }
        $rowScale2 += (Btn $label "aud:v:$p")
    }

    $rowStep = @(
        (Btn "-10" "aud:d:-10"),
        (Btn "-5" "aud:d:-5"),
        (Btn "-1" "aud:d:-1"),
        (Btn "+1" "aud:d:+1"),
        (Btn "+5" "aud:d:+5"),
        (Btn "+10" "aud:d:+10")
    )

    $muteBtnLabel = if ($isMuted -and $curPct -ge 0) {
        "$(Em 0x1F50A) Bat tieng ($curPct%)"
    } elseif ($isMuted) {
        "$(Em 0x1F50A) Bat tieng"
    } else {
        "$(Em 0x1F507) Tat tieng"
    }

    $rows = @(
        @( (Btn "$(Em 0x23EE) Lui" "med:prev"), (Btn "$(Em 0x23EF) Play/Pause" "med:pp"), (Btn "$(Em 0x23ED) Tiep" "med:next") ),
        $rowScale1,
        $rowScale2,
        $rowStep,
        @( (Btn $muteBtnLabel "aud:mute"), (Btn "$(Em 0x1F522) Nhap so %" "aud:custom") ),
        @( (Btn "$(Em 0x1F504) Lam moi" "ui:media"), (Btn "$(Em 0x2B05) Bang chinh" "ui:main") )
    )
    return @{ inline_keyboard = $rows }
}

function Get-ConfirmKeyboard($confirmData, $confirmLabel) {
    $rows = @(
        @( (Btn "$(Em 0x2705) $confirmLabel" $confirmData) ),
        @( (Btn "$(Em 0x274C) Huy / Quay lai" "ui:main") )
    )
    return @{ inline_keyboard = $rows }
}

function Get-AbortShutdownKeyboard {
    $rows = @(
        @( (Btn "$(Em 0x1F6D1) HUY TAT / RESTART NGAY" "act:abort") ),
        @( (Btn "$(Em 0x2B05) Ve bang chinh" "ui:main") )
    )
    return @{ inline_keyboard = $rows }
}

function Run-SilentAction($sb) {
    $script:SuppressSendTele = $true
    $script:LastTeleMsg = ""
    try {
        & $sb
    } finally {
        $script:SuppressSendTele = $false
    }
    if ($script:LastTeleMsg) {
        return ($script:LastTeleMsg -split "`n")[0]
    }
    return "Xong!"
}

function Handle-Callback($cb) {
    try {
        if (-not $cb -or -not $cb.from -or -not $cb.message) { return }
        $uid = [long]$cb.from.id
        if ($uid -ne $AllowedUserId) { return }

        $cbId = $cb.id
        $data = "$($cb.data)"
        $chatId = $cb.message.chat.id
        $msgId = $cb.message.message_id

        if ($data -ne "aud:custom" -and $script:AwaitingVolChat.ContainsKey("$chatId")) {
            $script:AwaitingVolChat.Remove("$chatId")
        }

        if ($data -match '^aud:v:(\d+)$') {
            $target = "$($Matches[1])"
            $toast = Run-SilentAction { Handle-Audio $chatId "volume" $target }
            Answer-Callback $cbId $toast
            Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            return
        }
        if ($data -match '^aud:d:([+-]?\d+)$') {
            $delta = [int]$Matches[1]
            $deltaArg = if ($delta -ge 0) { "+$delta" } else { "$delta" }
            $toast = Run-SilentAction { Handle-Audio $chatId "volume" $deltaArg }
            Answer-Callback $cbId $toast
            Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            return
        }

        switch ($data) {
            "ui:main" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "ui:media" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "act:bt" {
                $toast = Run-SilentAction { Handle-Radio $chatId "Bluetooth" "Bluetooth" "toggle" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:hs" {
                $toast = Run-SilentAction { Handle-Hotspot $chatId "toggle" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:tkp" {
                $toast = Run-SilentAction { Handle-BatterySaver $chatId "toggle" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:mon_off" {
                $toast = Run-SilentAction { Handle-Monitor $chatId "off" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:mon_on" {
                $toast = Run-SilentAction { Handle-Monitor $chatId "on" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:lock" {
                Start-Process "rundll32.exe" -ArgumentList "user32.dll,LockWorkStation" -NoNewWindow
                Start-Sleep -Milliseconds 400
                Answer-Callback $cbId "Da khoa man hinh!"
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:wifi_ask" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Tat Wi-Fi se lam bot mat ket noi (tru khi cam day LAN). Ban chac chan muon tat Wi-Fi?" (Get-ConfirmKeyboard "act:wifi_off" "Xac nhan TAT Wi-Fi")
            }
            "act:wifi_off" {
                Answer-Callback $cbId "Dang tat Wi-Fi..."
                Edit-TeleMarkup $chatId $msgId "Dang TAT Wi-Fi... (Bot se mat ket noi neu khong co day LAN)" (Get-MainKeyboard)
                $null = Run-SilentAction { Handle-Radio $chatId "WiFi" "Wi-Fi" "off" }
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "act:sleep_ask" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Dua laptop vao che do nghi (Sleep)? Bot se tam dung cho den khi ban mo lai may." (Get-ConfirmKeyboard "act:sleep_go" "Xac nhan SLEEP")
            }
            "act:sleep_go" {
                Answer-Callback $cbId "Dang dua may vao Sleep..."
                Edit-TeleMarkup $chatId $msgId "Dang dua laptop vao che do nghi (Sleep)..." (Get-MainKeyboard)
                $null = Run-SilentAction { Handle-Sleep $chatId }
            }
            "act:restart_ask" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Ban chac chan muon KHOI DONG LAI laptop (dem nguoc 7s)?" (Get-ConfirmKeyboard "act:restart_go" "Xac nhan RESTART")
            }
            "act:restart_go" {
                Start-Process "shutdown.exe" -ArgumentList "/r /f /t 7" -NoNewWindow
                Answer-Callback $cbId "Dang khoi dong lai sau 7 giay!"
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Dang khoi dong lai sau 7 giay! Bam nut ben duoi de huy:" (Get-AbortShutdownKeyboard)
            }
            "act:shut_ask" {
                Answer-Callback $cbId ""
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Ban chac chan muon TAT NGUON laptop (dem nguoc 7s)?" (Get-ConfirmKeyboard "act:shut_go" "Xac nhan TAT NGUON")
            }
            "act:shut_go" {
                Start-Process "shutdown.exe" -ArgumentList "/s /f /t 7" -NoNewWindow
                Answer-Callback $cbId "Dang tat nguon sau 7 giay!"
                Edit-TeleMarkup $chatId $msgId "$(Em 0x26A0) Dang tat nguon sau 7 giay! Bam nut ben duoi de huy:" (Get-AbortShutdownKeyboard)
            }
            "act:abort" {
                Start-Process "shutdown.exe" -ArgumentList "/a" -NoNewWindow
                Answer-Callback $cbId "Da huy lenh tat/khoi dong lai!"
                Edit-TeleMarkup $chatId $msgId (Get-MainPanelText) (Get-MainKeyboard)
            }
            "med:pp" {
                $toast = Run-SilentAction { Handle-Media $chatId "playpause" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "med:next" {
                $toast = Run-SilentAction { Handle-Media $chatId "next" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "med:prev" {
                $toast = Run-SilentAction { Handle-Media $chatId "prev" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:mute" {
                $toast = Run-SilentAction { Handle-Audio $chatId "toggle_mute" "" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:custom" {
                $script:AwaitingVolChat["$chatId"] = @{
                    PanelMsgId = $msgId
                    Expires    = (Get-Date).AddMinutes(2)
                }
                Answer-Callback $cbId "Hay nhap so 0-100 hoac +5 / -5 trong chat!"
                $promptMarkup = @{
                    force_reply             = $true
                    input_field_placeholder = "Nhap 0-100 (vd: 35) hoac +5 / -5"
                }
                Send-TeleMarkup $chatId "Nhap muc am luong ban muon (0-100), hoac tang/giam (vd: +5, -5).`nGui /huy de bo qua." $promptMarkup
            }
            "aud:v-10" {
                $toast = Run-SilentAction { Handle-Audio $chatId "volume" "-10" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:v+10" {
                $toast = Run-SilentAction { Handle-Audio $chatId "volume" "+10" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:v20" {
                $toast = Run-SilentAction { Handle-Audio $chatId "volume" "20" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:v50" {
                $toast = Run-SilentAction { Handle-Audio $chatId "volume" "50" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
            "aud:v80" {
                $toast = Run-SilentAction { Handle-Audio $chatId "volume" "80" }
                Answer-Callback $cbId $toast
                Edit-TeleMarkup $chatId $msgId (Get-MediaPanelText) (Get-MediaKeyboard)
            }
        }
    } catch {
        if ($cbId) {
            try { Answer-Callback $cbId "Loi: $($_.Exception.Message)" } catch {}
        }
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

Register-BotCommands

if ($NotifyChatId) {
    Send-TeleMarkup $NotifyChatId (Get-MainPanelText) (Get-MainKeyboard)
}

while ($true) {
    try {
        $res = Invoke-RestMethod -Uri "$BaseUrl/getUpdates?offset=$Offset&timeout=25" -TimeoutSec 35
        if ($res.ok -and $res.result.Count -gt 0) {
            foreach ($u in $res.result) {
                $Offset = $u.update_id + 1
                if ($u.callback_query) {
                    Handle-Callback $u.callback_query
                    continue
                }
                $msg = $u.message
                if (-not $msg -or -not $msg.text) { continue }

                $uid = [long]$msg.from.id
                if ($uid -ne $AllowedUserId) { continue }

                $chatId = $msg.chat.id
                $rawText = $msg.text.Trim()
                $chatKey = "$chatId"
                if ($script:AwaitingVolChat.ContainsKey($chatKey)) {
                    $pending = $script:AwaitingVolChat[$chatKey]
                    if ((Get-Date) -gt $pending.Expires) {
                        $script:AwaitingVolChat.Remove($chatKey)
                    } elseif ($rawText -match '^(/?huy|cancel|thoat)$') {
                        $script:AwaitingVolChat.Remove($chatKey)
                        Send-Tele $chatId "Da huy nhap am luong."
                        continue
                    } elseif (-not $rawText.StartsWith("/")) {
                        if ($rawText -match '^([+-]?\d{1,3})%?$') {
                            $script:AwaitingVolChat.Remove($chatKey)
                            Handle-Audio $chatId "volume" $rawText
                            if ($pending.PanelMsgId) {
                                Edit-TeleMarkup $chatId $pending.PanelMsgId (Get-MediaPanelText) (Get-MediaKeyboard)
                            }
                            continue
                        } else {
                            Send-Tele $chatId "Vui long nhap so tu 0-100 (vd: 35) hoac +5 / -5, hoac gui /huy de thoat."
                            continue
                        }
                    } else {
                        $script:AwaitingVolChat.Remove($chatKey)
                    }
                }

                $parts = $rawText -split "\s+"
                $cmd = $parts[0].ToLower()
                if ($cmd -match "^(/[^@]+)@") { $cmd = $Matches[1] }
                $arg = if ($parts.Count -gt 1) { $parts[1].ToLower() } else { "" }

                switch ($cmd) {
                    { $_ -in @("/menu", "/panel", "/bang", "/dieukhien", "/start") } {
                        Send-TeleMarkup $chatId (Get-MainPanelText) (Get-MainKeyboard)
                    }
                    "/media" {
                        Send-TeleMarkup $chatId (Get-MediaPanelText) (Get-MediaKeyboard)
                    }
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
                    { $_ -in @("/nhac", "/playpause") } {
                        switch ($arg) {
                            { $_ -in @("", "pp", "toggle") } { Handle-Media $chatId "playpause" }
                            { $_ -in @("play", "phat", "bat") } { Handle-Media $chatId "play" }
                            { $_ -in @("pause", "tamdung", "dung") } { Handle-Media $chatId "pause" }
                            { $_ -in @("tiep", "next", "qua") } { Handle-Media $chatId "next" }
                            { $_ -in @("lui", "prev", "back") } { Handle-Media $chatId "prev" }
                            { $_ -in @("stop", "tat") } { Handle-Media $chatId "stop" }
                            { $_ -in @("tt", "status", "check") } { Handle-Media $chatId "status" }
                            default { Send-Tele $chatId "Cu phap: /nhac [tiep|lui|play|pause|stop|tt] (bo trong de Play/Pause)" }
                        }
                    }
                    "/play" {
                        Handle-Media $chatId "play"
                    }
                    "/pause" {
                        Handle-Media $chatId "pause"
                    }
                    { $_ -in @("/tiep", "/next", "/quabai") } {
                        Handle-Media $chatId "next"
                    }
                    { $_ -in @("/lui", "/prev", "/back", "/luibai") } {
                        Handle-Media $chatId "prev"
                    }
                    { $_ -in @("/dungnhac", "/stop") } {
                        Handle-Media $chatId "stop"
                    }
                    { $_ -in @("/dangphat", "/nowplaying", "/np") } {
                        Handle-Media $chatId "status"
                    }
                    { $_ -in @("/amluong", "/vol", "/volume") } {
                        Handle-Audio $chatId "volume" $arg
                    }
                    { $_ -in @("/tatam", "/mute") } {
                        Handle-Audio $chatId "mute" ""
                    }
                    { $_ -in @("/batam", "/unmute") } {
                        Handle-Audio $chatId "unmute" ""
                    }
                    { $_ -in @("/help", "/lenh") } {
                        $helpMsg = @(
                            "Danh sach lenh dieu khien Laptop:"
                            "/menu - Mo giao dien nut bam dieu khien"
                            "/media - Mo giao dien nhac & am luong"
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
                            "/nhac [tiep|lui|tt] - Play/Pause nhac (/tiep, /lui, /dangphat)"
                            "/amluong [0-100|+5|-5] - Chinh am luong (/media de keo thanh)"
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
