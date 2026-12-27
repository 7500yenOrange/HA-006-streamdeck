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

# ボタンの一覧を端末へ送る形に整える (アイコン・画像・ライブ表示・PC と同期するトグル)。フォルダの中も再帰で
#   $path = フォルダの位置 ("" = ページ直下、"3" = 4 番目のボタンのフォルダの中、"3.5" = さらにその中…)
function Initialize-DeckButtons($list, [int]$pi, [string]$path) {
    $bi = -1
    foreach ($btn in @($list)) {
        $bi++
        if ($null -eq $btn) { continue }
        # ライブ表示 (時計/CPU/メモリ/天気)。天気は場所ごとにキーを付けて端末と対応させる
        foreach ($face in @($btn, $btn.toggle)) {
            if ($null -eq $face -or -not $face.live) { continue }
            $script:RcLive = $true
            $script:RcKinds[[string]$face.live] = $true   # GPU・ネットなどは使われている時だけ測る
            if ($face.live -eq 'weather') {
                $loc = $btn.liveLoc
                if (-not $loc) { $loc = [pscustomobject]@{ name = '東京'; lat = 35.68; lon = 139.69 } }
                $key = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.##},{1:0.##}', [double]$loc.lat, [double]$loc.lon)
                $face | Add-Member -NotePropertyName liveKey -NotePropertyValue $key -Force
                $face | Add-Member -NotePropertyName liveName -NotePropertyValue ([string]$loc.name) -Force
                $script:RcWlocs[$key] = $loc
            }
        }
        # 実際の PC の状態と表示を合わせるトグル (状態2 = ミュート中)
        # 出力先・入力先のボタンは、選ばれている時の見た目 (状態2) が無ければ緑にする
        if ($btn.action.type -eq 'audiodev' -and $btn.action.mode -ne 'cycle' -and -not $btn.toggle) {
            $btn | Add-Member -NotePropertyName toggle -NotePropertyValue ([pscustomobject]@{ color = '#1E7A46' }) -Force
        }
        $src = Get-SyncSource $btn
        if ($src) {
            $btn | Add-Member -NotePropertyName sync -NotePropertyValue $src -Force
            [void]$script:RcSync.Add([pscustomobject]@{ Page = $pi; Index = $bi; Path = $path; Source = $src })
        }
        # クリップボード履歴のボタンがあれば、履歴の文字を LIVE で送る
        if ($btn.action.type -eq 'clip') { $script:RcClip = $true; $script:RcLive = $true }
        # 音量スライダー: 今の音量を端末へ送る
        if ($btn.action.type -eq 'volume') {
            [void]$script:RcVol.Add([pscustomobject]@{ Page = $pi; Index = $bi; Path = $path; Act = $btn.action })
        }
        # 起動中の印を付けるアプリボタン (running: false で付けない)
        if ($btn.running -ne $false) {
            $rp = Get-ActionProcess $btn
            if ($rp) { [void]$script:RcRun.Add([pscustomobject]@{ Page = $pi; Index = $bi; Path = $path; Proc = $rp }) }
        }
        foreach ($face in @($btn, $btn.toggle)) {   # toggle = 2 つ目の状態の見た目/動作
            if ($null -eq $face) { continue }
            if ($face.image) {
                # 自分の画像 (Windows のアイコンより優先)
                $f = Resolve-DeckImage ([string]$face.image)
                if ($f) { $face | Add-Member -NotePropertyName img -NotePropertyValue ([Convert]::ToBase64String([IO.File]::ReadAllBytes($f))) -Force; continue }
                Write-Warning "画像が見つかりません: $($face.image)"
            }
            $name = Get-ButtonIconName $face
            if ($name) {
                $png = Get-IconPng $name
                if ($png) { $face | Add-Member -NotePropertyName img -NotePropertyValue ([Convert]::ToBase64String($png)) -Force }
            }
        }
        # フォルダの中のボタン
        if ($btn.action.type -eq 'folder' -and $btn.folder) {
            Initialize-DeckButtons $btn.folder.buttons $pi $(if ($path) { "$path.$bi" } else { "$bi" })
        }
    }
}

# ページ番号・フォルダの位置・番号からボタンを探す
function Resolve-DeckButton([int]$p, [string]$path, [int]$i) {
    $list = @(@($script:Cfg.Obj.pages)[$p].buttons)
    if ($path -and $path -ne '-') {
        foreach ($seg in $path.Split('.')) {
            $f = $list[[int]$seg]
            if (-not $f -or -not $f.folder) { return $null }
            $list = @($f.folder.buttons)
        }
    }
    return $list[$i]
}

