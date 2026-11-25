#!/usr/bin/env bash
# Baut das Demo-Node-Image lokal, packt es wie im Release (save | gzip) und misst die Größe.
#   build/build-node-local.sh                      # Docker oder Podman, native Architektur
#   build/build-node-local.sh --ref <edumpi-ref>   # anderer Stand von EduMPI_measurement
#   build/build-node-local.sh --platform linux/arm64   # Cross-Build (braucht QEMU/binfmt)
#   build/build-node-local.sh --no-build           # nur vorhandenes Image packen und messen
#   build/build-node-local.sh --tag edumpi-demo-node:demo-1   # Tag wie in demo.lock (CI)
#   build/build-node-local.sh --examples DIR               # Beispielordner woanders ablegen
# Ausgabe: image/edumpi-node-<arch>.tar.gz plus Größenbericht; Grenze für "direkt im Repo"
# sind 95 MB (Abschnitt 6 des Auftrags). Zusätzlich landen die Beispielprogramme aus dem Image
# (/opt/edumpi/examples, Stand des gebauten EduMPI_measurement) in examples/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="${EDUMPI_DEMO_IMAGE:-edumpi-demo-node:local}"
LIMIT_MB=95

repo="https://github.com/Sithies/EduMPI_measurement"
ref="feature/dev-container"
platform=""
engine="${EDUMPI_ENGINE:-}"
outdir="$ROOT/image"
examples_dir="$ROOT/examples"
do_build=1

while (( $# )); do
    case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;;
        --platform) platform="$2"; shift 2 ;;
        --engine) engine="$2"; shift 2 ;;
        --out) outdir="$2"; shift 2 ;;
        --no-build) do_build=0; shift ;;
        --tag) TAG="$2"; shift 2 ;;
        --examples) examples_dir="$2"; shift 2 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$engine" ]]; then
    if docker info >/dev/null 2>&1; then engine=docker
    elif command -v podman >/dev/null 2>&1; then engine=podman
    else echo "Weder Docker (mit laufendem Daemon) noch Podman gefunden." >&2; exit 1
    fi
fi

if (( do_build )); then
    args=(build -f "$ROOT/build/node.Dockerfile" -t "$TAG"
          --build-arg "EDUMPI_REPO=$repo" --build-arg "EDUMPI_REF=$ref")
    [[ -n "$platform" ]] && args+=(--platform "$platform")
    echo "==> $engine ${args[*]} $ROOT/build"
    time "$engine" "${args[@]}" "$ROOT/build"
fi

arch="$("$engine" image inspect --format '{{.Architecture}}' "$TAG")"
raw_bytes="$("$engine" image inspect --format '{{.Size}}' "$TAG")"
sha="$("$engine" run --rm --entrypoint cat "$TAG" /etc/edumpi/EDUMPI_SHA 2>/dev/null || echo unbekannt)"

mkdir -p "$outdir"
out="$outdir/edumpi-node-$arch.tar.gz"
echo "==> $engine save $TAG | gzip -9 > $out"
"$engine" save "$TAG" | gzip -9 > "$out"
gz_bytes="$(stat -c %s "$out" 2>/dev/null || stat -f %z "$out")"

# Beispielprogramme aus dem Image ins Repo (nur .c; README.md in examples/ bleibt erhalten)
mkdir -p "$examples_dir"
rm -f "$examples_dir"/*.c
"$engine" run --rm --entrypoint tar "$TAG" -C /opt/edumpi/examples -cf - . | tar -xf - -C "$examples_dir"
echo "==> Beispiele nach $examples_dir: $(cd "$examples_dir" && ls *.c | tr '\n' ' ')"

mb() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1000000 }'; }
echo
echo "Node-Image $TAG ($arch, EduMPI $sha)"
printf '  entpackt in der Engine : %7s MB\n' "$(mb "$raw_bytes")"
printf '  gepackt (tar.gz)       : %7s MB  -> %s\n' "$(mb "$gz_bytes")" "$out"
if command -v zstd >/dev/null 2>&1; then
    zst_bytes="$("$engine" save "$TAG" | zstd -19 -T0 -q -c | wc -c)"
    printf '  gepackt (zstd -19, nur Info): %4s MB\n' "$(mb "$zst_bytes")"
fi
echo
if (( gz_bytes <= LIMIT_MB * 1000000 )); then
    echo "Unter der ${LIMIT_MB}-MB-Grenze: Variante 'direkt im Repo' ist möglich."
else
    echo "Über der ${LIMIT_MB}-MB-Grenze: Git LFS oder Registry nötig (Entscheidung des Users)."
fi
