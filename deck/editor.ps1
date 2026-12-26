# Android Stream Deck - ボタン配置エディタ (http://localhost:8766/)
# server.ps1 から自動起動される。単体でも動く: powershell -File editor.ps1
param([int]$Port = 8766, [string]$Dir)

$ErrorActionPreference = 'Continue'
if (-not $Dir) { $Dir = Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $Dir 'common.ps1')
Initialize-DeckConfig $Dir   # 単体で起動した時も、配置が無ければ見本から作る
$ConfigPath = Join-Path $Dir 'deck.json'
$HtmlPath = Join-Path $Dir 'editor.html'
$Origin = "http://localhost:$Port"
if (-not $Shared) { $Shared = New-DeckShared }   # server.ps1 から起動された時はサーバーと共有される

function Send-Error($ctx, [string]$msg) { Send-Text $ctx (ConvertTo-Json -InputObject @{ error = $msg } -Compress) 'application/json; charset=utf-8' 400 }

# ?profile=名前 のファイル (省略時はメイン)。無ければエラーを返して $null
function Get-ProfileFile($ctx) {
    $name = [string](Get-Query $ctx 'profile')
    if (-not $name) { $name = $script:MainProfile }
    $f = Get-DeckProfilePath $Dir $name
    if (-not (Test-DeckProfileName $name) -or -not (Test-Path $f)) { Send-Error $ctx "プロファイル「$name」がありません"; return $null }
    return $f
}

# YouTube 拡張機能からの報告: 再生中のタブを 1 つ選び、その状態を保存して、端末からの操作を返す
function Invoke-YtTick($ctx) {
    $o = $ctx.Request.Headers['Origin']
    if ($ctx.Request.Headers['X-Deck'] -ne '1' -or ($o -and -not $o.StartsWith('chrome-extension://'))) {
        Send-Text $ctx '{"error":"forbidden"}' 'application/json' 403; return
    }
    $reader = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd() | ConvertFrom-Json
    $s = $body.state
    $tab = [string]$body.tab
    $now = [DateTime]::UtcNow
    $active = ($Shared.YtTab -eq $tab)
    $stale = (-not $Shared.YtTab) -or (($now - $Shared.YtSeen).TotalSeconds -gt 5)
    # 別のタブが再生を始めたら、そちらを操作対象にする
    if (-not $active -and ($stale -or (-not $s.paused -and $Shared.YtPaused))) { $Shared.YtTab = $tab; $active = $true }
    $cmds = @()
    if ($active) {
        $Shared.YtSeen = $now
        $Shared.YtPaused = [bool]$s.paused
        # サムネイルは PC 側で取得して端末へ送る (端末はネットに出なくてよい)
        $ids = @(@($s.id) + @($s.feed.items | ForEach-Object { $_.id }) + @($s.cands | ForEach-Object { $_.id }) | Where-Object { $_ -match '^[\w-]{6,20}$' } | Select-Object -Unique)
        $fetched = 0
        foreach ($id in $ids) {
            if ($Shared.Thumbs.ContainsKey($id) -or $fetched -ge 6) { continue }
            try {
                $wc = New-Object Net.WebClient
                $Shared.Thumbs[$id] = [Convert]::ToBase64String($wc.DownloadData("https://i.ytimg.com/vi/$id/mqdefault.jpg"))
            } catch { $Shared.Thumbs[$id] = '' }
            $fetched++
        }
        if ($Shared.Thumbs.Count -gt 400) { $Shared.Thumbs.Clear() }
        $Shared.YtIds = $ids
        $Shared.YtJson = ConvertTo-Json -InputObject $s -Depth 6 -Compress
        $Shared.YtVer++
        $c = $null
        while ($Shared.YtCmds.TryDequeue([ref]$c)) { $cmds += $c }
    }
    Send-Text $ctx (ConvertTo-Json -InputObject @{ cmds = @($cmds) } -Compress)
}

function Send-Bytes($ctx, [byte[]]$bytes, [string]$type, [int]$status = 200, [string]$cache = 'no-store') {
    $r = $ctx.Response
    $r.StatusCode = $status
    $r.ContentType = $type
    $r.Headers['Cache-Control'] = $cache
    $r.ContentLength64 = $bytes.Length
    $r.OutputStream.Write($bytes, 0, $bytes.Length)
}

