# Build and install the Android deck app without Android Studio.
# Needs: JDK 17+, Android build-tools (aapt2/d8/zipalign/apksigner) and platform android.jar.
# Usage:  powershell -ExecutionPolicy Bypass -File build.ps1 -Install   (or double-click build.bat)
# The SDK lives in an ASCII-only folder because aapt2 can't open paths like "AI用".
param(
    [string]$Sdk = (Join-Path $env:LOCALAPPDATA 'HA006Deck\android-sdk'),
    [string]$BuildTools = (Join-Path $Sdk 'android-14'),
    [string]$AndroidJar = (Join-Path $Sdk 'android-6.0\android.jar'),
    [string]$Jdk = 'C:\Program Files\Java\jdk-17',
    [switch]$Install
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path (Join-Path $BuildTools 'aapt2.exe')) -or -not (Test-Path $AndroidJar)) {
    throw "Android SDK not found in $Sdk . Download build-tools_r34-windows.zip and platform-23_r03.zip from dl.google.com/android/repository and extract them there (android-14\ and android-6.0\)."
}
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$SrcApp = Join-Path $Here 'app'
# aapt2 can't open non-ASCII paths (e.g. "AI用"), so build in an ASCII temp folder
$Work = Join-Path $env:TEMP 'streamdeck-build'
$App = Join-Path $Work 'app'
$B = Join-Path $Work 'build'
$env:JAVA_HOME = $Jdk
$env:Path = "$Jdk\bin;$env:Path"

function Check([string]$what) { if ($LASTEXITCODE -ne 0) { throw "$what failed ($LASTEXITCODE)" } }

if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
New-Item -ItemType Directory -Force "$B\classes" | Out-Null
Copy-Item $SrcApp $App -Recurse

# launcher icon (generated once)
$icon = Join-Path $App 'res\mipmap\ic_launcher.png'
if (-not (Test-Path $icon)) {
    New-Item -ItemType Directory -Force (Split-Path $icon) | Out-Null
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object Drawing.Bitmap 144, 144
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([Drawing.Color]::Transparent)
    $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 17, 19, 26))), 8, 8, 128, 128)
    $cols = @('#2563eb', '#059669', '#b91c1c', '#7c3aed', '#ca8a04', '#0e7490')
    for ($i = 0; $i -lt 6; $i++) {
        $x = 18 + ($i % 3) * 38; $y = 36 + [math]::Floor($i / 3) * 38
        $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($cols[$i]))), $x, $y, 32, 32)
    }
    $g.Dispose(); $bmp.Save($icon, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

& "$BuildTools\aapt2.exe" compile --dir "$App\res" -o "$B\res.zip"; Check 'aapt2 compile'
& "$BuildTools\aapt2.exe" link -o "$B\base.apk" -I $AndroidJar --manifest "$App\AndroidManifest.xml" "$B\res.zip"; Check 'aapt2 link'

$src = (Get-ChildItem "$App\src" -Recurse -Filter *.java).FullName
& "$Jdk\bin\javac.exe" -source 8 -target 8 -bootclasspath $AndroidJar -encoding UTF-8 -nowarn -Xlint:-options -d "$B\classes" $src; Check 'javac'

$cls = (Get-ChildItem "$B\classes" -Recurse -Filter *.class).FullName
& "$BuildTools\d8.bat" --lib $AndroidJar --min-api 23 --release --output $B $cls; Check 'd8'

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::Open("$B\base.apk", 'Update')
[void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, "$B\classes.dex", 'classes.dex')
$zip.Dispose()

& "$BuildTools\zipalign.exe" -f 4 "$B\base.apk" "$B\aligned.apk"; Check 'zipalign'

$ks = Join-Path $SrcApp 'debug.keystore'   # keep the signing key with the project so updates install over the old app
if (-not (Test-Path $ks)) {
    & "$Jdk\bin\keytool.exe" -genkeypair -keystore $ks -storepass android -keypass android -alias deck `
        -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=Stream Deck Debug'; Check 'keytool'
}
& "$BuildTools\apksigner.bat" sign --ks $ks --ks-pass pass:android --out "$Here\StreamDeck.apk" "$B\aligned.apk"; Check 'apksigner'
Write-Host "Built: $Here\StreamDeck.apk"

if ($Install) {
    $adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
    if (-not $adb) { $adb = 'C:\Program Files\e2eSoft\iVCam\adb\adb.exe' }
    # adb prints "daemon not running; starting now" on stderr; that is not a failure
    $ErrorActionPreference = 'Continue'
    & $adb start-server 2>$null | Out-Null
    & $adb install -r "$Here\StreamDeck.apk" 2>&1 | ForEach-Object { "$_" }; Check 'adb install'
    $ErrorActionPreference = 'Stop'
}
