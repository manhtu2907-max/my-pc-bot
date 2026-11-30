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

function Handle-Bluetooth($chatId, $action) {
    if (-not (Init-WinRT)) {
        Send-Tele $chatId "Loi: May khong ho tro WinRT trong PowerShell."
        return
    }
    try {
        try {
            $svc = Get-Service bthserv -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Stopped') {
                Start-Service bthserv -ErrorAction SilentlyContinue
            }
        } catch {}

        $null = [Windows.Devices.Radios.Radio,Windows.System.Devices,ContentType=WindowsRuntime]
        $null = [Windows.Devices.Radios.RadioAccessStatus,Windows.System.Devices,ContentType=WindowsRuntime]
        $null = [Windows.Devices.Radios.RadioState,Windows.System.Devices,ContentType=WindowsRuntime]

        $access = Await-WinRT ([Windows.Devices.Radios.Radio]::RequestAccessAsync()) ([Windows.Devices.Radios.RadioAccessStatus])
        if ("$access" -ne "Allowed") {
            Send-Tele $chatId "Khong co quyen dieu khien Bluetooth ($access)."
            return
        }

        $radios = Await-WinRT ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]])
        $btRadios = @($radios | Where-Object { "$($_.Kind)" -eq "Bluetooth" })
        if ($btRadios.Count -eq 0) {
            Send-Tele $chatId "Khong tim thay thiet bi Bluetooth tren may."
            return
        }

        $bt = $btRadios[0]
        $currentState = "$($bt.State)"

        if ($action -eq "status") {
            $stText = if ($currentState -eq "On") { "DANG BAT" } else { "DANG TAT ($currentState)" }
            Send-Tele $chatId "Bluetooth: $stText ($($bt.Name))"
            return
        }

        if ($action -eq "on" -and $currentState -eq "On") {
            Send-Tele $chatId "Bluetooth dang bat san roi!"
            return
        }
        if ($action -eq "off" -and $currentState -eq "Off") {
            Send-Tele $chatId "Bluetooth dang tat san roi!"
            return
        }

        $targetState = if ($action -eq "on") {
            [Windows.Devices.Radios.RadioState]::On
        } elseif ($action -eq "off") {
            [Windows.Devices.Radios.RadioState]::Off
        } else {
            if ($currentState -eq "On") { [Windows.Devices.Radios.RadioState]::Off } else { [Windows.Devices.Radios.RadioState]::On }
        }

        $allOk = $true
        $lastRes = ""
        foreach ($r in $btRadios) {
            $res = Await-WinRT ($r.SetStateAsync($targetState)) ([Windows.Devices.Radios.RadioAccessStatus])
            $lastRes = "$res"
            if ("$res" -ne "Allowed") { $allOk = $false }
        }

        if ($allOk) {
            if ("$targetState" -eq "On") {
                Send-Tele $chatId "Da BAT Bluetooth!"
            } else {
                Send-Tele $chatId "Da TAT Bluetooth!"
            }
        } else {
            Send-Tele $chatId "Khong the doi trang thai Bluetooth ($lastRes)."
        }
    } catch {
        Send-Tele $chatId "Loi Bluetooth: $($_.Exception.Message)"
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
                        Start-Process "shutdown.exe" -ArgumentList "/s /t 7" -NoNewWindow
                    }
                    "/khoamay" {
                        Send-Tele $chatId "Da khoa man hinh."
                        Start-Process "rundll32.exe" -ArgumentList "user32.dll,LockWorkStation" -NoNewWindow
                    }
                    "/restart" {
                        Send-Tele $chatId "Dang khoi dong lai sau 7 giay..."
                        Start-Process "shutdown.exe" -ArgumentList "/r /t 7" -NoNewWindow
                    }
                    "/huy" {
                        Start-Process "shutdown.exe" -ArgumentList "/a" -NoNewWindow
                        Send-Tele $chatId "Da huy lenh tat/khoi dong lai."
                    }
                    { $_ -in @("/bt", "/bluetooth") } {
                        $action = Resolve-ToggleAction $arg
                        if ($action -eq "invalid") {
                            Send-Tele $chatId "Cu phap: /bt [bat|tat|tt] (bo trong de dao trang thai)"
                        } else {
                            Handle-Bluetooth $chatId $action
                        }
                    }
                    { $_ -in @("/batbt", "/batbluetooth") } {
                        Handle-Bluetooth $chatId "on"
                    }
                    { $_ -in @("/tatbt", "/tatbluetooth") } {
                        Handle-Bluetooth $chatId "off"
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
                            "/khoamay - Khoa man hinh"
                            "/tatnguon - Tat may sau 7s"
                            "/restart - Khoi dong lai sau 7s"
                            "/huy - Huy tat/restart"
                            "/bt [bat|tat|tt] - Bat/tat Bluetooth (/batbt, /tatbt)"
                            "/phatsong [bat|tat|tt] - Bat/tat Diem phat song (/bathotspot, /tathotspot)"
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
