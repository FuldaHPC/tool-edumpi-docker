<#
Baut die EduMPI-GUI als Demo-Build unter Windows (MinGW) und packt den windeployqt-Ordner nach
gui\windows-x86_64.zip. Läuft lokal und im Release-Workflow gleich.
  powershell -File build\build-gui.ps1 -QtDir C:\Qt\6.12.0\mingw_64 -MinGwBin C:\Qt\Tools\mingw1510_64\bin -PgRoot C:\msys64\mingw64
  Optionen: -Repo URL  -Ref REF  -Src PFAD (lokaler Checkout statt Klon)  -Out DIR (Standard gui\)
Voraussetzungen: Qt 6 (mingw_64) mit Quick3D, der dazu passende MinGW (Qt\Tools\mingw*), Ninja
und CMake (Qt\Tools oder PATH), libpq aus MSYS2 (mingw-w64-x86_64-postgresql) unter -PgRoot.
Die libpq-DLLs werden wie in windows_deployment.bat der GUI mit eingepackt.
#>
param(
    [string]$Repo = 'https://github.com/Sithies/EduMPI_GUI',
    [string]$Ref = 'master',
    [string]$Src = '',
    [string]$QtDir = $(if ($env:QT_DIR) { $env:QT_DIR } else { $env:QT_ROOT_DIR }),
    [string]$MinGwBin = $env:MINGW_BIN,
    [string]$PgRoot = $(if ($env:PG_ROOT) { $env:PG_ROOT } else { 'C:\msys64\mingw64' }),
    [string]$Out = ''
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$OutDir = Join-Path $Root 'build\out'
if (-not $Out) { $Out = Join-Path $Root 'gui' }
function Fail($m) { Write-Host "Fehler: $m" -ForegroundColor Red; exit 1 }
function Info($m) { Write-Host "==> $m" -ForegroundColor Cyan }
# Nicht "$Args" nennen: automatische Variable in PowerShell, käme im Funktionskörper leer an
function Run { param([string]$Exe, [string[]]$ArgList) & $Exe @ArgList; if ($LASTEXITCODE -ne 0) { Fail "$Exe $($ArgList -join ' ') (Exit $LASTEXITCODE)" } }

if (-not $QtDir -or -not (Test-Path "$QtDir\lib\cmake\Qt6")) { Fail 'Qt nicht gefunden: -QtDir auf z. B. C:\Qt\6.12.0\mingw_64 setzen' }
if ($MinGwBin) { $env:PATH = "$MinGwBin;$env:PATH" }
if (-not (Get-Command gcc -ErrorAction SilentlyContinue)) { Fail 'gcc (MinGW) nicht im PATH: -MinGwBin setzen' }
$cmake = Get-Command cmake -ErrorAction SilentlyContinue
if (-not $cmake) { $c = Join-Path $QtDir '..\..\Tools\CMake_64\bin\cmake.exe'; if (Test-Path $c) { $cmake = $c } else { Fail 'cmake nicht gefunden' } } else { $cmake = $cmake.Source }
$ninja = Get-Command ninja -ErrorAction SilentlyContinue
if (-not $ninja) { $n = Join-Path $QtDir '..\..\Tools\Ninja\ninja.exe'; if (Test-Path $n) { $ninja = $n } else { Fail 'ninja nicht gefunden' } } else { $ninja = $ninja.Source }
if (-not (Test-Path "$PgRoot\bin\libpq.dll")) { Fail "libpq.dll nicht unter $PgRoot\bin (MSYS2: pacman -S mingw-w64-x86_64-postgresql)" }

New-Item -ItemType Directory -Force $OutDir, $Out | Out-Null
# --- Quelle ---------------------------------------------------------------------------------
if (-not $Src) {
    $Src = Join-Path $OutDir 'gui-src'
    Info "Hole $Repo @ $Ref nach $Src"
    if (Test-Path $Src) { Remove-Item -Recurse -Force $Src }
    New-Item -ItemType Directory -Force $Src | Out-Null
    Run git @('-C', $Src, 'init', '-q')
    Run git @('-C', $Src, 'remote', 'add', 'origin', $Repo)
    Run git @('-C', $Src, 'fetch', '-q', '--depth', '1', 'origin', $Ref)
    Run git @('-C', $Src, 'checkout', '-q', 'FETCH_HEAD')
}
$sha = (& git -C $Src rev-parse HEAD).Trim()
Set-Content -Path (Join-Path $OutDir 'gui.sha') -Value $sha -NoNewline
Info "GUI-Quelle: $Src ($sha)"

# --- Konfigurieren und bauen ------------------------------------------------------------------
$Build = Join-Path $OutDir 'gui-build-windows'
if (Test-Path $Build) { Remove-Item -Recurse -Force $Build }
Run $cmake @('-S', $Src, '-B', $Build, '-G', 'Ninja', "-DCMAKE_MAKE_PROGRAM=$ninja",
    '-DCMAKE_BUILD_TYPE=Release', "-DCMAKE_PREFIX_PATH=$QtDir", "-DQt6_DIR=$QtDir\lib\cmake\Qt6",
    "-DPostgreSQL_ROOT=$PgRoot", '-DEDUMPI_DEMO_MODE=ON')
Run $cmake @('--build', $Build, '-j', "$([Environment]::ProcessorCount)")

# --- Deployen und packen ----------------------------------------------------------------------
$exe = Get-ChildItem -Path $Build -Recurse -Filter 'appGUI_Cluster.exe' | Select-Object -First 1
if (-not $exe) { Fail 'appGUI_Cluster.exe wurde nicht gebaut' }
$deploy = Join-Path $Build 'EduMPI_GUI-demo'
New-Item -ItemType Directory -Force $deploy | Out-Null
Copy-Item $exe.FullName $deploy
Run "$QtDir\bin\windeployqt.exe" @('--qmldir', $Src, '--dir', $deploy, '--release', (Join-Path $deploy 'appGUI_Cluster.exe'))
# libpq und ihre Abhängigkeiten (Liste aus windows_deployment.bat der GUI)
foreach ($dll in 'libpq.dll', 'libssl-3-x64.dll', 'libcrypto-3-x64.dll', 'libintl-8.dll', 'libiconv-2.dll', 'zlib1.dll', 'libzstd.dll', 'liblz4.dll') {
    $p = Join-Path "$PgRoot\bin" $dll
    if (Test-Path $p) { Copy-Item $p $deploy } elseif ($dll -eq 'libpq.dll') { Fail "fehlt: $p" } else { Write-Host "Hinweis: $dll nicht gefunden, übersprungen" }
}
$archive = Join-Path $Out 'windows-x86_64.zip'
if (Test-Path $archive) { Remove-Item $archive }
Compress-Archive -Path $deploy -DestinationPath $archive
$mb = [int][Math]::Round((Get-Item $archive).Length / 1MB)
Info "Fertig: $archive ($mb MB), GUI-Commit $sha"
