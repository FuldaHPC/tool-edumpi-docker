#!/usr/bin/env bash
# Baut die EduMPI-GUI als Demo-Build (Linux: AppImage, macOS: .app) und packt sie nach gui/.
# Läuft lokal und im Release-Workflow gleich.
#   build/build-gui.sh --qt-dir ~/Qt/6.12.0/gcc_64              # klont GUI_REPO@GUI_REF nach build/out
#   build/build-gui.sh --src ../EduMPI_GUI --qt-dir ~/Qt/6.12.0/gcc_64   # lokaler Checkout
#   Optionen: --repo URL  --ref REF  --out DIR (Standard gui/)  --cmake PFAD  --jobs N
# Qt: --qt-dir oder QT_DIR bzw. QT_ROOT_DIR (install-qt-action); cmake aus PATH, CMAKE oder Qt/Tools.
# Linux braucht: libgtk-3-dev, libpq-dev, pkg-config, libfuse2 (optional; sonst entpackt
# linuxdeploy sich selbst). macOS braucht: brew install libpq (Pfad wie in der CMakeLists der GUI).
# Ausgabe: gui/linux-x86_64.tar.gz (AppImage drin) bzw. gui/macos-arm64.zip (.app drin) und die
# Datei build/out/gui.sha mit dem gebauten Commit.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/out"
repo="https://github.com/Sithies/EduMPI_GUI"; ref="master"; src=""; qt_dir="${QT_DIR:-${QT_ROOT_DIR:-}}"
cmake_bin="${CMAKE:-}"; jobs="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"; outdir="$ROOT/gui"
while (( $# )); do
    case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;;
        --src) src="$(cd "$2" && pwd)"; shift 2 ;;
        --qt-dir) qt_dir="$2"; shift 2 ;;
        --cmake) cmake_bin="$2"; shift 2 ;;
        --jobs) jobs="$2"; shift 2 ;;
        --out) outdir="$2"; shift 2 ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
    esac
done
die() { echo "Fehler: $*" >&2; exit 1; }
info() { echo "==> $*"; }

case "$(uname -s)" in Linux) OS=linux ;; Darwin) OS=macos ;; *) die "Nur Linux und macOS; Windows: build/build-gui.ps1" ;; esac
case "$(uname -m)" in x86_64|amd64) ARCH=x86_64 ;; arm64|aarch64) ARCH=arm64 ;; *) die "Architektur $(uname -m)" ;; esac

[[ -n "$qt_dir" && -d "$qt_dir/lib/cmake/Qt6" ]] || die "Qt nicht gefunden: --qt-dir auf z. B. ~/Qt/6.12.0/gcc_64 setzen (lib/cmake/Qt6 muss existieren)"
if [[ -z "$cmake_bin" ]]; then
    for c in "$qt_dir/../../Tools/CMake/bin/cmake" "$qt_dir/../../Tools/CMake/CMake.app/Contents/bin/cmake" cmake; do
        if command -v "$c" >/dev/null 2>&1 || [[ -x "$c" ]]; then cmake_bin="$c"; break; fi
    done
fi
command -v "$cmake_bin" >/dev/null 2>&1 || [[ -x "$cmake_bin" ]] || die "cmake nicht gefunden (--cmake)"
gen=(); command -v ninja >/dev/null 2>&1 && gen=(-G Ninja)

mkdir -p "$OUT" "$outdir"
# Absolut machen: beim Packen wird ins Build-Verzeichnis gewechselt (ditto unter macOS)
outdir="$(cd "$outdir" && pwd)"
# --- Quelle ---------------------------------------------------------------------------------
if [[ -z "$src" ]]; then
    src="$OUT/gui-src"
    info "Hole $repo @ $ref nach $src"
    rm -rf "$src"; mkdir -p "$src"
    git -C "$src" init -q
    git -C "$src" remote add origin "$repo"
    git -C "$src" fetch -q --depth 1 origin "$ref"
    git -C "$src" checkout -q FETCH_HEAD
fi
sha="$(git -C "$src" rev-parse HEAD 2>/dev/null || echo unbekannt)"
echo "$sha" > "$OUT/gui.sha"
info "GUI-Quelle: $src ($sha)"

# --- Konfigurieren und bauen ------------------------------------------------------------------
build="$OUT/gui-build-$OS"
rm -rf "$build"
# EDUMPI_DEMO_MODE: Demo-Modus der GUI (Branch feature/demo-mode); ohne die Option baut die GUI
# wie bisher und CMake warnt nur über die unbenutzte Variable.
"$cmake_bin" -S "$src" -B "$build" "${gen[@]}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_PREFIX_PATH="$qt_dir" \
    -DQt6_DIR="$qt_dir/lib/cmake/Qt6" \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DEDUMPI_DEMO_MODE=ON
"$cmake_bin" --build "$build" -j"$jobs"

