#!/usr/bin/env bash
# EduMPI-Demo starten (Linux und macOS): Node-Image in die Container-Engine laden, Datenbank
# und simulierten Slurm-Cluster per Compose hochfahren, GUI entpacken und im Demo-Modus starten.
# Alles bleibt in diesem Ordner (.run/), nur das Image landet in der Engine. Beenden: ./stop.sh
#
#   ./start.sh                 Plan anzeigen, nachfragen, starten
#   ./start.sh -y              ohne Rückfrage
#   ./start.sh --nodes 2       Anzahl Rechenknoten (sonst automatisch nach CPU/RAM der Engine)
#   ./start.sh --no-gui        nur Datenbank und Cluster
#   ./start.sh --engine podman docker oder podman erzwingen
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
RUN="$ROOT/.run"
YES=0; WANT_GUI=1; NODES_ARG=""; ENGINE="${EDUMPI_ENGINE:-}"

while (( $# )); do
    case "$1" in
        -y|--yes) YES=1; shift ;;
        --nodes) NODES_ARG="$2"; shift 2 ;;
        --no-gui) WANT_GUI=0; shift ;;
        --engine) ENGINE="$2"; shift 2 ;;
        -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
        *) echo "Unbekannte Option: $1 (Hilfe: ./start.sh -h)" >&2; exit 2 ;;
    esac
done

die()  { echo "Fehler: $*" >&2; exit 1; }
info() { echo "==> $*"; }

# --- Konfiguration: demo.lock (Stand) und .env.demo (Werte); gesetzte Variablen haben Vorrang --
read_kv() {  # Datei Präfix  -> Variablen Präfix_KEY
    local k v
    while IFS='=' read -r k v; do
        [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
        printf -v "$2$k" '%s' "$v"
    done < "$1"
}
read_kv demo.lock LOCK_
while IFS='=' read -r k v; do
    [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
    [[ -n "${!k:-}" ]] || export "$k=$v"
done < .env.demo
export NODE_IMAGE="${NODE_IMAGE_OVERRIDE:-${LOCK_NODE_IMAGE_TAG:-$NODE_IMAGE}}"
export TIMESCALE_IMAGE="${LOCK_TIMESCALE_IMAGE:-$TIMESCALE_IMAGE}"

# --- Betriebssystem und Architektur ---------------------------------------------------------
case "$(uname -s)" in
    Linux)  OS=linux ;;
    Darwin) OS=macos ;;
    *) die "Nicht unterstützt: $(uname -s). Unter Windows bitte start.cmd verwenden." ;;
esac
case "$(uname -m)" in
    x86_64|amd64) ARCH=amd64 ;;
    arm64|aarch64) ARCH=arm64 ;;
    *) die "Nicht unterstützte Architektur: $(uname -m)" ;;
esac

# --- Container-Engine und Compose -----------------------------------------------------------
if [[ -z "$ENGINE" ]]; then
    if docker info >/dev/null 2>&1; then ENGINE=docker
    elif command -v podman >/dev/null 2>&1; then ENGINE=podman
    elif command -v docker >/dev/null 2>&1; then
        die "Docker ist installiert, aber der Daemon läuft nicht. Docker Desktop starten bzw. 'systemctl start docker'."
    else
        die "Weder Docker noch Podman gefunden. Eines von beiden installieren: https://docs.docker.com/get-docker/ oder https://podman.io/"
    fi