function Send-Text($ctx, [string]$text, [string]$type = 'application/json; charset=utf-8', [int]$status = 200) {
    Send-Bytes $ctx ([Text.Encoding]::UTF8.GetBytes($text)) $type $status
}

function Get-Query($ctx, [string]$key) {
    # HttpListener の QueryString は日本語を化けさせるので自前で UTF-8 デコード
    foreach ($kv in $ctx.Request.Url.Query.TrimStart('?').Split('&')) {
        $i = $kv.IndexOf('=')
        if ($i -gt 0 -and $kv.Substring(0, $i) -eq $key) {
            return [Uri]::UnescapeDataString($kv.Substring($i + 1).Replace('+', ' '))
        }
    }
    return $null
}

function Invoke-EditorRequest($ctx) {
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath
    switch ("$($req.HttpMethod) $path") {
        'GET /' {
            Send-Text $ctx ([IO.File]::ReadAllText($HtmlPath, [Text.Encoding]::UTF8)) 'text/html; charset=utf-8'
        }
        'GET /api/config' {
            $f = Get-ProfileFile $ctx; if (-not $f) { return }
            Send-Text $ctx ([IO.File]::ReadAllText($f, [Text.Encoding]::UTF8))
        }
        'POST /api/config' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $f = Get-ProfileFile $ctx; if (-not $f) { return }
            $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $body = $reader.ReadToEnd()
            try { $null = $body | ConvertFrom-Json }
            catch { Send-Text $ctx (@{ error = $_.Exception.Message } | ConvertTo-Json -Compress) 'application/json' 400; return }
            [IO.File]::WriteAllText($f, $body, (New-Object Text.UTF8Encoding $false))
            Send-Text $ctx '{"ok":true}'
        }
        # ---- プロファイル ----
        'GET /api/profiles' {
            $active = if ($Shared.ActiveProfile) { $Shared.ActiveProfile } else { Get-ActiveProfile $Dir }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ profiles = @(Get-DeckProfiles $Dir); active = $active } -Compress)
        }
        'POST /api/profile/create' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $name = [string](Get-Query $ctx 'name'); $from = [string](Get-Query $ctx 'from')
            if (-not (Test-DeckProfileName $name)) { Send-Error $ctx '名前に使えない文字があります (\ / : * ? " < > | は使えません、40 文字まで)'; return }
            $dest = Get-DeckProfilePath $Dir $name
            if (Test-Path $dest) { Send-Error $ctx "「$name」はもうあります"; return }
            New-Item -ItemType Directory -Force (Join-Path $Dir 'profiles') | Out-Null
            if ($from) {
                $src = Get-DeckProfilePath $Dir $from
                if (-not (Test-Path $src)) { Send-Error $ctx "コピー元「$from」がありません"; return }
                Copy-Item $src $dest
            } else {
                # 空のプロファイル (向き・列・行・画面の設定はメインに合わせる)
                $main = [IO.File]::ReadAllText((Get-DeckProfilePath $Dir $script:MainProfile), [Text.Encoding]::UTF8) | ConvertFrom-Json
                $blank = [ordered]@{ orientation = $main.orientation; columns = $main.columns; rows = $main.rows; background = $main.background; pages = @(@{ name = 'main'; buttons = @() }) }
                if ($main.display) { $blank.display = $main.display }
                [IO.File]::WriteAllText($dest, (ConvertTo-Json -InputObject $blank -Depth 10), (New-Object Text.UTF8Encoding $false))
            }
            Send-Text $ctx '{"ok":true}'
        }
        'POST /api/profile/rename' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $name = [string](Get-Query $ctx 'name'); $to = [string](Get-Query $ctx 'to')
            if ($name -eq $script:MainProfile) { Send-Error $ctx '「メイン」の名前は変えられません'; return }
            if (-not (Test-DeckProfileName $to)) { Send-Error $ctx '名前に使えない文字があります'; return }
            $src = Get-DeckProfilePath $Dir $name; $dest = Get-DeckProfilePath $Dir $to
            if (-not (Test-Path $src)) { Send-Error $ctx "「$name」がありません"; return }
            if (Test-Path $dest) { Send-Error $ctx "「$to」はもうあります"; return }
            Move-Item $src $dest
            if ($Shared.ActiveProfile -eq $name) { Set-ActiveProfile $Dir $to; $Shared.ActiveProfile = $to }
            Send-Text $ctx '{"ok":true}'
        }
        'POST /api/profile/delete' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $name = [string](Get-Query $ctx 'name')
            if ($name -eq $script:MainProfile) { Send-Error $ctx '「メイン」は削除できません'; return }
            $f = Get-DeckProfilePath $Dir $name
            if (-not (Test-DeckProfileName $name) -or -not (Test-Path $f)) { Send-Error $ctx "「$name」がありません"; return }
            if ($Shared.ActiveProfile -eq $name) { $Shared.ActiveProfile = $script:MainProfile }   # 表示中ならメインに戻す (サーバーが切り替える)
            Remove-Item $f
            Send-Text $ctx '{"ok":true}'
        }
        'POST /api/profile/activate' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $name = [string](Get-Query $ctx 'name')
            if (-not (Test-DeckProfileName $name) -or -not (Test-Path (Get-DeckProfilePath $Dir $name))) { Send-Error $ctx "「$name」がありません"; return }
            $Shared.ActiveProfile = $name   # サーバーが 0.4 秒以内に端末へ反映
            Set-ActiveProfile $Dir $name
            Send-Text $ctx '{"ok":true}'
        }
        'GET /api/monitors' {   # モニターページで映す画面の候補
            Send-Text $ctx ([DeckScreen]::ListText()) 'text/plain; charset=utf-8'
        }
        'GET /api/apps' {
            $script:StartApps = @(Get-StartApps)
            $list = @($script:StartApps | Sort-Object Name | ForEach-Object { [pscustomobject]@{ name = $_.Name; id = $_.AppID } })
            Send-Text $ctx (ConvertTo-Json -InputObject $list -Compress)
        }
        'GET /api/icon' {
            $png = Get-IconPng (Get-Query $ctx 'src')
            if ($png) { Send-Bytes $ctx $png 'image/png' 200 'max-age=600' }
            else { $ctx.Response.StatusCode = 404 }
        }
        'POST /api/yt/tick' { Invoke-YtTick $ctx }
        'POST /api/image' {
            # 自分の画像: 受け取った画像を最大 256px の PNG にして deck\icons に保存 (同じ画像は同じファイル)
            if (-not (Test-EditorRequest $ctx)) { return }
            if ($req.ContentLength64 -gt 20MB) { Send-Error $ctx '画像が大きすぎます (20MB まで)'; return }
            $ms = New-Object IO.MemoryStream
            $req.InputStream.CopyTo($ms)
            try { $path = Save-DeckImage $ms.ToArray() ([string](Get-Query $ctx 'name')) }
            catch { Send-Error $ctx "画像を読めませんでした (PNG / JPG / GIF / BMP に対応): $($_.Exception.Message)"; return }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ path = $path } -Compress)
        }
        'GET /api/image' {
            $f = Resolve-DeckImage ([string](Get-Query $ctx 'path'))
            if ($f) { Send-Bytes $ctx ([IO.File]::ReadAllBytes($f)) 'image/png' 200 'max-age=3600' }
            else { $ctx.Response.StatusCode = 404 }
        }
        'GET /api/yt/state' {
            # 確認用: 拡張機能から最後に届いた YouTube の状態
            Send-Text $ctx $(if ($Shared.YtJson) { $Shared.YtJson } else { '{}' })
        }
        'GET /api/export' {
            # すべてのプロファイルと画像・音・ショートカットを zip で
            $bytes = Export-DeckBundle $Dir
            $ctx.Response.Headers['Content-Disposition'] = 'attachment; filename="ha006-deck-{0}.zip"' -f (Get-Date -Format 'yyyyMMdd-HHmm')
            Send-Bytes $ctx $bytes 'application/zip'
        }
        'POST /api/import' {
            if (-not (Test-EditorRequest $ctx)) { return }
            if ($req.ContentLength64 -gt 300MB) { Send-Error $ctx 'ファイルが大きすぎます'; return }
            $ms = New-Object IO.MemoryStream
            $req.InputStream.CopyTo($ms)
            try { $r = Import-DeckBundle $ms.ToArray() $Dir }
            catch { Send-Error $ctx $_.Exception.Message; return }
            Send-Text $ctx (ConvertTo-Json -InputObject $r -Compress)
        }
        'GET /api/usage' {
            # 押した回数・履歴 (サーバーが 5 秒ごとに usage.json へ書き出す)
            $f = Join-Path $Dir 'usage.json'
            $t = if (Test-Path $f) { [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) } else { '' }
            Send-Text $ctx $(if ($t) { $t } else { '{"counts":{},"recent":[]}' })
        }
        'POST /api/usage/clear' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $Shared.UsageClear = $true   # サーバー側の記録も消す (次の保存で空になる)
            [IO.File]::WriteAllText((Join-Path $Dir 'usage.json'), '{"counts":{},"recent":[]}', (New-Object Text.UTF8Encoding $false))
            Send-Text $ctx '{"ok":true}'
        }
        'GET /api/hotkeys' {
            # PC のホットキー設定と、サーバーでの登録結果
            $f = Join-Path $Dir 'hotkeys.json'
            $t = if (Test-Path $f) { [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) } else { '{"hotkeys":[]}' }
            Send-Text $ctx ('{"config":' + $t + ',"status":' + $(if ($Shared.HotkeyStatus) { $Shared.HotkeyStatus } else { '[]' }) + '}')
        }
        'POST /api/hotkeys' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $body = (New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)).ReadToEnd()
            try { $j = $body | ConvertFrom-Json; if ($null -eq $j.hotkeys) { throw 'hotkeys がありません' } }
            catch { Send-Error $ctx "形式が正しくありません: $($_.Exception.Message)"; return }
            [IO.File]::WriteAllText((Join-Path $Dir 'hotkeys.json'), $body, (New-Object Text.UTF8Encoding $false))
            Send-Text $ctx '{"ok":true}'
        }
        'GET /api/audioapps' {
            # 音声を使っているアプリのプロセス名 (音量スライダーの候補)
            $names = @(); try { $names = @([DeckAudio]::AppNames()) } catch { }
            Send-Text $ctx (ConvertTo-Json -InputObject $names -Compress)
        }
        'GET /api/audiodevs' {
            # オーディオの出力先・入力先の候補 (今使えるデバイスと、今の既定)
            $o = '[]'; $i = '[]'
            try { $o = [DeckAudioDev]::ListJson(0); $i = [DeckAudioDev]::ListJson(1) } catch { }
            Send-Text $ctx ('{"out":' + $o + ',"in":' + $i + '}')
        }
        'POST /api/rec/start' {
            # マクロ記録の開始 (delay ミリ秒後から、最大 max 秒)
            if (-not (Test-EditorRequest $ctx)) { return }
            $delay = 3000; $max = 60
            try { $delay = [int](Get-Query $ctx 'delay'); $max = [int](Get-Query $ctx 'max') } catch { }
            if ($max -le 0) { $max = 60 }
            [DeckRec]::Start($delay, $max)
            Send-Text $ctx '{"ok":true}'
        }
        'POST /api/rec/stop' {
            # 停止して記録を返す (サーバーには残さない)
            if (-not (Test-EditorRequest $ctx)) { return }
            [DeckRec]::Stop()
            $ev = [DeckRec]::Events()
            [DeckRec]::Clear()
            Send-Text $ctx ('{"events":' + $ev + '}')
        }
        'GET /api/rec' {
            Send-Text $ctx (ConvertTo-Json -InputObject @{ state = [DeckRec]::State; count = [DeckRec]::Count; left = [DeckRec]::Left } -Compress)
        }
        # ---- AI (Claude Code) の承認を端末で行う (approve-hook.ps1 から呼ばれる) ----
        'POST /api/approve' {
            if (-not (Test-EditorRequest $ctx)) { return }
            if (-not $Shared.DeviceOn) { Send-Text $ctx '{"id":null}'; return }   # 端末がない時は PC の画面で確認してもらう
            $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            try { $o = $reader.ReadToEnd() | ConvertFrom-Json } catch { Send-Error $ctx 'JSON が読めません'; return }
            $detail = [string]$o.detail
            if ($detail.Length -gt 2000) { $detail = $detail.Substring(0, 2000) + ' …' }
            $id = [guid]::NewGuid().ToString('N').Substring(0, 10)
            $Shared.Approvals[$id] = 'wait'
            $ask = @{ id = $id; title = [string]$o.title; detail = $detail }
            $Shared.AskOut.Enqueue('ASK ' + (ConvertTo-Json -InputObject $ask -Compress))
            Send-Text $ctx (ConvertTo-Json -InputObject @{ id = $id } -Compress)
        }
        'GET /api/approve' {
            # 返事を待つ (決まったら一度だけ返して消す)
            $id = [string](Get-Query $ctx 'id')
            $d = $Shared.Approvals[$id]
            if ($d -eq 'allow' -or $d -eq 'deny') { $Shared.Approvals.Remove($id) }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ decision = $d } -Compress)
        }
        'POST /api/approve/cancel' {
            # 時間切れ・PC 側で答えた時は端末の表示を閉じる
            if (-not (Test-EditorRequest $ctx)) { return }
            $id = [string](Get-Query $ctx 'id')
            if ($id -match '^[0-9a-f]{10}$') { $Shared.Approvals.Remove($id); $Shared.AskOut.Enqueue("ASKEND $id") }
            Send-Text $ctx '{"ok":true}'
        }
        'GET /api/drives' {
            # ディスクの空き容量の候補 (内蔵・外付けのドライブ文字)
            $names = @([IO.DriveInfo]::GetDrives() | Where-Object { try { $_.IsReady -and $_.DriveType -in 'Fixed', 'Removable' } catch { $false } } | ForEach-Object { $_.Name.Substring(0, 1) })
            Send-Text $ctx (ConvertTo-Json -InputObject $names -Compress)
        }
        'GET /api/windows' {
            # ウィンドウ配置の候補: 今ウィンドウを開いているアプリのプロセス名とモニターの台数
            $names = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.ProcessName -notin 'ApplicationFrameHost', 'TextInputHost', 'explorer', 'SystemSettings' } |
                ForEach-Object { $_.ProcessName } | Sort-Object -Unique)
            $mons = 1; try { Add-Type -AssemblyName System.Windows.Forms; $mons = [Windows.Forms.Screen]::AllScreens.Count } catch { }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ procs = $names; monitors = $mons } -Compress)
        }
        'GET /api/sounds' { Send-Text $ctx (ConvertTo-Json -InputObject (Get-DeckSounds) -Compress) }
        'POST /api/sound' {
            # 自分の効果音を追加 (deck\sounds に保存)
            if (-not (Test-EditorRequest $ctx)) { return }
            if ($req.ContentLength64 -gt 20MB) { Send-Error $ctx '音声ファイルが大きすぎます (20MB まで)'; return }
            $ms = New-Object IO.MemoryStream
            $req.InputStream.CopyTo($ms)
            try { $path = Save-DeckSound $ms.ToArray() ([string](Get-Query $ctx 'name')) }
            catch { Send-Error $ctx "追加できませんでした: $($_.Exception.Message)"; return }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ path = $path } -Compress)
        }
        'POST /api/sound/play' {
            # エディタの「▶ 試聴」/「■ 止める」
            if (-not (Test-EditorRequest $ctx)) { return }
            try {
                if (Get-Query $ctx 'stop') { [DeckSound]::StopAll() }
                else { Invoke-DeckSound ([string](Get-Query $ctx 'file')) (Get-Query $ctx 'volume') }
                Send-Text $ctx '{"ok":true}'
            } catch { Send-Error $ctx $_.Exception.Message }
        }
        'GET /api/obs' {
            # OBS の接続状態・シーン・音声の一覧 (エディタの候補用。サーバーと同じプロセスの接続を見る)
            if ('DeckObs' -as [type]) { Send-Text $ctx ([DeckObs]::StatusJson()) } else { Send-Text $ctx '{"connected":false}' }
        }
        'POST /api/pick' {
            # PC 側でファイル選択ダイアログを開き、フルパスを返す
            if (-not (Test-EditorRequest $ctx)) { return }
            $p = if ((Get-Query $ctx 'folder') -eq '1') { Show-FolderPicker } else { Show-FilePicker ((Get-Query $ctx 'any') -eq '1') }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ path = $p } -Compress)
        }
        'POST /api/shortcut' {
            # ブラウザへドロップされた .lnk / .url を deck\shortcuts に保存 (ブラウザからは元のパスが分からないため)
            if (-not (Test-EditorRequest $ctx)) { return }
            $name = [IO.Path]::GetFileName([string](Get-Query $ctx 'name'))
            foreach ($c in [IO.Path]::GetInvalidFileNameChars()) { $name = $name.Replace([string]$c, '_') }
            if ($name -notmatch '\.(lnk|url)$' -or $req.ContentLength64 -gt 1MB) {
                Send-Text $ctx '{"error":"lnk / url のみ (1MB まで)"}' 'application/json' 400; return
            }
            $dir = Join-Path $Dir 'shortcuts'
            New-Item -ItemType Directory -Force $dir | Out-Null
            $dest = Join-Path $dir $name
            $fs = [IO.File]::Create($dest)
            try { $req.InputStream.CopyTo($fs) } finally { $fs.Close() }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ path = $dest } -Compress)
        }
        default { $ctx.Response.StatusCode = 404 }
    }
}

