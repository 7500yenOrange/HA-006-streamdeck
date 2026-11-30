# Android Stream Deck - PC 側サーバー
# USB 接続の Android 端末に adb reverse でポートを通し、ボタン押下を受けて PC を操作する。
param([int]$Port = 8765, [switch]$Log)

$ErrorActionPreference = 'Continue'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $Here 'deck.json'
$Pkg = 'local.streamdeck'

function Find-Adb {
    $c = Get-Command adb -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @(
            "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
            'C:\platform-tools\adb.exe',
            'C:\Program Files\e2eSoft\iVCam\adb\adb.exe')) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

. (Join-Path $Here 'common.ps1')

function Read-DeckConfig {
    $raw = [IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    $script:StartApps = $null
    $sync = New-Object System.Collections.ArrayList
    $pi = 0
    foreach ($pg in @($obj.pages)) {
        $bi = -1
        foreach ($btn in @($pg.buttons)) {
            $bi++
            if ($null -eq $btn) { continue }
            # 実際の PC の状態と表示を合わせるトグル (状態2 = ミュート中)
            $src = Get-SyncSource $btn
            if ($src) {
                $btn | Add-Member -NotePropertyName sync -NotePropertyValue $src -Force
                [void]$sync.Add([pscustomobject]@{ Page = $pi; Index = $bi; Source = $src })
            }
            foreach ($face in @($btn, $btn.toggle)) {   # toggle = 2 つ目の状態の見た目/動作
                if ($null -eq $face) { continue }
                $name = Get-ButtonIconName $face
                if ($name) {
                    $png = Get-IconPng $name
                    if ($png) { $face | Add-Member -NotePropertyName img -NotePropertyValue ([Convert]::ToBase64String($png)) -Force }
                }
            }
        }
        $pi++
    }
    [pscustomobject]@{
        Line  = ($obj | ConvertTo-Json -Depth 20 -Compress)
        Obj   = $obj
        Sync  = $sync.ToArray()
        Stamp = (Get-Item $ConfigPath).LastWriteTimeUtc
    }
}

# トグルボタンの表示を PC の実際の状態に合わせる元: "speaker" / "mic" / なし
#  - "sync": "speaker" | "mic" を明示 / "none" で無効
#  - 動作が mute (スピーカー/マイク) か、キー volume_mute のトグルなら自動
function Get-SyncSource($btn) {
    if (-not $btn.toggle) { return $null }
    if ($btn.sync) { if ($btn.sync -in 'speaker', 'mic') { return [string]$btn.sync } else { return $null } }
    $a = $btn.action
    if ($a.type -eq 'mute') { if ($a.device -eq 'mic') { return 'mic' } else { return 'speaker' } }
    if ($a.type -eq 'keys' -and ([string]$a.keys).Trim() -eq 'volume_mute') { return 'speaker' }
    return $null
}

function Get-SyncState([string]$src) {
    try { if ([DeckAudio]::GetMute($src)) { return 1 } else { return 0 } } catch { return -1 }
}

# 送り先アプリ名 → プロセス名 (exe 名) の推定
function Get-TargetProcessName([string]$t) {
    $id = Resolve-App $t
    if ($id -and $id -match '([^\\.]+)\.exe(\.\d+)?$') { return $Matches[1] }
    if ($t -match '([^\\.]+)\.exe$') { return $Matches[1] }
    return $t
}

function Find-TargetWindow([string]$t) {
    $pn = Get-TargetProcessName $t
    $procs = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 })
    $p = $procs | Where-Object { $_.ProcessName -eq $pn } | Select-Object -First 1
    if (-not $p) { $p = $procs | Where-Object { $_.MainWindowTitle -like "*$t*" } | Select-Object -First 1 }
    return $p
}

# キー/文字を送る前に対象アプリを前面へ (launch=true なら未起動時に起動して待つ)
function Enter-TargetApp([string]$t, [bool]$launch) {
    $p = Find-TargetWindow $t
    if (-not $p) {
        if (-not $launch) { throw "$t が起動していません" }
        Invoke-DeckAction ([pscustomobject]@{ type = 'app'; name = $t })
        for ($i = 0; $i -lt 50 -and -not $p; $i++) { Start-Sleep -Milliseconds 300; $p = Find-TargetWindow $t }
        if (-not $p) { throw "$t のウィンドウが見つかりません" }
        Start-Sleep -Milliseconds 800
    }
    if (-not [DeckInput]::Focus($p.MainWindowHandle)) { throw "$t を前面にできませんでした" }
    Start-Sleep -Milliseconds 120
}