fi
case "$ENGINE" in
    docker)
        docker info >/dev/null 2>&1 || die "Docker-Daemon läuft nicht (Docker Desktop starten bzw. 'systemctl start docker')."
        if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose)
        elif command -v docker-compose >/dev/null 2>&1; then COMPOSE=(docker-compose)
        else die "Docker ohne Compose-Plugin. 'docker compose' nachinstallieren (docker-compose-plugin)."; fi
        read -r NCPU MEM_BYTES < <(docker info --format '{{.NCPU}} {{.MemTotal}}') ;;
    podman)
        podman info >/dev/null 2>&1 || die "Podman antwortet nicht. Auf macOS zuerst 'podman machine start'."
        if podman compose version >/dev/null 2>&1; then COMPOSE=(podman compose)
        elif command -v podman-compose >/dev/null 2>&1; then COMPOSE=(podman-compose)
        else die "Podman ohne Compose. 'podman-compose' installieren (pip install podman-compose oder Paketmanager)."; fi
        read -r NCPU MEM_BYTES < <(podman info --format '{{.Host.CPUs}} {{.Host.MemTotal}}') ;;
    *) die "Unbekannte Engine: $ENGINE (docker oder podman)" ;;
esac
compose() { "${COMPOSE[@]}" --env-file .env.demo -f compose.yml -f "$RUN/nodes.yml" "$@"; }

# --- Größe des Clusters: Nodes × CPUs aus den Ressourcen der Engine -------------------------
# Die GUI fordert 2 CPUs pro Rank an; 1 GB RAM je Node ist das Minimum.
[[ "${NCPU:-}" =~ ^[0-9]+$ ]] || NCPU=4
[[ "${MEM_BYTES:-}" =~ ^[0-9]+$ ]] || MEM_BYTES=$((8 * 1024 * 1024 * 1024))
MEM_MB=$(( MEM_BYTES / 1024 / 1024 * 8 / 10 ))      # 80 % für den Cluster
if [[ -n "$NODES_ARG" ]]; then
    [[ "$NODES_ARG" =~ ^[1-9][0-9]?$ ]] || die "--nodes erwartet eine Zahl von 1 bis 99"
    NODES="$NODES_ARG"
else
    NODES=$(( NCPU / 2 )); (( NODES > 4 )) && NODES=4; (( NODES < 1 )) && NODES=1
    while (( NODES > 1 && MEM_MB / NODES < 1000 )); do NODES=$(( NODES - 1 )); done
fi
c=$(( NCPU / NODES )); c=$(( c - c % 2 )); (( c < 2 )) && c=2
m=$(( MEM_MB / NODES )); (( m < 1000 )) && m=1000
export EDUMPI_NODES="$NODES" EDUMPI_NODE_CPUS="${EDUMPI_NODE_CPUS_OVERRIDE:-$c}" EDUMPI_NODE_MEM="$m"
MAX_RANKS=$(( NODES * EDUMPI_NODE_CPUS / 2 ))

# --- Zeitzone des Rechners an den Cluster (die GUI vergleicht Job-Endzeiten mit Ortszeit) ---
if [[ "$EDUMPI_TZ" == UTC ]]; then
    tz="${TZ:-$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##')}"
    export EDUMPI_TZ="${tz:-UTC}"
fi

# --- Ports: bei Kollision einen freien wählen ------------------------------------------------
port_free() { ! (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
pick_port() {  # Wunschport -> freier Port (Wunsch, sonst der nächste freie)
    local p="$1"
    while ! port_free "$p"; do p=$(( p + 1 )); done
    echo "$p"
}
# Laufende Demo-Container belegen ihre Ports selbst; dann die bisherigen Ports weiterverwenden
if [[ -f "$RUN/ports" ]] && compose ps -q 2>/dev/null | grep -q .; then
    read_kv "$RUN/ports" PREV_
    export EDUMPI_DB_PORT="${PREV_EDUMPI_DB_PORT:-$EDUMPI_DB_PORT}" EDUMPI_SSH_PORT="${PREV_EDUMPI_SSH_PORT:-$EDUMPI_SSH_PORT}"
else
    db_wanted="$EDUMPI_DB_PORT"; ssh_wanted="$EDUMPI_SSH_PORT"
    export EDUMPI_DB_PORT="$(pick_port "$EDUMPI_DB_PORT")"
    export EDUMPI_SSH_PORT="$(pick_port "$EDUMPI_SSH_PORT")"
    [[ "$EDUMPI_DB_PORT" == "$db_wanted" ]] || echo "Hinweis: Port $db_wanted ist belegt, Datenbank nimmt $EDUMPI_DB_PORT"
    [[ "$EDUMPI_SSH_PORT" == "$ssh_wanted" ]] || echo "Hinweis: Port $ssh_wanted ist belegt, SSH nimmt $EDUMPI_SSH_PORT"
fi

# --- Artefakte dieser Plattform -------------------------------------------------------------
image_var="IMAGE_$(echo "$ARCH" | tr a-z A-Z)"
eval "IMAGE_FILE=\"\${LOCK_$image_var:-}\"; IMAGE_SHA=\"\${LOCK_${image_var}_SHA256:-}\""
case "$OS-$ARCH" in
    linux-amd64) gui_var=GUI_LINUX_X86_64 ;;
    macos-arm64) gui_var=GUI_MACOS_ARM64 ;;
    *) gui_var="" ;;
