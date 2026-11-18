<#
EduMPI-Demo beenden (Windows).
  stop.cmd            Container stoppen und entfernen; Daten (DB, Home, Slurm-Zustand) bleiben
  stop.cmd -Purge     zusätzlich Volumes, geladenes Node-Image und .run\ löschen
  stop.cmd -Yes       ohne Rückfrage (nur bei -Purge relevant)
#>
param(
    [switch]$Purge,
    [switch]$Yes,
    [ValidateSet('', 'docker', 'podman')][string]$Engine = $env:EDUMPI_ENGINE
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$Run = Join-Path $PSScriptRoot '.run'
function Fail($msg) { Write-Host "Fehler: $msg" -ForegroundColor Red; exit 1 }
function Read-KV($file) {
    $h = @{}
    foreach ($line in Get-Content $file) { if ($line -match '^([A-Z][A-Z0-9_]*)=(.*)$') { $h[$Matches[1]] = $Matches[2] } }
    return $h
}
$Cfg = Read-KV '.env.demo'
foreach ($k in $Cfg.Keys) { if (-not [Environment]::GetEnvironmentVariable($k)) { [Environment]::SetEnvironmentVariable($k, $Cfg[$k]) } }
$Lock = Read-KV 'demo.lock'
$env:NODE_IMAGE = if ($env:NODE_IMAGE_OVERRIDE) { $env:NODE_IMAGE_OVERRIDE } elseif ($Lock['NODE_IMAGE_TAG']) { $Lock['NODE_IMAGE_TAG'] } else { $env:NODE_IMAGE }
$ports = Join-Path $Run 'ports'
if (Test-Path $ports) { $p = Read-KV $ports; foreach ($k in $p.Keys) { [Environment]::SetEnvironmentVariable($k, $p[$k]) } }

function Try-Cmd { param([string[]]$Cmd) try { & $Cmd[0] $Cmd[1..($Cmd.Length-1)] *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false } }
if (-not $Engine) {
    if (Try-Cmd @('docker', 'info')) { $Engine = 'docker' }
    elseif (Get-Command podman -ErrorAction SilentlyContinue) { $Engine = 'podman' }
    else { Fail 'Weder Docker (laufend) noch Podman gefunden.' }
}
switch ($Engine) {
    'docker' { $Compose = if (Try-Cmd @('docker', 'compose', 'version')) { @('docker', 'compose') } else { @('docker-compose') } }
    'podman' { $Compose = if (Try-Cmd @('podman', 'compose', 'version')) { @('podman', 'compose') } else { @('podman-compose') } }
}
$files = @('-f', 'compose.yml'); if (Test-Path "$Run\nodes.yml") { $files += @('-f', "$Run\nodes.yml") }
function Compose { & $Compose[0] ($Compose[1..($Compose.Length-1)] + @('--env-file', '.env.demo') + $files + $args) }

if ($Purge) {
    Write-Host 'Entfernt wird:'
    Write-Host "  • Container der Demo (Projekt $($env:COMPOSE_PROJECT_NAME))"
    Write-Host '  • Volumes: Datenbank, /home/dev des Clusters, Slurm-Zustand'
    Write-Host "  • Image $($env:NODE_IMAGE) aus $Engine"
    Write-Host '  • Ordner .run\ (entpackte GUI, Laufzeitdaten)'
    Write-Host "Das TimescaleDB-Image bleibt ($Engine rmi $($env:TIMESCALE_IMAGE) zum Entfernen)."
    if (-not $Yes) { $a = Read-Host 'Wirklich alles entfernen? [j/N]'; if ($a -notmatch '^[jJyY]$') { Write-Host 'Abgebrochen.'; exit 0 } }
    Compose down -v --remove-orphans
    & $Engine rmi $env:NODE_IMAGE *> $null
    if (Test-Path $Run) { Remove-Item -Recurse -Force $Run }
    Write-Host 'Demo komplett entfernt.'
} else {
    Write-Host '==> Stoppe die Demo-Container (Daten bleiben erhalten)'
    Compose down --remove-orphans
    Write-Host 'Gestoppt. Neu starten: start.cmd   Alles entfernen: stop.cmd -Purge'
}