function Invoke-DeckAction($a) {
    if ($null -eq $a) { throw 'action がありません' }
    if ($a.target -and $a.type -in 'keys', 'text') { Enter-TargetApp ([string]$a.target) ([bool]$a.launch) }
    switch ([string]$a.type) {
        'keys' { [DeckInput]::Keys([string]$a.keys) }
        'text' { [DeckInput]::Text([string]$a.text) }
        'run' {
            if ($a.args) { Start-Process -FilePath $a.path -ArgumentList $a.args }
            else { Start-Process -FilePath $a.path }
        }
        'url' { Start-Process ([string]$a.url) }
        'mute' {
            # device: speaker / mic、mode: toggle (既定) / on / off
            $dev = if ($a.device -eq 'mic') { 'mic' } else { 'speaker' }
            $want = switch ([string]$a.mode) { 'on' { $true } 'off' { $false } default { -not [DeckAudio]::GetMute($dev) } }
            [DeckAudio]::SetMute($dev, $want)
        }
        'app' {
            $id = Resolve-App ([string]$a.name)
            if (-not $id) { throw "アプリが見つかりません: $($a.name)" }
            Start-Process explorer.exe "shell:AppsFolder\$id"
        }
        'powershell' {
            $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes([string]$a.command))
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc
        }
        'multi' {
            foreach ($x in @($a.actions)) {
                Invoke-DeckAction $x
                if ($a.delay) { Start-Sleep -Milliseconds ([int]$a.delay) }
            }
        }
        default { throw "未対応の action type: $($a.type)" }
    }
}

function Send-Line($writer, [string]$s) { $writer.WriteLine($s) }

function Invoke-DeckLine([string]$line, $writer) {
    $parts = $line.Split(' ')
    switch ($parts[0]) {
        'PING' { Send-Line $writer 'PONG' }
        'HELLO' { Write-Host "[接続] $($line.Substring(6))" -ForegroundColor Green }
        'YT' {
            # 端末の YouTube ページからの操作 → 拡張機能が次に問い合わせた時に渡す
            $c = $line.Substring(3)
            if ($c -notmatch '^(toggle|next|prev|seek -?\d+|vol -?\d+|open [\w-]{6,20})$') { return }
            if (([DateTime]::UtcNow - $Shared.YtSeen).TotalSeconds -gt 6) {
                Send-Line $writer 'MSG YouTube が見つかりません (Chrome で YouTube を開き、拡張機能を入れてください)'
                return
            }
            if ($c -match '^vol (-?)\d+$') {
                # 音量は今の大きさに応じた刻み: 10% 以下は 1%、30% 以下は 5%、それ以上は 10%
                $down = $Matches[1] -eq '-'
                $cur = 50
                try { $cur = [int](($Shared.YtJson | ConvertFrom-Json).vol) } catch { }
                $edge = { param($lim) if ($down) { $cur -le $lim } else { $cur -lt $lim } }
                $step = if (& $edge 10) { 1 } elseif (& $edge 30) { 5 } else { 10 }
                $c = "vol $(if ($down) { -$step } else { $step })"
            }
            if ($c -eq 'prev') {
                # 「頭に戻す / 前の動画」は押した瞬間の再生位置で決める (届くまでの遅れで判断がずれないように)
                try { $c = 'prev {0:0.0}' -f [double](($Shared.YtJson | ConvertFrom-Json).t) } catch { }
            }
            $Shared.YtCmds.Enqueue($c)
            Write-Host "[YouTube] $c"
        }
        'PRESS' {
            $p = [int]$parts[1]; $b = [int]$parts[2]
            $btn = $null
            try { $btn = @(@($script:Cfg.Obj.pages)[$p].buttons)[$b] } catch { }
            try {
                if ($null -eq $btn) { throw 'ボタンが見つかりません' }
                # トグル: 端末から現在の状態 (0/1) が届く。状態 1 なら toggle 側の動作 (未指定なら通常の動作)
                $act = $btn.action; $lbl = $btn.label
                $kind = if ($parts.Length -gt 4 -and $parts[4] -in 'double', 'hold') { $parts[4] } else { 'tap' }
                if ($kind -ne 'tap') {
                    # Key Logic: 2回タップ / 長押しの動作
                    $act = $btn.$kind
                    if ($null -eq $act) { throw "$(if ($kind -eq 'double') { '2回タップ' } else { '長押し' }) の動作がありません" }
                    $lbl = "$lbl ($(if ($kind -eq 'double') { '2回タップ' } else { '長押し' }))"
                } elseif ($parts.Length -gt 3 -and $parts[3] -eq '1' -and $btn.toggle) {
                    if ($btn.toggle.action) { $act = $btn.toggle.action }
                    if ($btn.toggle.label) { $lbl = $btn.toggle.label }
                }
                Write-Host "[押下] $lbl"
                Invoke-DeckAction $act
                Send-Line $writer ("OK $p $b" + $(if ($kind -ne 'tap') { " $kind" } else { '' }))
                if ($btn.sync -or $act.type -eq 'mute') { Start-Sleep -Milliseconds 80; Send-SyncStates $writer }   # 押した直後に実際の状態を反映
            } catch {
                $msg = $_.Exception.Message -replace '[\r\n]+', ' '
                Write-Warning "[$($btn.label)] $msg"
                Send-Line $writer "ERR $p $b $msg"
            }
        }
    }
}

