<#
EduMPI-Demo starten (Windows): Node-Image in Docker/Podman laden, Datenbank und simulierten
Slurm-Cluster per Compose hochfahren, GUI entpacken und im Demo-Modus starten.
Alles bleibt in diesem Ordner (.run\), nur das Image landet in der Engine. Beenden: stop.cmd

  start.cmd                 Plan anzeigen, nachfragen, starten   (oder: powershell -File start.ps1)
  start.cmd -Yes            ohne Rückfrage
  start.cmd -Nodes 2        Anzahl Rechenknoten (sonst automatisch nach CPU/RAM der Engine)
  start.cmd -NoGui          nur Datenbank und Cluster
  start.cmd -Engine podman  docker oder podman erzwingen
#>
param(
    [switch]$Yes,
    [int]$Nodes = 0,
    [switch]$NoGui,
    [ValidateSet('', 'docker', 'podman')][string]$Engine = $env:EDUMPI_ENGINE
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$Root = $PSScriptRoot
$Run = Join-Path $Root '.run'

function Fail($msg) { Write-Host "Fehler: $msg" -ForegroundColor Red; exit 1 }
function Info($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

# --- Konfiguration: demo.lock (Stand) und .env.demo (Werte); gesetzte Variablen haben Vorrang --
function Read-KV($file) {
    $h = @{}
    foreach ($line in Get-Content $file) {
        if ($line -match '^([A-Z][A-Z0-9_]*)=(.*)$') { $h[$Matches[1]] = $Matches[2] }
    }
    return $h
}
$Lock = Read-KV 'demo.lock'
$Cfg = Read-KV '.env.demo'
foreach ($k in $Cfg.Keys) {
    if (-not [Environment]::GetEnvironmentVariable($k)) { [Environment]::SetEnvironmentVariable($k, $Cfg[$k]) }
}
if (-not $env:NODE_IMAGE_OVERRIDE) {
    if ($Lock['NODE_IMAGE_TAG']) { $env:NODE_IMAGE = $Lock['NODE_IMAGE_TAG'] }
} else { $env:NODE_IMAGE = $env:NODE_IMAGE_OVERRIDE }
if ($Lock['TIMESCALE_IMAGE']) { $env:TIMESCALE_IMAGE = $Lock['TIMESCALE_IMAGE'] }

# --- Architektur -----------------------------------------------------------------------------
switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { $Arch = 'amd64' }
    'ARM64' { $Arch = 'arm64' }
    default { Fail "Nicht unterstützte Architektur: $($env:PROCESSOR_ARCHITECTURE)" }
}

# --- Container-Engine und Compose -----------------------------------------------------------
function Try-Cmd { param([string[]]$Cmd) try { & $Cmd[0] $Cmd[1..($Cmd.Length-1)] *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false } }
if (-not $Engine) {
    if (Try-Cmd @('docker', 'info')) { $Engine = 'docker' }
    elseif (Get-Command podman -ErrorAction SilentlyContinue) { $Engine = 'podman' }
    elseif (Get-Command docker -ErrorAction SilentlyContinue) { Fail 'Docker ist installiert, aber läuft nicht. Docker Desktop starten.' }
    else { Fail 'Weder Docker noch Podman gefunden. Docker Desktop (https://docs.docker.com/desktop/) oder Podman Desktop (https://podman.io/) installieren.' }
}
switch ($Engine) {
    'docker' {
        if (-not (Try-Cmd @('docker', 'info'))) { Fail 'Docker läuft nicht. Docker Desktop starten.' }
        if (Try-Cmd @('docker', 'compose', 'version')) { $Compose = @('docker', 'compose') }
        elseif (Get-Command docker-compose -ErrorAction SilentlyContinue) { $Compose = @('docker-compose') }
        else { Fail 'Docker ohne Compose-Plugin.' }
        $res = (& docker info --format '{{.NCPU}} {{.MemTotal}}') -split ' '
    }
    'podman' {
        if (-not (Try-Cmd @('podman', 'info'))) { Fail 'Podman antwortet nicht. Zuerst "podman machine start".' }
        if (Try-Cmd @('podman', 'compose', 'version')) { $Compose = @('podman', 'compose') }
        elseif (Get-Command podman-compose -ErrorAction SilentlyContinue) { $Compose = @('podman-compose') }
        else { Fail 'Podman ohne Compose. podman-compose installieren.' }
        $res = (& podman info --format '{{.Host.CPUs}} {{.Host.MemTotal}}') -split ' '
    }
}
function Compose { & $Compose[0] ($Compose[1..($Compose.Length-1)] + @('--env-file', '.env.demo', '-f', 'compose.yml', '-f', "$Run\nodes.yml") + $args) }

# --- Größe des Clusters -----------------------------------------------------------------------
[int64]$NCpu = 4; [int64]$MemBytes = 8GB
if ($res.Length -ge 2 -and $res[0] -match '^\d+$') { $NCpu = [int64]$res[0] }
if ($res.Length -ge 2 -and $res[1] -match '^\d+$') { $MemBytes = [int64]$res[1] }
$MemMB = [int64]($MemBytes / 1MB * 0.8)
if ($Nodes -gt 0) { $N = $Nodes }
else {
    $N = [Math]::Max(1, [Math]::Min(4, [int][Math]::Floor($NCpu / 2)))
    while ($N -gt 1 -and ($MemMB / $N) -lt 1000) { $N-- }
}
$c = [int][Math]::Floor($NCpu / $N); $c -= $c % 2; if ($c -lt 2) { $c = 2 }
$m = [int][Math]::Floor($MemMB / $N); if ($m -lt 1000) { $m = 1000 }
$env:EDUMPI_NODES = "$N"; $env:EDUMPI_NODE_CPUS = "$c"; $env:EDUMPI_NODE_MEM = "$m"
$MaxRanks = [int]($N * $c / 2)

# --- Zeitzone des Rechners (IANA-Name, den der Cluster versteht) ------------------------------
if ($env:EDUMPI_TZ -eq 'UTC') {
    try {
        $tz = [System.TimeZoneInfo]::Local.Id
        if ([System.TimeZoneInfo]::TryConvertWindowsIdToIanaId) { }
        $iana = $null
        if ([System.TimeZoneInfo].GetMethod('TryConvertWindowsIdToIanaId', [type[]]@([string], [string].MakeByRefType()))) {
            [System.TimeZoneInfo]::TryConvertWindowsIdToIanaId($tz, [ref]$iana) | Out-Null
        }
        if ($iana) { $env:EDUMPI_TZ = $iana }
    } catch { }
}

# --- Ports: bei Kollision einen freien wählen ------------------------------------------------
function Port-Free([int]$p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $p); $c.Close(); return $false } catch { return $true }
}
function Pick-Port([int]$p) { while (-not (Port-Free $p)) { $p++ }; return $p }
$prevPorts = Join-Path $Run 'ports'
$running = $false
if (Test-Path $prevPorts) { try { $running = ((Compose ps -q 2>$null) | Measure-Object).Count -gt 0 } catch { } }
if ($running) {
    $prev = Read-KV $prevPorts
    if ($prev['EDUMPI_DB_PORT']) { $env:EDUMPI_DB_PORT = $prev['EDUMPI_DB_PORT'] }
    if ($prev['EDUMPI_SSH_PORT']) { $env:EDUMPI_SSH_PORT = $prev['EDUMPI_SSH_PORT'] }
} else {
    $dbWanted = [int]$env:EDUMPI_DB_PORT; $sshWanted = [int]$env:EDUMPI_SSH_PORT
    $env:EDUMPI_DB_PORT = "$(Pick-Port $dbWanted)"; $env:EDUMPI_SSH_PORT = "$(Pick-Port $sshWanted)"
    if ([int]$env:EDUMPI_DB_PORT -ne $dbWanted) { Write-Host "Hinweis: Port $dbWanted ist belegt, Datenbank nimmt $($env:EDUMPI_DB_PORT)" }
    if ([int]$env:EDUMPI_SSH_PORT -ne $sshWanted) { Write-Host "Hinweis: Port $sshWanted ist belegt, SSH nimmt $($env:EDUMPI_SSH_PORT)" }
}

