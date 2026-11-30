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

        if ($notifyChatId) { Send-Tele $notifyChatId "Da tai ban moi tu GitHub! Dang khoi dong lai bot..." }
        Start-Process "powershell.exe" -ArgumentList "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`"" -WindowStyle Hidden
        return $true
    } catch {
        if ($notifyChatId) { Send-Tele $notifyChatId "Cap nhat that bai (kiem tra mang/ten repo)." }
        return $false
    }
}

# Tu kiem tra cap nhat 1 lan khi moi bat may (neu co ban moi thi tu nap lai)
Start-Sleep -Seconds 6
if (Update-FromGitHub $null) { exit }

# Bo qua tin nhan cu truoc luc bat may
try {
    $init = Invoke-RestMethod -Uri "$BaseUrl/getUpdates?timeout=1" -TimeoutSec 10
    if ($init.ok -and $init.result.Count -gt 0) {
        $Offset = $init.result[-1].update_id + 1
    }
} catch {}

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
                $cmd = $msg.text.Trim().ToLower().Split(" ")[0]

                switch ($cmd) {
                    "/ping" {
                        Send-Tele $chatId "Laptop dang bat!"
                    }
                    "/tatnguon" {
                        Send-Tele $chatId "Dang tat nguon sau 5 giay..."
                        Start-Process "shutdown.exe" -ArgumentList "/s /t 5" -NoNewWindow
                    }
                    "/khoamay" {
                        Send-Tele $chatId "Da khoa man hinh."
                        Start-Process "rundll32.exe" -ArgumentList "user32.dll,LockWorkStation" -NoNewWindow
                    }
                    "/restart" {
                        Send-Tele $chatId "Dang khoi dong lai sau 5 giay..."
                        Start-Process "shutdown.exe" -ArgumentList "/r /t 5" -NoNewWindow
                    }
                    "/huy" {
                        Start-Process "shutdown.exe" -ArgumentList "/a" -NoNewWindow
                        Send-Tele $chatId "Da huy lenh tat/khoi dong lai."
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