# ---------------- Smart Profiles: 前面アプリ → ページ ----------------
# 各ページの "apps": ["Adobe Photoshop 2026", "obs64", ...] を見て、前面アプリに合うページを端末に知らせる
$script:SmartRules = @()
$script:LastFg = [IntPtr]::Zero
$script:SmartPage = -1

function Update-SmartRules {
    $rules = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($pg in @($script:Cfg.Obj.pages)) {
        foreach ($app in @($pg.apps)) {
            if (-not $app) { continue }
            $proc = (Get-TargetProcessName ([string]$app)).ToLower()
            [void]$rules.Add([pscustomobject]@{ Page = $i; Name = [string]$app; Proc = $proc; ByTitle = ($proc -eq ([string]$app).ToLower()) })
        }
        $i++
    }
    $script:SmartRules = $rules.ToArray()
    $script:LastFg = [IntPtr]::Zero
    # 再生が始まったら自動で開く YouTube ページ ("type": "youtube" で "auto": false でないもの)
    $script:YtAutoPage = -1
    $i = 0
    foreach ($pg in @($script:Cfg.Obj.pages)) {
        if ($pg.type -eq 'youtube' -and $pg.auto -ne $false) { $script:YtAutoPage = $i; break }
        $i++
    }
}

# YouTube の再生開始で YouTube ページへ、YouTube のタブが無くなったら元のページへ
#  - 一時停止では戻らない (端末から止めた時にページが消えると困るため)
#  - 次の動画へ移る時の一瞬の停止では反応しない (3 秒以上止まっていた後の再生だけ数える)
function Update-YtAuto($writer) {
    $now = [DateTime]::UtcNow
    $alive = $Shared.YtJson -and (($now - $Shared.YtSeen).TotalSeconds -lt 6)
    $playing = $alive -and -not $Shared.YtPaused
    if (-not $playing) {
        if (-not $script:YtStoppedSince) { $script:YtStoppedSince = $now }
    } else {
        $stoppedFor = if ($script:YtStoppedSince) { ($now - $script:YtStoppedSince).TotalSeconds } else { 0 }
        if ($script:YtStoppedSince -and $stoppedFor -ge 3 -and $script:YtAutoPage -ge 0) {
            Send-Line $writer "AUTO $($script:YtAutoPage)"
            Write-Host '[自動] YouTube の再生開始 → YouTube ページ' -ForegroundColor Magenta
        }
        $script:YtStoppedSince = $null
    }
    if ($script:YtWasAlive -and -not $alive -and $script:YtAutoPage -ge 0) {
        Send-Line $writer 'AUTO -1'
        Write-Host '[自動] YouTube が閉じられた → 元のページ' -ForegroundColor Magenta
    }
    $script:YtWasAlive = $alive
}

function Get-SmartPage {
    if (-not $script:SmartRules.Count) { return -1 }
    $h = [DeckInput]::Foreground()
    if ($h -eq [IntPtr]::Zero -or $h -eq $script:LastFg) { return $script:SmartPage }
    $script:LastFg = $h
    $procId = [DeckInput]::ProcessOf($h)
    $pn = ''
    try { $pn = (Get-Process -Id $procId -ErrorAction Stop).ProcessName.ToLower() } catch { }
    $title = [DeckInput]::Title($h)
    # タスクバー・スタートメニュー等は無視 (一瞬触っただけでページが戻らないように)
    if (($pn -eq 'explorer' -and -not $title) -or $pn -in 'shellexperiencehost', 'startmenuexperiencehost', 'searchhost', 'searchapp', 'lockapp') {
        return $script:SmartPage
    }
    $hit = -1
    foreach ($r in $script:SmartRules) {
        if ($pn -eq $r.Proc -or ($r.ByTitle -and $title -and $title.IndexOf($r.Name, [StringComparison]::OrdinalIgnoreCase) -ge 0)) { $hit = $r.Page; break }
    }
    $script:SmartPage = $hit
    return $hit
}

