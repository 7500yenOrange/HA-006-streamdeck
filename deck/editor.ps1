# Android Stream Deck - ボタン配置エディタ (http://localhost:8766/)
# server.ps1 から自動起動される。単体でも動く: powershell -File editor.ps1
param([int]$Port = 8766, [string]$Dir)

$ErrorActionPreference = 'Continue'
if (-not $Dir) { $Dir = Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $Dir 'common.ps1')
$ConfigPath = Join-Path $Dir 'deck.json'
$HtmlPath = Join-Path $Dir 'editor.html'
$Origin = "http://localhost:$Port"
if (-not $Shared) { $Shared = New-DeckShared }   # server.ps1 から起動された時はサーバーと共有される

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
            Send-Text $ctx ([IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8))
        }
        'POST /api/config' {
            if (-not (Test-EditorRequest $ctx)) { return }
            $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $body = $reader.ReadToEnd()
            try { $null = $body | ConvertFrom-Json }
            catch { Send-Text $ctx (@{ error = $_.Exception.Message } | ConvertTo-Json -Compress) 'application/json' 400; return }
            [IO.File]::WriteAllText($ConfigPath, $body, (New-Object Text.UTF8Encoding $false))
            Send-Text $ctx '{"ok":true}'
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
        'GET /api/obs' {
            # OBS の接続状態・シーン・音声の一覧 (エディタの候補用。サーバーと同じプロセスの接続を見る)
            if ('DeckObs' -as [type]) { Send-Text $ctx ([DeckObs]::StatusJson()) } else { Send-Text $ctx '{"connected":false}' }
        }
        'POST /api/pick' {
            # PC 側でファイル選択ダイアログを開き、フルパスを返す
            if (-not (Test-EditorRequest $ctx)) { return }
            Send-Text $ctx (ConvertTo-Json -InputObject @{ path = (Show-FilePicker) } -Compress)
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
function Show-FilePicker {
    # ブラウザの裏に隠れないよう、最前面の透明フォームを親にする
    $owner = New-Object Windows.Forms.Form
    $owner.TopMost = $true; $owner.ShowInTaskbar = $false; $owner.Opacity = 0
    $owner.StartPosition = 'CenterScreen'; $owner.Size = New-Object Drawing.Size 1, 1
    $owner.Show(); $owner.Activate()
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Title = 'ボタンにするアプリ / ショートカット / ファイルを選択'
    $dlg.Filter = 'アプリ・ショートカット (*.exe;*.lnk;*.url;*.bat;*.cmd)|*.exe;*.lnk;*.url;*.bat;*.cmd|すべてのファイル (*.*)|*.*'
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
