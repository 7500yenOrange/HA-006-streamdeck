# Windows ログイン時にデッキサーバーを画面なしで自動起動する設定
#   -Enable  : スタートアップに登録 (既定)
#   -Disable : 登録を外す
#   -Stop    : 動いているサーバーを止める
param([switch]$Enable, [switch]$Disable, [switch]$Stop)

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'HA-006 Stream Deck.lnk'

function Stop-DeckServer {
    # 先に見張り (start-hidden.vbs) を止める。残すとサーバーを起動し直してしまう
    Get-CimInstance Win32_Process -Filter "Name='wscript.exe'" |
        Where-Object { $_.CommandLine -like "*$Here\start-hidden.vbs*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
            Where-Object { $_.CommandLine -like '*server.ps1*' -and $_.ProcessId -ne $PID })
    foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force; Write-Host "サーバーを停止しました (PID $($p.ProcessId))" }
    if (-not $procs) { Write-Host 'サーバーは動いていません' }
}

if ($Stop) { Stop-DeckServer; return }

if ($Disable) {
    if (Test-Path $Lnk) { Remove-Item $Lnk; Write-Host "自動起動を解除しました: $Lnk" } else { Write-Host '自動起動は登録されていません' }
    return
}

# 既定: 登録
$sh = New-Object -ComObject WScript.Shell
$s = $sh.CreateShortcut($Lnk)
$s.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
$s.Arguments = '"' + (Join-Path $Here 'start-hidden.vbs') + '"'
$s.WorkingDirectory = $Here
$s.Description = 'HA-006 Stream Deck サーバー (画面なし)'
$s.Save()
Write-Host "ログイン時の自動起動を登録しました: $Lnk"
