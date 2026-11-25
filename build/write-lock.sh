#!/usr/bin/env bash
# Schreibt demo.lock: Demo-Name, Quell-Stände und SHA256 aller vorhandenen Artefakte in image/
# und gui/. Nutzen der Release-Workflow (assemble) und lokale Tests.
#   build/write-lock.sh --demo-name "Demo 1" --edumpi-ref master --edumpi-sha <sha> \
#                       --gui-ref master --gui-sha <sha> [--timescale-image <img>] [--out demo.lock]
# Fehlende Artefakte bekommen eine leere Prüfsumme; start.sh meldet das dann als "noch nicht gebaut".
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

demo_name="Demo 1"; edumpi_repo="https://github.com/Sithies/EduMPI_measurement"; edumpi_ref=""; edumpi_sha=""
gui_repo="https://github.com/Sithies/EduMPI_GUI"; gui_ref=""; gui_sha=""
timescale="timescale/timescaledb:latest-pg17"; out="demo.lock"
while (( $# )); do
    case "$1" in
        --demo-name) demo_name="$2"; shift 2 ;;
        --edumpi-repo) edumpi_repo="$2"; shift 2 ;;
        --edumpi-ref) edumpi_ref="$2"; shift 2 ;;
        --edumpi-sha) edumpi_sha="$2"; shift 2 ;;
        --gui-repo) gui_repo="$2"; shift 2 ;;
        --gui-ref) gui_ref="$2"; shift 2 ;;
        --gui-sha) gui_sha="$2"; shift 2 ;;
        --timescale-image) timescale="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
        *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
    esac
done

# Image-Tag aus dem Demo-Namen: "Demo 1" -> edumpi-demo-node:demo-1
slug="$(echo "$demo_name" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9]+/-/g' -e 's/[^a-z0-9]/-/g' -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')"
tag="edumpi-demo-node:${slug:-demo}"

sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
entry() {  # KEY Pfad
    local sum=""
    [[ -f "$2" ]] && sum="$(sha256_of "$2")"
    printf '%s=%s\n%s_SHA256=%s\n' "$1" "$2" "$1" "$sum"
}

{
    echo "# Stand der EduMPI-Demo. Schreibt der Release-Workflow (build/write-lock.sh); die Startskripte"
    echo "# lesen Image-Tag, Dateinamen und Prüfsummen hieraus. Format: KEY=Wert, eine Zeile pro Eintrag."
    echo "DEMO_NAME=$demo_name"
    echo "DEMO_DATE=$(date -u +%Y-%m-%d)"
    echo "NODE_IMAGE_TAG=$tag"
    echo
    echo "# Quell-Repos und die gebauten Commits"
    echo "EDUMPI_REPO=$edumpi_repo"
    echo "EDUMPI_REF=$edumpi_ref"
    echo "EDUMPI_SHA=$edumpi_sha"
    echo "GUI_REPO=$gui_repo"
    echo "GUI_REF=$gui_ref"
    echo "GUI_SHA=$gui_sha"
    echo "TIMESCALE_IMAGE=$timescale"
    echo
    echo "# Artefakte: Pfad relativ zum Repo und SHA256. Leere Prüfsumme = noch nicht gebaut."
    entry IMAGE_AMD64 image/edumpi-node-amd64.tar.gz
    entry IMAGE_ARM64 image/edumpi-node-arm64.tar.gz
    entry GUI_LINUX_X86_64 gui/linux-x86_64.tar.gz
    entry GUI_MACOS_ARM64 gui/macos-arm64.zip
    entry GUI_WINDOWS_X86_64 gui/windows-x86_64.zip
} > "$out"
echo "geschrieben: $out (Image-Tag $tag)"