# --- Deployen und packen ----------------------------------------------------------------------
if [[ "$OS" == linux ]]; then
    appdir="$build/AppDir"; rm -rf "$appdir"
    DESTDIR="$appdir" "$cmake_bin" --install "$build"
    # linuxdeploy braucht .desktop + Icon; beide liegen im GUI-Repo (Icon=EduMPI_GUI_logo)
    # Feste Stände statt "continuous", damit ein Neubau reproduzierbar bleibt (Override per Env)
    LINUXDEPLOY_TAG="${LINUXDEPLOY_TAG:-1-alpha-20251107-1}"
    LINUXDEPLOY_QT_TAG="${LINUXDEPLOY_QT_TAG:-1-alpha-20250213-1}"
    tools="$OUT/tools"; mkdir -p "$tools"
    fetch_tool() {  # name tag
        [[ -x "$tools/$1" ]] && return
        info "Lade $1 ($2)"
        curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -o "$tools/$1" \
            "https://github.com/linuxdeploy/$1/releases/download/$2/$1-x86_64.AppImage" \
            || die "Download von $1 fehlgeschlagen (GitHub-Release-Assets nicht erreichbar?). Datei nach $tools/$1 legen und erneut starten."
        chmod +x "$tools/$1"
    }
    fetch_tool linuxdeploy "$LINUXDEPLOY_TAG"
    fetch_tool linuxdeploy-plugin-qt "$LINUXDEPLOY_QT_TAG"
    export QML_SOURCES_PATHS="$src" APPIMAGE_EXTRACT_AND_RUN=1
    export LD_LIBRARY_PATH="$qt_dir/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export PATH="$tools:$PATH" OUTPUT="EduMPI_GUI-demo-x86_64.AppImage"
    # linuxdeploys mitgeliefertes strip scheitert an neuen Binaries (.relr.dyn, z. B. Arch); die
    # Qt-Bibliotheken sind ohnehin Release-Builds
    export NO_STRIP=1
    # Nur den PostgreSQL-SQL-Treiber mitnehmen: linuxdeploy würde sonst alle Treiber (Firebird,
    # Oracle, Mimer …) deployen und an deren fehlenden Client-Bibliotheken scheitern
    plugins="$build/qt-plugins"; rm -rf "$plugins"; mkdir -p "$plugins/sqldrivers"
    for d in "$qt_dir"/plugins/*/; do [[ "$(basename "$d")" == sqldrivers ]] || ln -s "$d" "$plugins/"; done
    ln -s "$qt_dir/plugins/sqldrivers/libqsqlpsql.so" "$plugins/sqldrivers/"
    # Das Qt-Plugin fragt die Pfade per "qmake -query" ab; dieser Wrapper biegt nur
    # QT_INSTALL_PLUGINS auf das gefilterte Verzeichnis um
    cat > "$build/qmake" <<QMAKE
#!/usr/bin/env bash
real="$qt_dir/bin/qmake"
if [[ "\${1:-}" == -query ]]; then
    if [[ "\${2:-}" == QT_INSTALL_PLUGINS ]]; then echo "$plugins"
    else "\$real" "\$@" | sed "s#^QT_INSTALL_PLUGINS:.*#QT_INSTALL_PLUGINS:$plugins#"; fi
else
    exec "\$real" "\$@"
fi
QMAKE
    chmod +x "$build/qmake"
    export QMAKE="$build/qmake"
    # Die app-eigenen QML-Module (GUI_Cluster, Sidebar) liegen im Build-Verzeichnis, nicht bei Qt
    export QML_MODULES_PATHS="$(find "$build" -name qmldir -exec dirname {} \; | xargs -n1 dirname | sort -u | paste -sd: -)"
    ( cd "$build" && "$tools/linuxdeploy" --appdir "$appdir" --plugin qt \
        -e "$appdir/usr/bin/appGUI_Cluster" \
        -d "$src/EduMPI_GUI.desktop" -i "$src/EduMPI_GUI_logo.png" --output appimage )
    [[ -f "$build/$OUTPUT" ]] || die "AppImage wurde nicht erzeugt"
    archive="$outdir/linux-$ARCH.tar.gz"
    tar czf "$archive" -C "$build" "$OUTPUT"
else
    app="$(find "$build" -maxdepth 1 -name '*.app' | head -1)"
    [[ -n "$app" ]] || die "Kein .app-Bundle in $build"
    info "macdeployqt $app"
    "$qt_dir/bin/macdeployqt" "$app" -qmldir="$src" -always-overwrite
    # Der psql-Treiber aus dem Qt-Installer ist gegen Postgres.app gelinkt
    # (/Applications/Postgres.app/.../libpq.5.dylib); auf die von macdeployqt gebündelte libpq
    # (brew, über die App selbst) umbiegen
    fw="$app/Contents/Frameworks"; drivers="$app/Contents/PlugIns/sqldrivers"
    psql="$drivers/libqsqlpsql.dylib"
    [[ -f "$psql" ]] || die "PostgreSQL-Treiber fehlt im Bundle: $psql"
    [[ -f "$fw/libpq.5.dylib" ]] || die "libpq.5.dylib wurde nicht nach $fw gebündelt (brew install libpq?)"
    old_pq="$(otool -L "$psql" | awk '/libpq\.5\.dylib/ {print $1; exit}')"
    if [[ -n "$old_pq" && "$old_pq" != @* ]]; then
        info "psql-Treiber: $old_pq -> @executable_path/../Frameworks/libpq.5.dylib"
        install_name_tool -change "$old_pq" "@executable_path/../Frameworks/libpq.5.dylib" "$psql"
    fi
    # Nur PostgreSQL wird gebraucht; Mimer/ODBC haben keine Client-Bibliotheken im Bundle
    rm -f "$drivers/libqsqlmimer.dylib" "$drivers/libqsqlodbc.dylib"
    # macdeployqt und install_name_tool machen Signaturen ungültig; auf arm64 startet ungültig
    # signierter Code nicht -> ad hoc neu signieren
    codesign --force --deep --sign - "$app"
    codesign --verify --deep --strict "$app" || die "Signatur des Bundles ungültig"
    archive="$outdir/macos-$ARCH.zip"
    rm -f "$archive"
    ( cd "$build" && ditto -c -k --keepParent "$(basename "$app")" "$archive" )
fi
size=$(( ( $(stat -c %s "$archive" 2>/dev/null || stat -f %z "$archive") + 500000 ) / 1000000 ))
info "Fertig: $archive ($size MB), GUI-Commit $sha"