function Read-DeckConfig {
    $raw = [IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    $script:StartApps = $null
    $script:RcSync = New-Object System.Collections.ArrayList
    $script:RcRun = New-Object System.Collections.ArrayList
    $script:RcVol = New-Object System.Collections.ArrayList
    $script:RcClip = $false
    $script:RcLive = $false
    $script:RcKinds = @{}
    $script:RcWlocs = @{}
    $pi = 0
    foreach ($pg in @($obj.pages)) {
        Initialize-DeckButtons $pg.buttons $pi ''
        $pi++
    }
    [pscustomobject]@{
        Line  = ($obj | Add-Member -NotePropertyName profile -NotePropertyValue $script:ProfileName -Force -PassThru | ConvertTo-Json -Depth 60 -Compress)
        Obj   = $obj
        Sync  = $script:RcSync.ToArray()
        Run   = $script:RcRun.ToArray()
        Vol   = $script:RcVol.ToArray()
        Clip  = $script:RcClip
        Live  = $script:RcLive
        Kinds = $script:RcKinds
        WeatherLocs = $script:RcWlocs
        Stamp = (Get-Item $ConfigPath).LastWriteTimeUtc
    }
}

# ---------------- ライブ表示 ----------------
$script:Weather = @{}   # "緯度,経度" → @{ t; icon; text; at }

# Open-Meteo の天気コード → [絵文字, 文字] (Android 6 で出る絵文字だけ使う)
function Get-WeatherIcon([int]$c) {
    if ($c -eq 0) { return '☀', '晴れ' }
    if ($c -le 2) { return '⛅', '晴れ時々曇り' }
    if ($c -eq 3) { return '☁', '曇り' }
    if ($c -in 45, 48) { return '☁', '霧' }
    if ($c -ge 95) { return '⚡', '雷雨' }
    if ($c -in 71, 73, 75, 77, 85, 86) { return '❄', '雪' }
    return '☔', '雨'
}

# 15 分ごとに天気を取り直す (取れなかった時は 2 分後に再挑戦)
function Update-Weather {
    foreach ($key in @($script:Cfg.WeatherLocs.Keys)) {
        $w = $script:Weather[$key]
        if ($w -and ((Get-Date) - $w.at).TotalMinutes -lt 15) { continue }
        $loc = $script:Cfg.WeatherLocs[$key]
        $lat, $lon = $key.Split(',')
        try {
            $r = Invoke-RestMethod "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon&current=temperature_2m,weather_code&timezone=auto" -TimeoutSec 6
            $ic = Get-WeatherIcon ([int]$r.current.weather_code)
            $script:Weather[$key] = @{ t = [int][Math]::Round([double]$r.current.temperature_2m); icon = $ic[0]; text = $ic[1]; at = Get-Date }
        } catch {
            Write-Warning "天気を取得できません ($($loc.name)): $($_.Exception.Message)"
            if (-not $w) { $w = @{ t = $null; icon = '？'; text = '取得失敗' } }
            $w.at = (Get-Date).AddMinutes(-13)
            $script:Weather[$key] = $w
        }
    }
}

# 毎秒: PC の時刻 (端末の時計合わせ)・CPU・メモリ・天気を端末へ
function Send-Live($writer) {
    if (-not $script:Cfg.Live) {
        # ライブ表示が無くても、夜間の消灯の判定用に PC の時刻だけ 1 分ごとに送る
        if ((Get-Date) -lt $script:NextTimeOnly) { return }
        $script:NextTimeOnly = (Get-Date).AddMinutes(1)
        $t = @{ now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); tz = [int][TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now).TotalMinutes }
        Send-Line $writer ("LIVE " + (ConvertTo-Json -InputObject $t -Compress))
        return
    }
    $w = @{}
    foreach ($k in @($script:Weather.Keys)) { $x = $script:Weather[$k]; $w[$k] = @{ t = $x.t; icon = $x.icon; text = $x.text } }
    $o = @{
        now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        tz  = [int][TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now).TotalMinutes
        cpu = [DeckSys]::Cpu()
        mem = [DeckSys]::Mem()
        w   = $w
    }
    # GPU 使用率・ネットワーク速度 (バイト/秒)・ドライブの空き (使っているボタンがある時だけ)
    $kinds = $script:Cfg.Kinds
    if ($kinds -and $kinds.gpu) { $o.gpu = [DeckStat]::Gpu() }
    if ($kinds -and $kinds.net) { $o.net = @([DeckStat]::Net()) }
    if ($kinds -and $kinds.disk) {
        if (-not $script:DiskAt -or ((Get-Date) - $script:DiskAt).TotalSeconds -ge 10) {
            $d = @{}
            foreach ($dr in [IO.DriveInfo]::GetDrives()) {
                try { if ($dr.IsReady -and $dr.DriveType -in 'Fixed', 'Removable') { $d[$dr.Name.Substring(0, 1)] = @([double]$dr.AvailableFreeSpace, [double]$dr.TotalSize) } } catch { }
            }
            $script:DiskInfo = $d; $script:DiskAt = Get-Date
        }
        $o.disk = $script:DiskInfo
    }
    # クリップボード履歴 (ボタンがある時だけ。表示用に先頭 80 文字まで)
    if ($script:Cfg.Clip) {
        $o.clips = @(@($Shared.Clips.ToArray()) | Select-Object -First 20 | ForEach-Object { $s = ([string]$_).Trim(); if ($s.Length -gt 80) { $s.Substring(0, 80) } else { $s } })
    }
    # 再生中の曲 (ジャケットは変わった時だけ別に送る)
    $mj = $Shared.MediaJson
    if ($mj) {
        $m = $mj | ConvertFrom-Json
        if ($m.art -and $m.art -ne $script:SentArt -and $Shared.MediaArtId -eq $m.art -and $Shared.MediaArt) {
            Send-Line $writer "MEDIAART $($m.art) $($Shared.MediaArt)"
            $script:SentArt = $m.art
        }
        $o.media = $m
    }
    Send-Line $writer ("LIVE " + (ConvertTo-Json -InputObject $o -Depth 4 -Compress))
}

# トグルボタンの表示を PC の実際の状態に合わせる元: "speaker" / "mic" / なし
#  - "sync": "speaker" | "mic" を明示 / "none" で無効
#  - 動作が mute (スピーカー/マイク) か、キー volume_mute のトグルなら自動
function Get-SyncSource($btn) {
    # オーディオの出力先・入力先: 状態2 = そのデバイスが今の既定
    $a = $btn.action
    if ($a.type -eq 'audiodev' -and $a.mode -ne 'cycle' -and $a.id) { return "audiodev:$(if ($a.flow -eq 'in') { 1 } else { 0 }):$($a.id)" }
    if (-not $btn.toggle) { return $null }
    if ($btn.sync) { if ($btn.sync -in 'speaker', 'mic', 'allmic') { return [string]$btn.sync } else { return $null } }
    $a = $btn.action
    if ($a.type -eq 'mute') { if ($a.device -in 'mic', 'allmic') { return [string]$a.device } else { return 'speaker' } }
    if ($a.type -eq 'keys' -and ([string]$a.keys).Trim() -eq 'volume_mute') { return 'speaker' }
    # OBS: 状態2 = 配信中 / 録画中 / そのシーンを表示中 / ミュート中
    if ($a.type -eq 'obs') {
        switch ([string]$a.op) {
            'stream' { return 'obs:stream' }
            'record' { return 'obs:record' }
            'scene' { if ($a.scene) { return "obs:scene:$($a.scene)" } }
            'mute' { if ($a.input) { return "obs:mute:$($a.input)" } }
        }
    }
    return $null
}