# 他サイトからの書き換え (CSRF) を防ぐ: 独自ヘッダ必須 + Origin 確認
function Test-EditorRequest($ctx) {
    $o = $ctx.Request.Headers['Origin']
    if ($ctx.Request.Headers['X-Deck'] -ne '1' -or ($o -and $o -ne $Origin)) {
        Send-Text $ctx '{"error":"forbidden"}' 'application/json' 403
        return $false
    }
    return $true
}

Add-Type -AssemblyName System.Windows.Forms
function New-PickerOwner {
    # ブラウザの裏に隠れないよう、最前面の透明フォームを親にする
    $owner = New-Object Windows.Forms.Form
    $owner.TopMost = $true; $owner.ShowInTaskbar = $false; $owner.Opacity = 0
    $owner.StartPosition = 'CenterScreen'; $owner.Size = New-Object Drawing.Size 1, 1
    $owner.Show(); $owner.Activate()
    return $owner
}
function Show-FolderPicker {
    $owner = New-PickerOwner
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'ボタンで開くフォルダを選択'
    $dlg.ShowNewFolderButton = $false
    try {
        if ($dlg.ShowDialog($owner) -eq [Windows.Forms.DialogResult]::OK) { return $dlg.SelectedPath }
        return $null
    } finally { $dlg.Dispose(); $owner.Close(); $owner.Dispose() }
}
function Show-FilePicker([bool]$any) {
    $owner = New-PickerOwner
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Title = if ($any) { 'ボタンで開くファイルを選択' } else { 'ボタンにするアプリ / ショートカット / ファイルを選択' }
    $dlg.Filter = 'アプリ・ショートカット (*.exe;*.lnk;*.url;*.bat;*.cmd)|*.exe;*.lnk;*.url;*.bat;*.cmd|すべてのファイル (*.*)|*.*'
    if ($any) { $dlg.FilterIndex = 2 }
    $dlg.DereferenceLinks = $false
    $dlg.InitialDirectory = [Environment]::GetFolderPath('Desktop')
    try {
        if ($dlg.ShowDialog($owner) -eq [Windows.Forms.DialogResult]::OK) { return $dlg.FileName }
        return $null
    } finally { $dlg.Dispose(); $owner.Close(); $owner.Dispose() }
}

$http = New-Object Net.HttpListener
$http.Prefixes.Add("$Origin/")
$http.Start()
while ($http.IsListening) {
    $ctx = $http.GetContext()
    try { Invoke-EditorRequest $ctx }
    catch { try { $ctx.Response.StatusCode = 500 } catch { } }
    finally { try { $ctx.Response.Close() } catch { } }
}
