# 再生中のメディア (Spotify・ブラウザ・メディアプレーヤー等) の曲名・アーティスト・ジャケットを読む
# server.ps1 が別スレッドで動かし、結果を $Shared.MediaJson / MediaArtId / MediaArt に置く
#   Windows の「メディアの操作」(音量を変えた時に出る曲名表示) と同じ情報 (GlobalSystemMediaTransportControls)
param($Shared)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Wait-WinRt($op, [Type]$t) {
    $task = $asTask.MakeGenericMethod($t).Invoke($null, @($op))
    if (-not $task.Wait(3000)) { throw 'timeout' }
    return $task.Result
}
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
$TMgr = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
$TProps = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]
$TStream = [Windows.Storage.Streams.IRandomAccessStreamWithContentType]
$null = [Windows.Storage.Streams.IInputStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$AsStreamForRead = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [Type[]]@([Windows.Storage.Streams.IInputStream]))

# ジャケット画像 → 最大 200px の JPEG (base64)
function Get-ArtBase64($ref) {
    $ws = Wait-WinRt ($ref.OpenReadAsync()) $TStream
    $src = $AsStreamForRead.Invoke($null, @($ws))   # PowerShell から直接は呼べないのでリフレクションで
    $ms = New-Object IO.MemoryStream
    $src.CopyTo($ms); $src.Dispose()
    $ms.Position = 0
    $img = [Drawing.Image]::FromStream($ms)
    try {
        $k = [Math]::Min(1.0, 200.0 / [Math]::Max($img.Width, $img.Height))
        $w = [Math]::Max(1, [int]($img.Width * $k)); $h = [Math]::Max(1, [int]($img.Height * $k))
        $bmp = New-Object Drawing.Bitmap $w, $h
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($img, 0, 0, $w, $h); $g.Dispose()
        $out = New-Object IO.MemoryStream
        $bmp.Save($out, [Drawing.Imaging.ImageFormat]::Jpeg); $bmp.Dispose()
        return [Convert]::ToBase64String($out.ToArray())
    } finally { $img.Dispose() }
}

# アプリの表示名 (AppUserModelId → 分かりやすい名前)
function Get-AppLabel([string]$id) {
    $n = $id -replace '\.exe$', ''
    if ($n -match '!') { $n = $n.Split('!')[0] }
    $n = ($n -split '[\\._]' | Where-Object { $_ -and $_ -notmatch '^[0-9a-z]{13}$' } | Select-Object -Last 1)
    $map = @{ chrome = 'Chrome'; msedge = 'Edge'; firefox = 'Firefox'; spotify = 'Spotify'; SpotifyMusic = 'Spotify'; ZuneMusic = 'メディア プレーヤー'; Music = 'Apple Music' }
    if ($map[$n]) { return $map[$n] }
    return $n
}

$mgr = $null
$lastKey = $null
$artSeq = 0
while ($true) {
    try {
        if (-not $mgr) { $mgr = Wait-WinRt ($TMgr::RequestAsync()) $TMgr }
        $s = $mgr.GetCurrentSession()
        if (-not $s) {
            $Shared.MediaJson = $null
        } else {
            $p = Wait-WinRt ($s.TryGetMediaPropertiesAsync()) $TProps
            $pb = $s.GetPlaybackInfo()
            $key = "$($s.SourceAppUserModelId)|$($p.Title)|$($p.Artist)"
            if ($key -ne $lastKey) {
                # 曲が変わった時だけジャケットを読み直す
                $lastKey = $key
                $art = $null
                if ($p.Thumbnail) { try { $art = Get-ArtBase64 $p.Thumbnail } catch { } }
                $artSeq++
                $Shared.MediaArt = $art
                $Shared.MediaArtId = if ($art) { "m$artSeq" } else { '' }
            }
            $Shared.MediaJson = ConvertTo-Json -Compress -InputObject ([ordered]@{
                    title   = [string]$p.Title
                    artist  = [string]$(if ($p.Artist) { $p.Artist } else { $p.AlbumArtist })
                    app     = Get-AppLabel ([string]$s.SourceAppUserModelId)
                    playing = ([string]$pb.PlaybackStatus -eq 'Playing')
                    art     = [string]$Shared.MediaArtId
                })
        }
    } catch {
        $mgr = $null   # 次回やり直す
        $Shared.MediaJson = $null
    }
    Start-Sleep -Milliseconds 1000
}
