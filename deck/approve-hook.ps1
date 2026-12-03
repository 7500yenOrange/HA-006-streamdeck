# Claude Code の「実行していい？」を端末に表示して、端末の「許可」「拒否」で答える
# (Claude Code の PermissionRequest フック。設定は README の「AI の承認を端末で」を参照)
#  - 端末がつながっていない・サーバーが止まっている・時間切れの時は何もしない
#    → いつもどおり PC の画面で確認が出る (勝手に許可することはない)
param([int]$Wait = 120, [int]$Port = 8766)

function ConvertTo-AsciiJson([string]$s) {
    # 出力は ASCII だけにする (PowerShell 5.1 の標準出力の文字コードに左右されないように)
    [regex]::Replace($s, '[^\x20-\x7e]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

try {
    $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)
    $h = $reader.ReadToEnd() | ConvertFrom-Json
} catch { exit 0 }

$tool = [string]$h.tool_name
$ti = $h.tool_input
$title = 'AI の確認'
$detail = ''
switch -regex ($tool) {
    '^(Bash|PowerShell)$' {
        $title = 'コマンドの実行'
        $detail = [string]$ti.command
        if ($ti.description) { $detail = "$($ti.description)`n`n$detail" }
    }
    '^(Edit|Write|MultiEdit|NotebookEdit)$' { $title = 'ファイルの変更'; $detail = [string]$(if ($ti.file_path) { $ti.file_path } else { $ti.notebook_path }) }
    '^Read$' { $title = 'ファイルの読み取り'; $detail = [string]$ti.file_path }
    '^WebFetch$' { $title = 'Web ページの取得'; $detail = [string]$ti.url }
    '^WebSearch$' { $title = 'Web 検索'; $detail = [string]$ti.query }
    default {
        $title = 'ツールの使用'
        try { $detail = $ti | ConvertTo-Json -Depth 6 } catch { $detail = '' }
    }
}
$where = if ($h.cwd) { Split-Path -Leaf ([string]$h.cwd) } else { '' }
$detail = "[$tool]$(if ($where) { "  ($where)" })`n`n$detail"
$base = "http://localhost:$Port/api/approve"
$hdr = @{ 'X-Deck' = '1' }

try {
    $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject @{ title = $title; detail = $detail } -Compress))
    $r = Invoke-RestMethod -Method Post -Uri $base -Headers $hdr -Body $body -ContentType 'application/json; charset=utf-8' -TimeoutSec 3
} catch { exit 0 }   # サーバーが動いていない
$id = [string]$r.id
if (-not $id) { exit 0 }   # 端末がつながっていない

$deadline = (Get-Date).AddSeconds($Wait)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 400
    try { $d = [string](Invoke-RestMethod -Uri "$base`?id=$id" -TimeoutSec 3).decision } catch { break }
    if ($d -eq 'allow') {
        [Console]::Out.Write('{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}')
        exit 0
    }
    if ($d -eq 'deny') {
        $msg = ConvertTo-AsciiJson 'ユーザーが Stream Deck の端末で拒否しました'
        [Console]::Out.Write('{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"' + $msg + '"}}}')
        exit 0
    }
    if (-not $d) { break }   # サーバーが再起動して承認待ちが消えた
}
# 時間切れ: 端末の表示を閉じて、PC の画面での確認に任せる
try { Invoke-RestMethod -Method Post -Uri "$base/cancel?id=$id" -Headers $hdr -TimeoutSec 3 | Out-Null } catch { }
exit 0