# --- Artefakte dieser Plattform -------------------------------------------------------------
$imgKey = "IMAGE_$($Arch.ToUpper())"
$ImageFile = $Lock[$imgKey]; $ImageSha = $Lock["${imgKey}_SHA256"]
$guiKey = if ($Arch -eq 'amd64') { 'GUI_WINDOWS_X86_64' } else { $null }
$GuiFile = if ($guiKey) { $Lock[$guiKey] } else { $null }
$GuiSha = if ($guiKey) { $Lock["${guiKey}_SHA256"] } else { $null }
$WantGui = -not $NoGui

$HaveImage = Try-Cmd @($Engine, 'image', 'inspect', $env:NODE_IMAGE)
if (-not $HaveImage -and -not ($ImageFile -and (Test-Path $ImageFile))) {
    Fail "Kein Node-Image für $Arch: weder '$($env:NODE_IMAGE)' in $Engine noch Datei '$ImageFile'."
}
if ($WantGui) {
    if (-not $GuiFile) { Write-Host "Hinweis: Für Windows/$Arch gibt es keine vorgebaute GUI, es startet nur das Backend."; $WantGui = $false }
    elseif (-not (Test-Path $GuiFile)) { Write-Host "Hinweis: GUI-Archiv $GuiFile fehlt (noch nicht gebaut), es startet nur das Backend."; $WantGui = $false }
}
$GitBash = 'C:\Program Files\Git\bin\bash.exe'
if ($WantGui -and -not (Test-Path $GitBash)) {
    Write-Host "Hinweis: Git für Windows fehlt ($GitBash). Die GUI braucht dessen bash und ssh, um Jobs zu starten: https://git-scm.com/download/win" -ForegroundColor Yellow
}
function SizeMB($f) { [int][Math]::Round((Get-Item $f).Length / 1MB) }

