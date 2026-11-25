#!/usr/bin/env bash
# EduMPI-Demo beenden (Linux und macOS).
#   ./stop.sh           Container stoppen und entfernen; Daten (DB, Home, Slurm-Zustand) bleiben
#   ./stop.sh --purge   zusätzlich Volumes, geladenes Node-Image und .run/ löschen
#   ./stop.sh -y        ohne Rückfrage (nur bei --purge relevant)
set -euo pipefail
cd "$(dirname "$0")"
RUN="$PWD/.run"
PURGE=0; YES=0; ENGINE="${EDUMPI_ENGINE:-}"
while (( $# )); do
    case "$1" in
        --purge) PURGE=1; shift ;;
        -y|--yes) YES=1; shift ;;
        --engine) ENGINE="$2"; shift 2 ;;
        -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
        *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
    esac
done
die() { echo "Fehler: $*" >&2; exit 1; }

while IFS='=' read -r k v; do
    [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
    [[ -n "${!k:-}" ]] || export "$k=$v"
done < .env.demo
lock_tag="$(sed -n 's/^NODE_IMAGE_TAG=//p' demo.lock)"
export NODE_IMAGE="${NODE_IMAGE_OVERRIDE:-${lock_tag:-$NODE_IMAGE}}"
# Dieselben Ports wie beim Start, sonst meckert Compose nicht, nutzt aber andere Variablen
[[ -f "$RUN/ports" ]] && while IFS='=' read -r k v; do [[ "$k" =~ ^[A-Z_]+$ ]] && export "$k=$v"; done < "$RUN/ports"

if [[ -z "$ENGINE" ]]; then
    if docker info >/dev/null 2>&1; then ENGINE=docker
    elif command -v podman >/dev/null 2>&1; then ENGINE=podman
    else die "Weder Docker (laufend) noch Podman gefunden."; fi
fi
case "$ENGINE" in
    docker) if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose); else COMPOSE=(docker-compose); fi ;;
    podman) if podman compose version >/dev/null 2>&1; then COMPOSE=(podman compose); else COMPOSE=(podman-compose); fi ;;
    *) die "Unbekannte Engine: $ENGINE" ;;
esac
files=(-f compose.yml); [[ -f "$RUN/nodes.yml" ]] && files+=(-f "$RUN/nodes.yml")
compose() { "${COMPOSE[@]}" --env-file .env.demo "${files[@]}" "$@"; }

if (( PURGE )); then
    echo "Entfernt wird:"
    echo "  • Container der Demo (Projekt $COMPOSE_PROJECT_NAME)"
    echo "  • Volumes: Datenbank, /home/dev des Clusters, Slurm-Zustand"
    echo "  • Image $NODE_IMAGE aus $ENGINE"
    echo "  • Ordner .run/ (entpackte GUI, Laufzeitdaten)"
    echo "Das TimescaleDB-Image bleibt ($ENGINE rmi $TIMESCALE_IMAGE zum Entfernen)."
    if (( ! YES )); then
        read -r -p "Wirklich alles entfernen? [j/N] " a
        [[ "$a" =~ ^[jJyY]$ ]] || { echo "Abgebrochen."; exit 0; }
    fi
    compose down -v --remove-orphans
    "$ENGINE" rmi "$NODE_IMAGE" 2>/dev/null || true
    rm -rf "$RUN"
    echo "Demo komplett entfernt."
else
    echo "==> Stoppe die Demo-Container (Daten bleiben erhalten)"
    compose down --remove-orphans
    echo "Gestoppt. Neu starten: ./start.sh   Alles entfernen: ./stop.sh --purge"
fi