# 実際の状態が変わったトグルだけ端末へ "STATE page index 0|1" を送る
function Send-SyncStates($writer) {
    $cache = @{}
    foreach ($s in @($script:Cfg.Sync)) {
        if (-not $cache.ContainsKey($s.Source)) { $cache[$s.Source] = Get-SyncState $s.Source }
        $st = $cache[$s.Source]
        if ($st -lt 0) { continue }
        $key = "$($s.Page):$($s.Index)"
        if ($script:SentState[$key] -ne $st) {
            Send-Line $writer "STATE $($s.Page) $($s.Index) $st"
            $script:SentState[$key] = $st
        }
    }
}

# YouTube の再生状態とサムネイルを端末へ (変わった時だけ)
function Send-YtState($writer) {
    $alive = $Shared.YtJson -and (([DateTime]::UtcNow - $Shared.YtSeen).TotalSeconds -lt 6)
    $ver = if ($alive) { $Shared.YtVer } else { -1 }
    if ($ver -eq $script:SentYtVer) { return }
    foreach ($id in @($Shared.YtIds)) {
        if ($script:SentThumbs.Contains($id)) { continue }
        $b64 = $Shared.Thumbs[$id]
        if ($null -eq $b64) { continue }   # まだ取得中
        if ($b64) { Send-Line $writer "YTIMG $id $b64" }
        [void]$script:SentThumbs.Add($id)
    }
    Send-Line $writer ("YT " + $(if ($alive) { $Shared.YtJson } else { '{}' }))
    $script:SentYtVer = $ver
}

function Connect-DeckClient($client) {
    $client.NoDelay = $true
    $stream = $client.GetStream()
    $utf8 = New-Object Text.UTF8Encoding $false
    $writer = New-Object IO.StreamWriter($stream, $utf8)
    $writer.AutoFlush = $true
    $writer.NewLine = "`n"
    Send-Line $writer ("CONFIG " + $script:Cfg.Line)

    $buf = New-Object byte[] 4096
    $pending = New-Object 'System.Collections.Generic.List[byte]'
    $lastRx = Get-Date
    $sentAuto = -2
    $nextSmart = Get-Date
    $script:SentState = @{}
    $script:SentYtVer = -2
    $script:SentThumbs = New-Object 'System.Collections.Generic.HashSet[string]'
    # 接続した時点ですでに再生中なら切り替えない (サーバー再起動のたびにページが飛ばないように)
    $script:YtWasAlive = $Shared.YtJson -and (([DateTime]::UtcNow - $Shared.YtSeen).TotalSeconds -lt 6)
    $script:YtStoppedSince = $null
    $nextSync = Get-Date
    while ($true) {
        if ((Get-Date) -ge $nextSync) {
            $nextSync = (Get-Date).AddMilliseconds(400)
            Send-YtState $writer
            Update-YtAuto $writer
            Send-SyncStates $writer
        }
        if ((Get-Date) -ge $nextSmart) {
            $nextSmart = (Get-Date).AddMilliseconds(300)
            $sp = Get-SmartPage
            if ($sp -ne $sentAuto) {
                Send-Line $writer "AUTO $sp"
                if ($sp -ge 0) { Write-Host "[自動] ページ「$(@($script:Cfg.Obj.pages)[$sp].name)」に切替" -ForegroundColor Magenta }
                elseif ($sentAuto -ge 0) { Write-Host '[自動] 元のページに戻す' -ForegroundColor Magenta }
                $sentAuto = $sp
            }
        }
        $stamp = (Get-Item $ConfigPath).LastWriteTimeUtc
        if ($stamp -ne $script:Cfg.Stamp) {
            Start-Sleep -Milliseconds 150   # 保存途中を読まないよう少し待つ
            try {
                $script:Cfg = Read-DeckConfig
                Update-SmartRules
                $sentAuto = -2
                $script:SentState = @{}
                Send-Line $writer ("CONFIG " + $script:Cfg.Line)
                Write-Host '[設定] deck.json を再読み込みしました' -ForegroundColor Cyan
            } catch {
                $script:Cfg.Stamp = $stamp
                $msg = $_.Exception.Message -replace '[\r\n]+', ' '
                Write-Warning "deck.json の読み込みに失敗: $msg"
                Send-Line $writer "MSG 設定エラー: $msg"
            }
        }

        if ($stream.DataAvailable) {
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { return }
            $lastRx = Get-Date
            for ($i = 0; $i -lt $n; $i++) {
                if ($buf[$i] -eq 10) {
                    $line = $utf8.GetString($pending.ToArray()).TrimEnd("`r")
                    $pending.Clear()
                    Invoke-DeckLine $line $writer
                } else {
                    $pending.Add($buf[$i])
                }
            }
        } elseif ($client.Client.Poll(0, [Net.Sockets.SelectMode]::SelectRead) -and $client.Available -eq 0) {
            return
        } elseif (((Get-Date) - $lastRx).TotalSeconds -gt 10) {
            return
        } else {
            Start-Sleep -Milliseconds 15
        }
    }
}