function Get-SyncState([string]$src) {
    if ($src.StartsWith('obs:')) { return [DeckObs]::State($src.Substring(4)) }
    if ($src.StartsWith('audiodev:')) {
        $p = $src.Split(':', 3)
        try { if ([DeckAudioDev]::DefaultId([int]$p[1]) -eq $p[2]) { return 1 } else { return 0 } } catch { return -1 }
    }
    try { if ([DeckAudio]::GetMute($src)) { return 1 } else { return 0 } } catch { return -1 }
}

function Send-Line($writer, [string]$s) { $writer.WriteLine($s) }

# ---------------- 使用状況 (どのボタンをいつ押したか) → usage.json ----------------
#   counts: "プロファイル|ページ番号|フォルダの位置|番号" → { label, n, last }、recent: 新しい順に最大 300 件
$script:UsagePath = Join-Path $Here 'usage.json'
$script:UsageCounts = @{}
$script:UsageRecent = New-Object System.Collections.ArrayList
$script:UsageDirty = $false

function Initialize-DeckUsage {
    try {
        $j = [IO.File]::ReadAllText($script:UsagePath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($pr in $j.counts.PSObject.Properties) { $script:UsageCounts[$pr.Name] = @{ label = $pr.Value.label; n = [int]$pr.Value.n; last = $pr.Value.last } }
        foreach ($x in @($j.recent)) { if ($x) { [void]$script:UsageRecent.Add($x) } }
    } catch { }
}

function Add-DeckUsage([string]$profile, [int]$p, [string]$pageName, [string]$path, [int]$i, [string]$label, [string]$kind, [bool]$ok) {
    $now = (Get-Date).ToString('s')
    $key = "$profile|$p|$path|$i"
    $c = $script:UsageCounts[$key]
    if (-not $c) { $c = @{ label = $label; n = 0; last = $now }; $script:UsageCounts[$key] = $c }
    $c.n++; $c.label = $label; $c.last = $now
    $script:UsageRecent.Insert(0, [ordered]@{ t = $now; profile = $profile; p = $p; page = $pageName; path = $path; i = $i; label = $label; kind = $kind; ok = $ok })
    while ($script:UsageRecent.Count -gt 300) { $script:UsageRecent.RemoveAt($script:UsageRecent.Count - 1) }
    $script:UsageDirty = $true
}

function Save-DeckUsage {
    if ($Shared.UsageClear) {
        # エディタの「記録を消去」
        $Shared.UsageClear = $false
        $script:UsageCounts = @{}; $script:UsageRecent.Clear(); $script:UsageDirty = $true
    }
    if (-not $script:UsageDirty) { return }
    $script:UsageDirty = $false
    $o = @{ counts = $script:UsageCounts; recent = @($script:UsageRecent) }
    try { [IO.File]::WriteAllText($script:UsagePath, (ConvertTo-Json -InputObject $o -Depth 5 -Compress), (New-Object Text.UTF8Encoding $false)) } catch { }
}

# ---- 複数の手順を別スレッドで実行 (「待つ」の間も端末の操作や応答が止まらないように) ----
$script:Jobs = New-Object System.Collections.ArrayList

function Start-DeckJob($act, [string]$label) {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Shared', $Shared)   # クリップボード履歴などの共有データ
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript('param($common, $a) . $common; Invoke-DeckAction $a').AddArgument((Join-Path $Here 'common.ps1')).AddArgument($act)
    [void]$script:Jobs.Add([pscustomobject]@{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Label = $label })
}

# 終わった手順を片付け、失敗していたら端末に知らせる
function Receive-DeckJobs($writer) {
    foreach ($j in @($script:Jobs)) {
        if (-not $j.Handle.IsCompleted) { continue }
        $msg = $null
        try {
            $out = $j.PS.EndInvoke($j.Handle)
            if ($j.PS.Streams.Error.Count) { $msg = [string]$j.PS.Streams.Error[0] }
            # 「応答を端末に表示」の HTTP リクエストの結果
            foreach ($o in @($out)) {
                if ($null -eq $o -or -not ($o.PSObject.Properties.Name -contains 'DeckShow')) { continue }
                $show = ([string]$o.DeckShow) -replace '[\r\n]+', ' '
                Write-Host "[$($j.Label)] 応答 $($show.Split(' ')[0])"
                if ($writer) { try { Send-Line $writer "MSG $($j.Label): $show" } catch { } }
            }
        } catch {
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            $msg = $e.Message
        }
        if ($msg) {
            $msg = $msg -replace '[\r\n]+', ' '
            Write-Warning "[$($j.Label)] $msg"
            if ($writer) { try { Send-Line $writer "MSG $($j.Label): $msg" } catch { } }
        }
        $j.PS.Dispose(); $j.RS.Dispose()
        $script:Jobs.Remove($j)
    }
}

# ---------------- トラックパッドページ (マウス・キーボード) ----------------
#   M dx dy / MB l|r|m down|up|click|dbl / MW 縦 横 / MZ 量 (Ctrl+ホイール)
#   KK キー (例 win+tab) / KD・KUP キー (押したまま・離す: alt/shift/ctrl/win) / KR ローマ字 (IME で入力) / KU 文字 (そのまま入力)
$script:TpHeld = @{}   # 押したままのボタン・キー (切断時に離す)
$script:VdWarned = [DateTime]::MinValue
function Invoke-TrackpadLine([string]$line, [string[]]$parts, $writer) {
    # 4 本指の左右 (仮想デスクトップ切替): デスクトップが 1 つしかないと何も起きないので知らせる
    if ($parts[0] -ceq 'KK' -and $line -match '^KK ctrl\+win\+(left|right)$') {
        $ids = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops' -ErrorAction SilentlyContinue).VirtualDesktopIDs
        if ((-not $ids -or $ids.Length -le 16) -and ([DateTime]::Now - $script:VdWarned).TotalSeconds -gt 5) {
            $script:VdWarned = [DateTime]::Now
            Send-Line $writer 'MSG 仮想デスクトップが 1 つだけです (Win+Ctrl+D で追加できます)'
        }
    }
    switch -CaseSensitive ($parts[0]) {
        'M' { [DeckInput]::MouseMove([int]$parts[1], [int]$parts[2]) }
        'MW' { [DeckInput]::Wheel([int]$parts[1], [int]$parts[2]) }
        'MZ' { [DeckInput]::Zoom([int]$parts[1]) }
        'MB' {
            if ($parts[1] -cnotin 'l', 'r', 'm' -or $parts[2] -cnotin 'down', 'up', 'click', 'dbl') { return }
            [DeckInput]::MouseButton($parts[1], $parts[2])
            if ($parts[2] -eq 'down') { $script:TpHeld["m:$($parts[1])"] = $true } elseif ($parts[2] -eq 'up') { $script:TpHeld.Remove("m:$($parts[1])") }
        }
        'KK' { [DeckInput]::Keys($line.Substring(3)) }
        'KD' { if ($parts[1] -in 'alt', 'shift', 'ctrl', 'win') { [DeckInput]::KeyHold($parts[1], $false); $script:TpHeld["k:$($parts[1])"] = $true } }
        'KUP' { if ($parts[1] -in 'alt', 'shift', 'ctrl', 'win') { [DeckInput]::KeyHold($parts[1], $true); $script:TpHeld.Remove("k:$($parts[1])") } }
        'KR' { [void][DeckInput]::ImeOn(); [DeckInput]::Romaji($line.Substring(3)) }
        'KU' { [DeckInput]::Text($line.Substring(3)) }
    }
}
function Clear-TrackpadHeld {
    foreach ($k in @($script:TpHeld.Keys)) {
        try { if ($k.StartsWith('m:')) { [DeckInput]::MouseButton($k.Substring(2), 'up') } else { [DeckInput]::KeyHold($k.Substring(2), $true) } } catch { }
    }
    $script:TpHeld.Clear()
}

function Invoke-DeckLine([string]$line, $writer) {
    $parts = $line.Split(' ')
    if ($parts[0] -cin 'M', 'MB', 'MW', 'MZ', 'KK', 'KD', 'KUP', 'KR', 'KU') {
        try { Invoke-TrackpadLine $line $parts $writer } catch { if ($parts[0] -cne 'M') { Write-Warning "[トラックパッド] $($_.Exception.Message)" } }
        return
    }
    switch ($parts[0]) {
        'PING' { Send-Line $writer 'PONG' }
        'HELLO' { Write-Host "[接続] $($line.Substring(6))" -ForegroundColor Green }
        'ANSWER' {
            # 端末で AI の承認に答えた ("ANSWER id allow|deny")
            if ($parts.Length -ge 3 -and $parts[2] -in 'allow', 'deny' -and $Shared.Approvals[$parts[1]] -eq 'wait') {
                $Shared.Approvals[$parts[1]] = $parts[2]
                Write-Host "[承認] $(if ($parts[2] -eq 'allow') { '許可' } else { '拒否' })" -ForegroundColor Magenta
            }
        }
        'TIMER' {
            # 端末のタイマーが 0 になった → PC で終了の音を鳴らす ("TIMER ページ 番号 [フォルダの位置]")
            $p = [int]$parts[1]; $b = [int]$parts[2]
            $btn = $null
            try { $btn = Resolve-DeckButton $p $(if ($parts.Length -gt 3) { $parts[3] } else { '' }) $b } catch { }
            $a = if ($btn) { $btn.action } else { $null }
            $snd = if ($a -and $a.sound) { [string]$a.sound } else { 'win:Alarm01.wav' }
            Write-Host "[タイマー] $(if ($btn) { $btn.label }) 終了" -ForegroundColor Magenta
            try { Invoke-DeckSound $snd $(if ($a) { $a.volume }) } catch { Write-Warning "タイマーの音: $($_.Exception.Message)" }
        }
        'YT' {
            # 端末の YouTube ページからの操作 → 拡張機能が次に問い合わせた時に渡す
            $c = $line.Substring(3)
            if ($c -notmatch '^(toggle|next|prev|seek -?\d+|vol -?\d+|open [\w-]{6,20}|feed (subs|wl|history)|search [^\r\n]{1,100})$') { return }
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
        'VOL' {
            # 音量スライダーのドラッグ: "VOL ページ 番号 音量 [フォルダの位置]" (ドラッグ中は何度も届く)
            try {
                $btn = Resolve-DeckButton ([int]$parts[1]) $(if ($parts.Length -gt 4) { $parts[4] } else { '' }) ([int]$parts[2])
                if ($btn.action.type -eq 'volume') {
                    $lv = [Math]::Max(0, [Math]::Min(100, [int]$parts[3]))
                    Set-DeckVolume $btn.action $lv
                    # 動かしたらミュートは解除 (Windows の音量つまみと同じ)
                    if ($lv -gt 0 -and (Get-DeckVolume $btn.action).Mute) { Set-DeckMute $btn.action $false }
                }
            } catch { Write-Warning "[音量] $($_.Exception.Message)" }
        }
        'PRESS' {
            # "PRESS ページ 番号 トグル状態 種類 [フォルダの位置]"
            $p = [int]$parts[1]; $b = [int]$parts[2]
            $btn = $null
            $usePath = if ($parts.Length -gt 5 -and $parts[5] -ne '-') { $parts[5] } else { '' }
            $useProfile = $script:ProfileName   # プロファイル切り替えボタンでも、押した側で記録
            $usePage = [string]((@($script:Cfg.Obj.pages)[$p]).name)
            $kind = 'tap'
            try { $btn = Resolve-DeckButton $p $usePath $b } catch { }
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
                if ($act.type -eq 'profile') { Switch-DeckProfile ([string]$act.name) }   # プロファイル切り替え (次のループで新しい配置を送る)
                elseif ($act.type -in 'multi', 'http') { Start-DeckJob $act $lbl }   # 複数の手順・HTTP は裏で実行 (待ちの間も端末が止まらない)
                elseif ($kind -eq 'tap' -and $act -eq $btn.action -and $btn.focusRunning -ne $false -and ($rp = Get-ActionProcess $btn) -and (Show-RunningApp $rp)) {
                    Write-Host '  → 起動中なので前面に出しました'   # アプリボタン: 起動中ならもう一つ起動せず前面へ
                }
                else {
                    $res = Invoke-DeckAction $act
                    foreach ($r in @($res)) { if ($r -and $r.PSObject.Properties['DeckShow']) { Send-Line $writer "MSG $($r.DeckShow)" } }   # 結果を端末に表示 (出力先の切り替えなど)
                }
                Send-Line $writer ("OK $p $b" + $(if ($kind -ne 'tap') { " $kind" } else { '' }))
                Add-DeckUsage $useProfile $p $usePage $usePath $b ([string]$btn.label) $kind $true
                if ($btn.sync -or $act.type -in 'mute', 'obs', 'volume', 'audiodev') { Start-Sleep -Milliseconds 150; Send-SyncStates $writer; Send-VolStates $writer }   # 押した直後に実際の状態を反映
            } catch {
                $msg = $_.Exception.Message -replace '[\r\n]+', ' '
                Write-Warning "[$($btn.label)] $msg"
                Send-Line $writer "ERR $p $b $msg"
                if ($btn) { Add-DeckUsage $useProfile $p $usePage $usePath $b ([string]$btn.label) $kind $false }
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
    $script:FgDirty = $true   # 新しい設定で前面アプリを判定し直す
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

# ---- 前面のアプリ (ページの自動表示・プロファイルの自動切替で共用) ----
$script:FgInfo = $null   # @{ pn = プロセス名; title = ウィンドウ名 }

# 前面のウィンドウが変わったら $true。タスクバー・スタートメニュー等は無視 (一瞬触っただけで戻らないように)
function Update-Foreground {
    $h = [DeckInput]::Foreground()
    if ($h -eq [IntPtr]::Zero -or $h -eq $script:LastFg) { return $false }
    $script:LastFg = $h
    $pn = ''
    try { $pn = (Get-Process -Id ([DeckInput]::ProcessOf($h)) -ErrorAction Stop).ProcessName.ToLower() } catch { }
    $title = [DeckInput]::Title($h)
    if (($pn -eq 'explorer' -and -not $title) -or $pn -in 'shellexperiencehost', 'startmenuexperiencehost', 'searchhost', 'searchapp', 'lockapp') { return $false }
    $script:FgInfo = @{ pn = $pn; title = $title }
    return $true
}

function New-AppRule([string]$app) {
    $proc = (Get-TargetProcessName $app).ToLower()
    return [pscustomobject]@{ Name = $app; Proc = $proc; ByTitle = ($proc -eq $app.ToLower()) }
}

function Test-AppRule($r) {
    $fg = $script:FgInfo
    if (-not $fg) { return $false }
    return ($fg.pn -eq $r.Proc -or ($r.ByTitle -and $fg.title -and $fg.title.IndexOf($r.Name, [StringComparison]::OrdinalIgnoreCase) -ge 0))
}

function Get-SmartPage([bool]$fgChanged) {
    if (-not $script:SmartRules.Count) { $script:SmartPage = -1; return -1 }
    if (-not $fgChanged -and -not $script:FgDirty) { return $script:SmartPage }
    $script:FgDirty = $false
    $hit = -1
    foreach ($r in $script:SmartRules) { if (Test-AppRule $r) { $hit = $r.Page; break } }
    $script:SmartPage = $hit
    return $hit
}

# ---- プロファイルの自動切替: 各プロファイルの "apps" のアプリが前面に来たらそのプロファイルへ、離れたら元へ ----
$script:ProfileRules = @()
$script:ProfileRulesSig = ''
$script:AutoHome = $null     # 自動で切り替える前のプロファイル (自動切替中だけ)

function Update-ProfileRules {
    $files = @(Get-DeckProfiles $Here | ForEach-Object { $f = Get-DeckProfilePath $Here $_; [pscustomobject]@{ Name = $_; File = $f; Stamp = (Get-Item -LiteralPath $f -ErrorAction SilentlyContinue).LastWriteTimeUtc } })
    $sig = ($files | ForEach-Object { "$($_.Name)|$($_.Stamp.Ticks)" }) -join ';'
    if ($sig -eq $script:ProfileRulesSig) { return }
    $script:ProfileRulesSig = $sig
    $rules = New-Object System.Collections.ArrayList
    foreach ($p in $files) {
        try { $j = [IO.File]::ReadAllText($p.File, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { continue }
        foreach ($app in @($j.apps)) {
            if (-not $app) { continue }
            $r = New-AppRule ([string]$app)
            $r | Add-Member -NotePropertyName Profile -NotePropertyValue $p.Name
            [void]$rules.Add($r)
        }
    }
    $script:ProfileRules = $rules.ToArray()
    $script:ProfRulesDirty = $true
}

function Update-SmartProfile([bool]$fgChanged) {
    if (-not $fgChanged -and -not $script:ProfRulesDirty) { return }
    $script:ProfRulesDirty = $false
    if (-not $script:FgInfo) { return }
    $hit = $null
    foreach ($r in $script:ProfileRules) { if (Test-AppRule $r) { $hit = $r.Profile; break } }
    if ($hit) {
        if ($hit -ne $script:ProfileName) {
            $from = $script:ProfileName
            if (-not $script:AutoHome) { $script:AutoHome = $from }
            Switch-DeckProfile $hit -Auto
            Write-Host "[自動] アプリに合わせてプロファイル「$hit」へ (元: $($script:AutoHome))" -ForegroundColor Magenta
        }
    } elseif ($script:AutoHome) {
        $back = $script:AutoHome
        $script:AutoHome = $null
        if (Test-Path -LiteralPath (Get-DeckProfilePath $Here $back)) {
            Switch-DeckProfile $back -Auto
            Write-Host "[自動] プロファイル「$back」に戻す" -ForegroundColor Magenta
        }
    }
}

# 実際の状態が変わったトグルだけ端末へ "STATE page index 0|1" を送る
function Send-SyncStates($writer) {
    $cache = @{}
    foreach ($s in @($script:Cfg.Sync)) {
        if (-not $cache.ContainsKey($s.Source)) { $cache[$s.Source] = Get-SyncState $s.Source }
        $st = $cache[$s.Source]
        if ($st -lt 0) { continue }
        $key = "$($s.Page):$($s.Path):$($s.Index)"
        if ($script:SentState[$key] -ne $st) {
            Send-Line $writer ("STATE $($s.Page) $($s.Index) $st" + $(if ($s.Path) { " $($s.Path)" } else { '' }))
            $script:SentState[$key] = $st
        }
    }
}

# アプリボタンの起動中の印: 変わったものだけ "RUN page index 0|1 [フォルダの位置]"
#   裏で常駐するアプリ (Edge・ストアアプリ等) があるので、ウィンドウが開いている時だけ起動中とする
function Send-RunStates($writer) {
    $list = @($script:Cfg.Run)
    if (-not $list.Count) { return }
    $procs = [Diagnostics.Process]::GetProcesses()
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $procs) { [void]$names.Add($p.ProcessName) }
    $cache = @{}
    foreach ($r in $list) {
        $n = $r.Proc.Name
        if (-not $cache.ContainsKey($n)) {
            $on = $names.Contains($n) -and (Find-ProcWindows $n $procs).Count -gt 0
            $cache[$n] = [int]$on
        }
        $st = $cache[$n]
        $key = "$($r.Page):$($r.Path):$($r.Index)"
        if ($script:SentRun[$key] -ne $st) {
            Send-Line $writer ("RUN $($r.Page) $($r.Index) $st" + $(if ($r.Path) { " $($r.Path)" } else { '' }))
            $script:SentRun[$key] = $st
        }
    }
    foreach ($p in $procs) { $p.Dispose() }
}

# 音量スライダーの今の値: 変わったものだけ "VOLS page index 音量(0〜100, -1 = 音声なし) ミュート(0|1) [フォルダの位置]"
function Send-VolStates($writer) {
    $cache = @{}
    foreach ($v in @($script:Cfg.Vol)) {
        $src = "$($v.Act.device)|$($v.Act.app)"
        if (-not $cache.ContainsKey($src)) {
            try { $st = Get-DeckVolume $v.Act; $cache[$src] = "$($st.Level) $([int][bool]$st.Mute)" } catch { $cache[$src] = $null }
        }
        $val = $cache[$src]
        if ($null -eq $val) { continue }
        $key = "$($v.Page):$($v.Path):$($v.Index)"
        if ($script:SentVol[$key] -ne $val) {
            Send-Line $writer ("VOLS $($v.Page) $($v.Index) $val" + $(if ($v.Path) { " $($v.Path)" } else { '' }))
            $script:SentVol[$key] = $val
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

# ---------------- プロファイルの切り替え ----------------
function Switch-DeckProfile([string]$name, [switch]$Auto) {
    if (-not (Test-DeckProfileName $name) -or -not (Test-Path (Get-DeckProfilePath $Here $name))) { throw "プロファイルが見つかりません: $name" }
    if (-not $Auto) { $script:AutoHome = $null }   # 手動で切り替えたら、自動で元に戻さない
    if ($name -eq $script:ProfileName) { return }
    $script:ProfileName = $name
    $script:ConfigPath = Get-DeckProfilePath $Here $name
    if (-not $Auto) { Set-ActiveProfile $Here $name }   # 自動切替は保存しない (再起動時は元のプロファイル)
    $Shared.ActiveProfile = $name
    $script:Cfg.Stamp = [DateTime]::MinValue   # 次のループで読み直して端末へ送る
    Write-Host "[プロファイル] 「$name」に切り替え" -ForegroundColor Cyan
}

# ---------------- PC のホットキー (hotkeys.json) ----------------
#   { "hotkeys": [ { "keys": "ctrl+alt+1", "do": "page", "page": "main" }, { "keys": "ctrl+alt+right", "do": "next" }, ... ] }
#   do: page (page = 名前か番号) / next / prev / profile (profile = 名前) / wake (画面を点ける)
$script:HotkeyPath = Join-Path $Here 'hotkeys.json'
$script:HotkeyStamp = $null
$script:Hotkeys = @()

# ファイルが変わったら登録し直す (登録は必ずこのスレッドで。押されたかは Invoke-Hotkeys で見る)
function Update-Hotkeys {
    $it = Get-Item -LiteralPath $script:HotkeyPath -ErrorAction SilentlyContinue
    $stamp = if ($it) { $it.LastWriteTimeUtc } else { [DateTime]::MinValue }
    if ($stamp -eq $script:HotkeyStamp) { return }
    $script:HotkeyStamp = $stamp
    [DeckHotkey]::Clear()
    $script:Hotkeys = @()
    $list = @()
    if ($it) {
        try { $list = @(([IO.File]::ReadAllText($script:HotkeyPath, [Text.Encoding]::UTF8) | ConvertFrom-Json).hotkeys) }
        catch { Write-Warning "hotkeys.json を読めません: $($_.Exception.Message)" }
    }
    $status = New-Object System.Collections.ArrayList
    $id = 1
    foreach ($h in $list) {
        $err = if (-not $h -or -not $h.keys) { 'キーが空です' } else { [DeckHotkey]::Register($id, [string]$h.keys) }
        if (-not $err) { $script:Hotkeys += [pscustomobject]@{ Id = $id; Hk = $h } }
        [void]$status.Add(@{ keys = [string]$h.keys; error = $err })
        $id++
    }
    $Shared.HotkeyStatus = ConvertTo-Json -InputObject @($status) -Compress
    if ($list.Count) { Write-Host "[ホットキー] $($script:Hotkeys.Count) / $($list.Count) 件を登録" -ForegroundColor Cyan }
}

# 押されたホットキーを実行 ($writer が無い = 端末未接続: プロファイル切り替えだけ)
function Invoke-Hotkeys($writer) {
    foreach ($id in [DeckHotkey]::Poll()) {
        $h = ($script:Hotkeys | Where-Object { $_.Id -eq $id } | Select-Object -First 1).Hk
        if (-not $h) { continue }
        Write-Host "[ホットキー] $($h.keys) → $($h.do)" -ForegroundColor Magenta
        try {
            $cmd = $null
            switch ([string]$h.do) {
                'page' {
                    $pages = @($script:Cfg.Obj.pages)
                    $n = -1
                    for ($k = 0; $k -lt $pages.Count; $k++) { if ([string]$pages[$k].name -eq [string]$h.page) { $n = $k; break } }
                    if ($n -lt 0 -and "$($h.page)" -match '^\d+$') { $n = [int]$h.page - 1 }   # 番号は 1 から
                    if ($n -lt 0 -or $n -ge $pages.Count) { throw "ページ「$($h.page)」がありません (プロファイル「$($script:ProfileName)」)" }
                    $cmd = "PAGE $n"
                }
                'next' { $cmd = 'PAGE +1' }
                'prev' { $cmd = 'PAGE -1' }
                'wake' { $cmd = 'PAGE .' }
                'profile' { Switch-DeckProfile ([string]$h.profile); $cmd = 'PAGE .' }
                default { throw "知らない動作: $($h.do)" }
            }
            if ($cmd -and $writer) { Send-Line $writer $cmd }
        } catch { Write-Warning "[ホットキー] $($_.Exception.Message)" }
    }
}

# エディタの「端末に表示」で切り替えられた時
function Sync-ActiveProfile {
    $want = $Shared.ActiveProfile
    if (-not $want -or $want -eq $script:ProfileName) { return }
    try { Switch-DeckProfile $want }
    catch { Write-Warning $_.Exception.Message; $Shared.ActiveProfile = $script:ProfileName }
}

function Connect-DeckClient($client) {
    $client.NoDelay = $true
    $stream = $client.GetStream()
    $utf8 = New-Object Text.UTF8Encoding $false
    $writer = New-Object IO.StreamWriter($stream, $utf8)
    $writer.AutoFlush = $true
    $writer.NewLine = "`n"
    if ($script:Cfg.Stamp -eq [DateTime]::MinValue) { $script:Cfg = Read-DeckConfig; Update-SmartRules }   # 未接続の間にプロファイルが変わった
    Send-Line $writer ("CONFIG " + $script:Cfg.Line)

    $buf = New-Object byte[] 4096
    $pending = New-Object 'System.Collections.Generic.List[byte]'
    $lastRx = Get-Date
    $sentAuto = -2
    $nextSmart = Get-Date
    $nextProfRules = Get-Date
    $script:SentState = @{}
    $script:SentRun = @{}
    $script:SentVol = @{}
    $script:SentArt = $null
    $script:SentYtVer = -2
    $script:SentThumbs = New-Object 'System.Collections.Generic.HashSet[string]'
    # 接続した時点ですでに再生中なら切り替えない (サーバー再起動のたびにページが飛ばないように)
    $script:YtWasAlive = $Shared.YtJson -and (([DateTime]::UtcNow - $Shared.YtSeen).TotalSeconds -lt 6)
    $script:YtStoppedSince = $null
    $nextSync = Get-Date
    $nextLive = Get-Date
    $nextWeather = Get-Date
    $nextUsageSave = Get-Date
    $script:NextTimeOnly = [DateTime]::MinValue
    $Shared.DeviceOn = $true
    while ($true) {
        Invoke-Hotkeys $writer   # PC のホットキー (押されていなければすぐ戻る)
        $ask = $null
        while ($Shared.AskOut.TryDequeue([ref]$ask)) { Send-Line $writer $ask }   # AI の承認の表示・取り消し
        if ((Get-Date) -ge $nextLive) {
            $nextLive = (Get-Date).AddSeconds(1)
            if ($script:Cfg.Live -and (Get-Date) -ge $nextWeather) { $nextWeather = (Get-Date).AddSeconds(30); Update-Weather }
            Send-Live $writer
            Send-RunStates $writer
        }
        if ((Get-Date) -ge $nextSync) {
            $nextSync = (Get-Date).AddMilliseconds(400)
            Sync-ActiveProfile
            Send-YtState $writer
            Update-YtAuto $writer
            Send-SyncStates $writer
            Send-VolStates $writer
            Receive-DeckJobs $writer
            if ((Get-Date) -ge $nextUsageSave) { $nextUsageSave = (Get-Date).AddSeconds(5); Save-DeckUsage }
        }
        if ((Get-Date) -ge $nextSmart) {
            $nextSmart = (Get-Date).AddMilliseconds(300)
            if ((Get-Date) -ge $nextProfRules) { $nextProfRules = (Get-Date).AddSeconds(2); Update-ProfileRules; Update-Hotkeys }   # エディタでの変更を拾う
            $fgChanged = Update-Foreground
            Update-SmartProfile $fgChanged   # 先にプロファイル (切り替わったら次のループで新しい配置)
            $sp = Get-SmartPage $fgChanged
            if ($sp -ne $sentAuto) {
                Send-Line $writer "AUTO $sp"
                if ($sp -ge 0) { Write-Host "[自動] ページ「$(@($script:Cfg.Obj.pages)[$sp].name)」に切替" -ForegroundColor Magenta }
                elseif ($sentAuto -ge 0) { Write-Host '[自動] 元のページに戻す' -ForegroundColor Magenta }
                $sentAuto = $sp
            }
        }
        # 表示中のプロファイルのファイルが一瞬無い時 (名前変更・削除の途中) は、切り替えを待つ
        $cfgItem = Get-Item -LiteralPath $ConfigPath -ErrorAction SilentlyContinue
        $stamp = if ($cfgItem) { $cfgItem.LastWriteTimeUtc } else { $script:Cfg.Stamp }
        if ($stamp -ne $script:Cfg.Stamp) {
            Start-Sleep -Milliseconds 150   # 保存途中を読まないよう少し待つ
            try {
                $script:Cfg = Read-DeckConfig
                Update-SmartRules
                $sentAuto = -2
                $script:SentState = @{}
                $script:SentRun = @{}
                $script:SentVol = @{}
                $nextWeather = Get-Date   # 天気の場所が増えていたらすぐ取る
                Send-Line $writer ("CONFIG " + $script:Cfg.Line)
                Write-Host "[設定] プロファイル「$($script:ProfileName)」を読み込みました" -ForegroundColor Cyan
            } catch {
                $script:Cfg.Stamp = $stamp
                $msg = $_.Exception.Message -replace '[\r\n]+', ' '
                Write-Warning "プロファイル「$($script:ProfileName)」の読み込みに失敗: $msg"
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
        & $Adb reverse "tcp:$ScreenPort" "tcp:$ScreenPort" 2>$null | Out-Null   # モニターページの画面送り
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
try { $listener.Start(); [DeckSys]::NoInherit($listener.Server.Handle) }
catch {
    Write-Host "サーバーはすでに起動しています (ポート $Port 使用中)。止めるには stop.bat を実行してください。" -ForegroundColor Yellow
    exit 0
}

# 画面なし (自動起動) の時も様子が分かるようにログを残す
#   前回までの分は server.1.log (新しい) 〜 server.5.log (古い) に残す (止まった原因を後から調べるため)
if ($Log) {
    $cur = Join-Path $Here 'server.log'
    if (Test-Path -LiteralPath $cur) {
        try {
            for ($k = 4; $k -ge 1; $k--) {
                $old = Join-Path $Here "server.$k.log"
                if (Test-Path -LiteralPath $old) { Move-Item -LiteralPath $old (Join-Path $Here "server.$($k + 1).log") -Force -ErrorAction Stop }
            }
            Move-Item -LiteralPath $cur (Join-Path $Here 'server.1.log') -Force -ErrorAction Stop
        } catch { Write-Warning "前回のログを残せませんでした: $($_.Exception.Message)" }
    }
}
if ($Log) { try { Start-Transcript -Path (Join-Path $Here 'server.log') -Force | Out-Null } catch { } }

$Adb = Find-Adb
if (-not $Adb) { Write-Warning 'adb が見つかりません。Android SDK platform-tools をインストールしてください。' }
else { Write-Host "adb: $Adb" }

Initialize-DeckConfig $Here   # 初回は見本の配置から deck.json を作る

# 前回端末に表示していたプロファイルから始める
$script:ProfileName = Get-ActiveProfile $Here
$script:ConfigPath = Get-DeckProfilePath $Here $script:ProfileName
Write-Host "プロファイル: $($script:ProfileName)"

try { $script:Cfg = Read-DeckConfig; Update-SmartRules }
catch { Write-Error "$(Split-Path $script:ConfigPath -Leaf) を読めません: $($_.Exception.Message)"; exit 1 }

# ボタン配置エディタ (ブラウザ用) を別スレッドで起動
$EditorPort = $Port + 1
$ScreenPort = $Port + 3   # 8768: モニターページ
$Shared = New-DeckShared   # エディタ/YouTube 拡張のスレッドと共有
$Shared.ActiveProfile = $script:ProfileName
Initialize-DeckUsage       # 押した回数・履歴 (usage.json) を読み込む
Start-DeckObs              # OBS との接続 (OBS が動いていなければ 3 秒ごとに再挑戦)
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

# 再生中の曲を読むスレッド (Spotify・ブラウザ等。曲名・ジャケットを $Shared に置く)
$mdRs = [runspacefactory]::CreateRunspace()
$mdRs.Open()
$mdPs = [powershell]::Create()
$mdPs.Runspace = $mdRs
[void]$mdPs.AddCommand((Join-Path $Here 'media.ps1')).AddParameter('Shared', $Shared)
$null = $mdPs.BeginInvoke()

# クリップボード履歴を取るスレッド (クリップボードは STA が必要)
$cbRs = [runspacefactory]::CreateRunspace()
$cbRs.ApartmentState = 'STA'
$cbRs.Open()
$cbPs = [powershell]::Create()
$cbPs.Runspace = $cbRs
[void]$cbPs.AddCommand((Join-Path $Here 'clip.ps1')).AddParameter('Shared', $Shared)
$null = $cbPs.BeginInvoke()

# モニターページ: PC の画面を端末へ送る (C# の別スレッド。端末が「モニター」ページを開いた時だけつながる)
try { [DeckScreen]::Start($ScreenPort); Write-Host "モニターページ用の画面送り: 127.0.0.1:$ScreenPort" }
catch { Write-Warning "画面送りを起動できませんでした: $($_.Exception.Message)" }

Write-Host "Stream Deck サーバー起動 (127.0.0.1:$Port)。Ctrl+C で終了。" -ForegroundColor Cyan
Write-Host "ボタンはエディタで保存すると即反映されます。"

$nextSync = [DateTime]::MinValue
try {
    while ($true) {
        if ((Get-Date) -ge $nextSync) { Sync-Device; Sync-ActiveProfile; Update-Hotkeys; $nextSync = (Get-Date).AddSeconds(3) }
        Invoke-Hotkeys $null   # 端末がつながっていない間も、プロファイルの切り替えは効く
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 200; continue }
        $client = $listener.AcceptTcpClient()
        try { Connect-DeckClient $client }
        catch { Write-Host "[切断] $($_.Exception.Message)" -ForegroundColor Yellow }
        finally { $Shared.DeviceOn = $false; Clear-TrackpadHeld; $client.Close(); Write-Host '[切断] 端末アプリとの接続が切れました' -ForegroundColor Yellow }
    }
} finally {
    $listener.Stop()
}
