# 自分専用の設定 (deck.json・プロファイル・アイコン・効果音など) を
# 非公開リポジトリにバックアップする。Git は WSL の中のものを使う。
#   使い方: powershell -ExecutionPolicy Bypass -File deck\backup-config.ps1
# 控えの Git フォルダは、このリポジトリの隣の HA-006_steamdeck-config.git
# (何を入れるかはその中の info/exclude で決めている)
param([string]$Distro = 'Ubuntu-24.04', [string]$Message = '')

function ConvertTo-WslPath([string]$p) {
    '/mnt/' + $p.Substring(0, 1).ToLower() + ($p.Substring(2) -replace '\\', '/')
}

$deck = $PSScriptRoot
$gitDir = Join-Path (Split-Path (Split-Path $deck)) 'HA-006_steamdeck-config.git'
if (-not (Test-Path $gitDir)) { Write-Host "控えの Git フォルダが見つかりません: $gitDir"; exit 1 }

$gd = '--git-dir=' + (ConvertTo-WslPath $gitDir)
$wd = ConvertTo-WslPath $deck
function Invoke-ConfigGit { & wsl.exe -d $Distro --cd $wd -- git $gd '--work-tree=.' @args }

Invoke-ConfigGit add -A
$changes = Invoke-ConfigGit status --porcelain
if ($LASTEXITCODE -ne 0) { Write-Host 'Git の実行に失敗しました'; exit 1 }
if (-not $changes) { Write-Host '変更はありません (バックアップ済み)'; exit 0 }
$changes | ForEach-Object { Write-Host $_ }

if (-not $Message) { $Message = 'バックアップ ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') }
Invoke-ConfigGit commit -q -m $Message
Invoke-ConfigGit push -q
if ($LASTEXITCODE -eq 0) { Write-Host "バックアップしました: $Message" } else { Write-Host 'push に失敗しました (ネット接続や gh のログインを確認)'; exit 1 }
