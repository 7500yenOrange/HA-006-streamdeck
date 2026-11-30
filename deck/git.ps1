# 変更履歴の保存 / 一覧 (Windows には Git を入れず、WSL の Ubuntu の Git を使う)
#   -Save [-Message メモ] : 今の状態を保存 (commit)
#   -Log                  : 保存した履歴を一覧表示
param([switch]$Save, [switch]$Log, [string]$Message)

[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Distro = 'Ubuntu-24.04'
function Invoke-Git { wsl.exe -d $Distro --cd $Root -- git @args }

if ($Log) {
    Invoke-Git log -30 --date=format:%Y-%m-%d_%H:%M '--format=%h  %ad  %s'
    return
}

# 既定: 保存
Invoke-Git add -A
$changes = Invoke-Git status --porcelain
if (-not $changes) { Write-Host '前回の保存から変更はありません'; return }
Write-Host '保存する変更:'
Invoke-Git status --short
if (-not $Message) { $Message = Read-Host '変更内容のメモ (空欄なら日時だけ)' }
if (-not $Message) { $Message = '保存 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') }
# 日本語のメモを確実に渡すため、ファイル経由で commit する
$msgFile = Join-Path $Root '.git\DECK_COMMIT_MSG'
[IO.File]::WriteAllText($msgFile, $Message, (New-Object Text.UTF8Encoding $false))
Invoke-Git commit -q -F .git/DECK_COMMIT_MSG
Remove-Item $msgFile -ErrorAction SilentlyContinue
Write-Host '保存しました:'
Invoke-Git log -1 '--format=%h  %s'