esac
GUI_FILE=""; GUI_SHA=""
[[ -n "$gui_var" ]] && eval "GUI_FILE=\"\${LOCK_$gui_var:-}\"; GUI_SHA=\"\${LOCK_${gui_var}_SHA256:-}\""

have_image=0
"$ENGINE" image inspect "$NODE_IMAGE" >/dev/null 2>&1 && have_image=1
if (( ! have_image )); then
    [[ -n "$IMAGE_FILE" && -f "$IMAGE_FILE" ]] || die "Kein Node-Image für $ARCH: weder '$NODE_IMAGE' in $ENGINE noch Datei '${IMAGE_FILE:-?}'. Lokal bauen: build/build-node-local.sh"
fi
if (( WANT_GUI )); then
    if [[ -z "$GUI_FILE" ]]; then
        echo "Hinweis: Für $OS/$ARCH gibt es keine vorgebaute GUI, es startet nur das Backend." ; WANT_GUI=0
    elif [[ ! -f "$GUI_FILE" ]]; then
        echo "Hinweis: GUI-Archiv $GUI_FILE fehlt (noch nicht gebaut), es startet nur das Backend." ; WANT_GUI=0
    fi
fi

size_mb() { local b; b=$(stat -c %s "$1" 2>/dev/null || stat -f %z "$1"); echo $(( (b + 500000) / 1000000 )); }

# --- Plan anzeigen und bestätigen -----------------------------------------------------------
echo
echo "EduMPI-Demo \"${LOCK_DEMO_NAME:-?}\" wird gestartet ($OS/$ARCH, $ENGINE):"
if (( have_image )); then
    echo "  • Image      $NODE_IMAGE ist schon in $ENGINE geladen"
else
    echo "  • lädt Image  $IMAGE_FILE ($(size_mb "$IMAGE_FILE") MB) in $ENGINE"
fi
echo "  • zieht       $TIMESCALE_IMAGE von Docker Hub (falls nicht vorhanden)"
echo "  • startet     1× Datenbank (127.0.0.1:$EDUMPI_DB_PORT), 1× Login/SSH (127.0.0.1:$EDUMPI_SSH_PORT),"
echo "                ${NODES}× Node à $EDUMPI_NODE_CPUS CPUs/$EDUMPI_NODE_MEM MB  → bis $MAX_RANKS MPI-Ranks"
if (( WANT_GUI )); then
    echo "  • entpackt    $GUI_FILE nach .run/gui und startet die GUI im Demo-Modus"
    [[ "$OS" == macos ]] && echo "                (macOS: entfernt dafür das Quarantäne-Attribut der entpackten App)"
fi
echo "Alles bleibt in diesem Ordner. Beenden mit ./stop.sh, komplett entfernen mit ./stop.sh --purge"
if (( ! YES )); then
    read -r -p "Fortfahren? [j/N] " answer
    [[ "$answer" =~ ^[jJyY]$ ]] || { echo "Abgebrochen."; exit 0; }
fi
echo