$script:DeviceUp = $false
function Sync-Device {
    if (-not $Adb) { return }
    $state = & $Adb get-state 2>$null
    $up = ($LASTEXITCODE -eq 0 -and "$state".Trim() -eq 'device')
    if ($up) {
        & $Adb reverse "tcp:$Port" "tcp:$Port" 2>$null | Out-Null
        if (-not $script:DeviceUp) {
            Write-Host '[端末] 検出 → アプリを起動します' -ForegroundColor Green
            & $Adb shell input keyevent KEYCODE_WAKEUP 2>$null | Out-Null
            & $Adb shell am start -n "$Pkg/.MainActivity" 2>$null | Out-Null
        }
    } elseif ($script:DeviceUp) {
        Write-Host '[端末] 切断されました' -ForegroundColor Yellow
    }
    $script:DeviceUp = $up
}

# ---------------- main ----------------
# 二重起動の防止: ポートが使用中なら、もう動いているので終了
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
try { $listener.Start() }
catch {
    Write-Host "サーバーはすでに起動しています (ポート $Port 使用中)。止めるには stop.bat を実行してください。" -ForegroundColor Yellow
    exit 0
}

# 画面なし (自動起動) の時も様子が分かるようにログを残す (起動ごとに上書き)
if ($Log) { try { Start-Transcript -Path (Join-Path $Here 'server.log') -Force | Out-Null } catch { } }

$Adb = Find-Adb
if (-not $Adb) { Write-Warning 'adb が見つかりません。Android SDK platform-tools をインストールしてください。' }
else { Write-Host "adb: $Adb" }

try { $script:Cfg = Read-DeckConfig; Update-SmartRules }
catch { Write-Error "deck.json を読めません: $($_.Exception.Message)"; exit 1 }

# ボタン配置エディタ (ブラウザ用) を別スレッドで起動
$EditorPort = $Port + 1
$Shared = New-DeckShared   # エディタ/YouTube 拡張のスレッドと共有
$edRs = [runspacefactory]::CreateRunspace()
$edRs.ApartmentState = 'STA'
$edRs.Open()
$edRs.SessionStateProxy.SetVariable('Shared', $Shared)
$edPs = [powershell]::Create()
$edPs.Runspace = $edRs
[void]$edPs.AddCommand((Join-Path $Here 'editor.ps1')).AddParameter('Port', $EditorPort).AddParameter('Dir', $Here)
$edHandle = $edPs.BeginInvoke()
Start-Sleep -Milliseconds 800
if ($edHandle.IsCompleted) {
    Write-Warning "エディタを起動できませんでした: $($edPs.Streams.Error | Select-Object -First 1)"
} else {
    Write-Host "ボタン配置エディタ: http://localhost:$EditorPort/  (edit.bat で開けます)" -ForegroundColor Cyan
}

Write-Host "Stream Deck サーバー起動 (127.0.0.1:$Port)。Ctrl+C で終了。" -ForegroundColor Cyan
Write-Host "ボタンは deck.json を編集・保存すると即反映されます。"

$nextSync = [DateTime]::MinValue
try {
    while ($true) {
        if ((Get-Date) -ge $nextSync) { Sync-Device; $nextSync = (Get-Date).AddSeconds(3) }
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 200; continue }
        $client = $listener.AcceptTcpClient()
        try { Connect-DeckClient $client }
        catch { Write-Host "[切断] $($_.Exception.Message)" -ForegroundColor Yellow }
        finally { $client.Close(); Write-Host '[切断] 端末アプリとの接続が切れました' -ForegroundColor Yellow }
    }
} finally {
    $listener.Stop()
}
