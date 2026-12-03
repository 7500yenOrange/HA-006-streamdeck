# クリップボード履歴: PC でコピーした文字を覚えておく (新しい順に最大 20 件、メモリだけでファイルには残さない)
# server.ps1 が別スレッド (STA) で動かし、$Shared.Clips を更新する
#   パスワード管理ソフトなどが「履歴に残さない」印を付けたものは記録しない
param($Shared)

Add-Type -AssemblyName System.Windows.Forms
$Max = 20
$last = [DeckSys]::ClipSeq()   # 起動前のコピーは拾わない

# 「履歴に残さない」印 (Windows のクリップボード履歴と同じ決まり)
function Test-ClipExcluded($d) {
    if ($d.GetDataPresent('ExcludeClipboardContentFromMonitorProcessing') -or $d.GetDataPresent('Clipboard Viewer Ignore')) { return $true }
    foreach ($fmt in 'CanIncludeInClipboardHistory', 'CanUploadToCloudClipboard') {
        if (-not $d.GetDataPresent($fmt)) { continue }
        try {
            $s = $d.GetData($fmt)
            if ($s -is [IO.Stream]) { $b = New-Object byte[] 4; [void]$s.Read($b, 0, 4); if ([BitConverter]::ToInt32($b, 0) -eq 0) { return $true } }
        } catch { }
    }
    return $false
}

while ($true) {
    try {
        $seq = [DeckSys]::ClipSeq()
        if ($seq -ne $last) {
            $last = $seq
            Start-Sleep -Milliseconds 80   # コピー元が書き終わるのを待つ
            $d = [Windows.Forms.Clipboard]::GetDataObject()
            if ($d -and $d.GetDataPresent([Windows.Forms.DataFormats]::UnicodeText) -and -not (Test-ClipExcluded $d)) {
                $t = [string]$d.GetData([Windows.Forms.DataFormats]::UnicodeText)
                if ($t.Trim() -and $t.Length -le 100000) {
                    if ($t -ceq $Shared.ClipIgnore) {
                        $Shared.ClipIgnore = $null   # 履歴から貼り付けたもの: 順番はそのまま
                    } else {
                        $list = $Shared.Clips
                        [System.Threading.Monitor]::Enter($list.SyncRoot)
                        try {
                            for ($k = $list.Count - 1; $k -ge 0; $k--) { if ([string]$list[$k] -ceq $t) { $list.RemoveAt($k) } }
                            $list.Insert(0, $t)
                            while ($list.Count -gt $Max) { $list.RemoveAt($list.Count - 1) }
                        } finally { [System.Threading.Monitor]::Exit($list.SyncRoot) }
                    }
                }
            }
        }
    } catch { }
    Start-Sleep -Milliseconds 400
}