# --- Prüfsummen -----------------------------------------------------------------------------
sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
check_sha() {  # Datei Soll
    [[ -n "$2" ]] || { echo "Hinweis: keine Prüfsumme für $1 in demo.lock (lokaler Build?)"; return; }
    local got; got="$(sha256_of "$1")"
    [[ "$got" == "$2" ]] || die "Prüfsumme von $1 stimmt nicht mit demo.lock überein (Datei beschädigt oder verändert)."
    info "Prüfsumme ok: $1"
}
(( have_image )) || check_sha "$IMAGE_FILE" "$IMAGE_SHA"
(( ! WANT_GUI )) || check_sha "$GUI_FILE" "$GUI_SHA"

# --- Image laden ----------------------------------------------------------------------------
if (( ! have_image )); then
    info "Lade $IMAGE_FILE in $ENGINE"
    gzip -dc "$IMAGE_FILE" | "$ENGINE" load
    "$ENGINE" image inspect "$NODE_IMAGE" >/dev/null 2>&1 || die "Nach dem Laden fehlt der Tag $NODE_IMAGE. Passt demo.lock (NODE_IMAGE_TAG) zur Datei?"
fi

# --- Compose-Datei für die Nodes und Laufzeitdaten --------------------------------------------
mkdir -p "$RUN"
{
    echo "# Erzeugt von start.sh: $NODES Rechenknoten. Nicht von Hand ändern."
    echo "services:"
    for (( i = 1; i <= NODES; i++ )); do
        cat <<YML
  node$i:
    image: \${NODE_IMAGE:-edumpi-demo-node:local}
    hostname: node$i
    user: "0:0"
    shm_size: 1gb
    environment:
      EDUMPI_ROLE: node
      EDUMPI_NODES: \${EDUMPI_NODES:-4}
      EDUMPI_NODE_CPUS: \${EDUMPI_NODE_CPUS:-2}
      EDUMPI_NODE_MEM: \${EDUMPI_NODE_MEM:-1000}
      EDUMPI_DB_PORT: \${EDUMPI_DB_PORT:-5432}
      TZ: \${EDUMPI_TZ:-UTC}
    volumes:
      - demo-home:/home/dev
    depends_on: [login]
YML
    done
} > "$RUN/nodes.yml"
printf 'EDUMPI_DB_PORT=%s\nEDUMPI_SSH_PORT=%s\nEDUMPI_NODES=%s\n' "$EDUMPI_DB_PORT" "$EDUMPI_SSH_PORT" "$NODES" > "$RUN/ports"

# --- Cluster starten ------------------------------------------------------------------------
info "Starte Datenbank und Cluster ($ENGINE compose up)"
compose up -d --remove-orphans

info "Warte auf die Datenbank"
for (( t = 0; t < 60; t++ )); do
    if compose exec -T db pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1; then break; fi
    sleep 1
done
compose exec -T db pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1 \
    || die "Datenbank wird nicht bereit. Logs: $ENGINE compose -f compose.yml -f .run/nodes.yml logs db"

info "Warte auf $NODES Slurm-Nodes"
ready=0
for (( t = 0; t < 90; t++ )); do
    n="$(compose exec -T login sinfo -h -N -o '%T' 2>/dev/null | grep -c '^idle' || true)"
    if (( n >= NODES )); then ready=1; break; fi
    sleep 1
done
(( ready )) || die "Nur ${n:-0} von $NODES Nodes sind nach 90 s bereit. Logs: $ENGINE compose -f compose.yml -f .run/nodes.yml logs"
info "Cluster bereit: $NODES Nodes idle, bis $MAX_RANKS Ranks"