# --- Plan anzeigen und bestätigen -----------------------------------------------------------
Write-Host ''
Write-Host "EduMPI-Demo `"$($Lock['DEMO_NAME'])`" wird gestartet (windows/$Arch, $Engine):"
if ($HaveImage) { Write-Host "  • Image      $($env:NODE_IMAGE) ist schon in $Engine geladen" }
else { Write-Host "  • lädt Image  $ImageFile ($(SizeMB $ImageFile) MB) in $Engine" }
Write-Host "  • zieht       $($env:TIMESCALE_IMAGE) von Docker Hub (falls nicht vorhanden)"
Write-Host "  • startet     1× Datenbank (127.0.0.1:$($env:EDUMPI_DB_PORT)), 1× Login/SSH (127.0.0.1:$($env:EDUMPI_SSH_PORT)),"
Write-Host "                ${N}× Node à $c CPUs/$m MB  → bis $MaxRanks MPI-Ranks"
if ($WantGui) { Write-Host "  • entpackt    $GuiFile nach .run\gui und startet die GUI im Demo-Modus" }
Write-Host 'Alles bleibt in diesem Ordner. Beenden mit stop.cmd, komplett entfernen mit stop.cmd -Purge'
if (-not $Yes) {
    $a = Read-Host 'Fortfahren? [j/N]'
    if ($a -notmatch '^[jJyY]$') { Write-Host 'Abgebrochen.'; exit 0 }
}
Write-Host ''

# --- Prüfsummen -----------------------------------------------------------------------------
function Check-Sha($file, $want) {
    if (-not $want) { Write-Host "Hinweis: keine Prüfsumme für $file in demo.lock (lokaler Build?)"; return }
    $got = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLower()
    if ($got -ne $want.ToLower()) { Fail "Prüfsumme von $file stimmt nicht mit demo.lock überein (Datei beschädigt oder verändert)." }
    Info "Prüfsumme ok: $file"
}
if (-not $HaveImage) { Check-Sha $ImageFile $ImageSha }
if ($WantGui) { Check-Sha $GuiFile $GuiSha }

# --- Image laden ----------------------------------------------------------------------------
if (-not $HaveImage) {
    Info "Lade $ImageFile in $Engine"
    & $Engine load -i $ImageFile
    if ($LASTEXITCODE -ne 0) { Fail 'Image konnte nicht geladen werden.' }
    if (-not (Try-Cmd @($Engine, 'image', 'inspect', $env:NODE_IMAGE))) { Fail "Nach dem Laden fehlt der Tag $($env:NODE_IMAGE). Passt demo.lock (NODE_IMAGE_TAG) zur Datei?" }
}

# --- Compose-Datei für die Nodes und Laufzeitdaten --------------------------------------------
New-Item -ItemType Directory -Force $Run | Out-Null
$yml = @("# Erzeugt von start.ps1: $N Rechenknoten. Nicht von Hand ändern.", 'services:')
for ($i = 1; $i -le $N; $i++) {
    $yml += @"
  node${i}:
    image: `${NODE_IMAGE:-edumpi-demo-node:local}
    hostname: node$i
    user: "0:0"
    shm_size: 1gb
    environment:
      EDUMPI_ROLE: node
      EDUMPI_NODES: `${EDUMPI_NODES:-4}
      EDUMPI_NODE_CPUS: `${EDUMPI_NODE_CPUS:-2}
      EDUMPI_NODE_MEM: `${EDUMPI_NODE_MEM:-1000}
      EDUMPI_DB_PORT: `${EDUMPI_DB_PORT:-5432}
      TZ: `${EDUMPI_TZ:-UTC}
    volumes:
      - demo-home:/home/dev
    depends_on: [login]
"@
}
[IO.File]::WriteAllLines("$Run\nodes.yml", $yml, (New-Object System.Text.UTF8Encoding $false))
[IO.File]::WriteAllLines($prevPorts, @("EDUMPI_DB_PORT=$($env:EDUMPI_DB_PORT)", "EDUMPI_SSH_PORT=$($env:EDUMPI_SSH_PORT)", "EDUMPI_NODES=$N"), (New-Object System.Text.UTF8Encoding $false))

# --- Cluster starten ------------------------------------------------------------------------
Info "Starte Datenbank und Cluster ($Engine compose up)"
Compose up -d --remove-orphans
if ($LASTEXITCODE -ne 0) { Fail 'compose up ist fehlgeschlagen (Ausgabe oben).' }

Info 'Warte auf die Datenbank'
$ok = $false
for ($t = 0; $t -lt 60; $t++) {
    Compose exec -T db pg_isready -U $env:POSTGRES_USER -d $env:POSTGRES_DB *> $null
    if ($LASTEXITCODE -eq 0) { $ok = $true; break }
    Start-Sleep 1
}
if (-not $ok) { Fail "Datenbank wird nicht bereit. Logs: $Engine compose -f compose.yml -f .run\nodes.yml logs db" }

Info "Warte auf $N Slurm-Nodes"
$ok = $false; $idle = 0
for ($t = 0; $t -lt 90; $t++) {
    $out = Compose exec -T login sinfo -h -N -o '%T' 2>$null
    $idle = @($out | Where-Object { $_ -match '^idle' }).Count
    if ($idle -ge $N) { $ok = $true; break }
    Start-Sleep 1
}
if (-not $ok) { Fail "Nur $idle von $N Nodes sind nach 90 s bereit. Logs: $Engine compose -f compose.yml -f .run\nodes.yml logs" }
Info "Cluster bereit: $N Nodes idle, bis $MaxRanks Ranks"

# --- Verbindungsdaten für die GUI ----------------------------------------------------------
# Privater Key nur für den aktuellen Nutzer lesbar, sonst lehnt ssh ihn ab
$sshDir = Join-Path $Run 'ssh'
New-Item -ItemType Directory -Force $sshDir | Out-Null
$key = Join-Path $sshDir 'demo_key'
Copy-Item 'ssh\demo_key' $key -Force
& icacls $key /inheritance:r /grant:r "$($env:USERNAME):R" *> $null
$hostKey = ((Get-Content 'ssh\host_key.pub') -split ' ')[0..1] -join ' '
$knownHosts = Join-Path $sshDir 'known_hosts'
[IO.File]::WriteAllLines($knownHosts, @("[127.0.0.1]:$($env:EDUMPI_SSH_PORT) $hostKey"), (New-Object System.Text.UTF8Encoding $false))
$slash = { param($p) $p -replace '\\', '/' }
$demoEnv = Join-Path $Run 'demo.env'
[IO.File]::WriteAllLines($demoEnv, @(
    '# Erzeugt von start.ps1; die GUI liest diese Datei im Demo-Modus (EDUMPI_DEMO_ENV)',
    "EDUMPI_DEMO_NAME=$($Lock['DEMO_NAME'])",
    'EDUMPI_DEMO_DB_HOST=127.0.0.1',
    "EDUMPI_DEMO_DB_PORT=$($env:EDUMPI_DB_PORT)",
    "EDUMPI_DEMO_DB_NAME=$($env:POSTGRES_DB)",
    "EDUMPI_DEMO_DB_USER=$($env:POSTGRES_USER)",
    "EDUMPI_DEMO_DB_PW=$($env:POSTGRES_PASSWORD)",
    'EDUMPI_DEMO_CLUSTER_HOST=127.0.0.1',
    "EDUMPI_DEMO_CLUSTER_USER=$($env:EDUMPI_CLUSTER_USER)",
    "EDUMPI_DEMO_EDUMPI_PATH=$($env:EDUMPI_PATH)",
    "EDUMPI_DEMO_SSH_PORT=$($env:EDUMPI_SSH_PORT)",
    "EDUMPI_DEMO_SSH_KEY=$(& $slash $key)",
    "EDUMPI_DEMO_SSH_KNOWN_HOSTS=$(& $slash $knownHosts)",
    "EDUMPI_DEMO_MAX_RANKS=$MaxRanks"
), (New-Object System.Text.UTF8Encoding $false))

# --- GUI entpacken und starten --------------------------------------------------------------
if ($WantGui) {
    $guiDir = Join-Path $Run 'gui'; $stamp = Join-Path $guiDir '.from'
    $want = "${GuiSha}:$GuiFile"
    if (-not (Test-Path $stamp) -or (Get-Content $stamp -Raw).Trim() -ne $want) {
        Info "Entpacke $GuiFile nach .run\gui"
        if (Test-Path $guiDir) { Remove-Item -Recurse -Force $guiDir }
        Expand-Archive -Path $GuiFile -DestinationPath $guiDir -Force
        Set-Content -Path $stamp -Value $want -NoNewline
    }
    $exe = Get-ChildItem -Path $guiDir -Recurse -Filter 'appGUI_Cluster.exe' | Select-Object -First 1
    if (-not $exe) { Fail "Keine appGUI_Cluster.exe in $GuiFile gefunden" }
    Info "Starte GUI: $($exe.FullName)"
    $env:EDUMPI_DEMO_ENV = $demoEnv
    Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName
}

Write-Host ''
Write-Host "Fertig. Demo `"$($Lock['DEMO_NAME'])`" läuft:"
Write-Host "  Datenbank   127.0.0.1:$($env:EDUMPI_DB_PORT)   ($($env:POSTGRES_USER)/$($env:POSTGRES_PASSWORD), DB $($env:POSTGRES_DB))"
Write-Host "  Cluster     ssh -p $($env:EDUMPI_SSH_PORT) -i .run\ssh\demo_key $($env:EDUMPI_CLUSTER_USER)@127.0.0.1   (sinfo, squeue)"
Write-Host '  Beispiele   examples\        (edumpi_test.c zeigt alle Kommunikationsmuster)'
Write-Host '  Beenden     stop.cmd        Alles entfernen: stop.cmd -Purge'