# --- Verbindungsdaten für die GUI ----------------------------------------------------------
# SSH-Key braucht 600 (Git speichert das nicht), known_hosts mit dem tatsächlichen Port
install -d -m 700 "$RUN/ssh"
install -m 600 ssh/demo_key "$RUN/ssh/demo_key"
printf '[127.0.0.1]:%s %s\n' "$EDUMPI_SSH_PORT" "$(cut -d' ' -f1,2 ssh/host_key.pub)" > "$RUN/ssh/known_hosts"
cat > "$RUN/demo.env" <<ENV
# Erzeugt von start.sh; die GUI liest diese Datei im Demo-Modus (EDUMPI_DEMO_ENV)
EDUMPI_DEMO_NAME=${LOCK_DEMO_NAME:-Demo}
EDUMPI_DEMO_DB_HOST=127.0.0.1
EDUMPI_DEMO_DB_PORT=$EDUMPI_DB_PORT
EDUMPI_DEMO_DB_NAME=$POSTGRES_DB
EDUMPI_DEMO_DB_USER=$POSTGRES_USER
EDUMPI_DEMO_DB_PW=$POSTGRES_PASSWORD
EDUMPI_DEMO_CLUSTER_HOST=127.0.0.1
EDUMPI_DEMO_CLUSTER_USER=$EDUMPI_CLUSTER_USER
EDUMPI_DEMO_EDUMPI_PATH=$EDUMPI_PATH
EDUMPI_DEMO_SSH_PORT=$EDUMPI_SSH_PORT
EDUMPI_DEMO_SSH_KEY=$RUN/ssh/demo_key
EDUMPI_DEMO_SSH_KNOWN_HOSTS=$RUN/ssh/known_hosts
EDUMPI_DEMO_MAX_RANKS=$MAX_RANKS
ENV

# --- GUI entpacken und starten --------------------------------------------------------------
if (( WANT_GUI )); then
    stamp="$RUN/gui/.from"
    if [[ ! -f "$stamp" || "$(cat "$stamp")" != "$GUI_SHA:$GUI_FILE" ]]; then
        info "Entpacke $GUI_FILE nach .run/gui"
        rm -rf "$RUN/gui"; mkdir -p "$RUN/gui"
        case "$GUI_FILE" in
            *.tar.gz|*.tgz) tar xzf "$GUI_FILE" -C "$RUN/gui" ;;
            *.zip) unzip -q "$GUI_FILE" -d "$RUN/gui" ;;
            *) die "Unbekanntes Archivformat: $GUI_FILE" ;;
        esac
        echo "$GUI_SHA:$GUI_FILE" > "$stamp"
    fi
    if [[ "$OS" == macos ]]; then
        app="$(find "$RUN/gui" -maxdepth 2 -name '*.app' | head -1)"
        [[ -n "$app" ]] || die "Keine .app in $GUI_FILE gefunden"
        info "Entferne Quarantäne-Attribut: xattr -dr com.apple.quarantine \"$app\""
        xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
        exe="$(find "$app/Contents/MacOS" -type f -perm -u+x | head -1)"
    else
        exe="$(find "$RUN/gui" -maxdepth 2 -type f \( -name '*.AppImage' -o -name 'appGUI_Cluster' \) | head -1)"
        [[ -n "$exe" ]] || die "Keine ausführbare GUI in $GUI_FILE gefunden"
        chmod +x "$exe"
    fi
    info "Starte GUI: $exe"
    # APPIMAGE_EXTRACT_AND_RUN: AppImage läuft auch ohne FUSE
    EDUMPI_DEMO_ENV="$RUN/demo.env" APPIMAGE_EXTRACT_AND_RUN=1 nohup "$exe" > "$RUN/gui.log" 2>&1 &
    echo "    (Ausgabe der GUI in .run/gui.log)"
fi

echo
echo "Fertig. Demo \"${LOCK_DEMO_NAME:-?}\" läuft:"
echo "  Datenbank   127.0.0.1:$EDUMPI_DB_PORT   ($POSTGRES_USER/$POSTGRES_PASSWORD, DB $POSTGRES_DB)"
echo "  Cluster     ssh -p $EDUMPI_SSH_PORT -i .run/ssh/demo_key $EDUMPI_CLUSTER_USER@127.0.0.1   (sinfo, squeue)"
echo "  Beispiele   examples/        (edumpi_test.c zeigt alle Kommunikationsmuster)"
echo "  Beenden     ./stop.sh        Alles entfernen: ./stop.sh --purge"
