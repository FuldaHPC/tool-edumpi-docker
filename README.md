# EduMPI Demo

> **Inoffizielle Demo zum Ausprobieren, nicht das offizielle Release.**
> Dieses Repo enthält eine abgespeckte, festgezurrte Version von EduMPI und der EduMPI-GUI, die man
> ohne Cluster-Zugang, ohne Qt und ohne Build auf dem eigenen Rechner durchklicken kann.
> Die offiziellen Projekte: [EduMPI_measurement](https://github.com/AnnaLena77/EduMPI_measurement)
> (Messbibliothek, Nachfolger des Open-MPI-Forks [EduMPI](https://github.com/AnnaLena77/EduMPI)) und
> [EduMPI_GUI](https://github.com/AnnaLena77/EduMPI_GUI) (Qt-Oberfläche).
> Gebaut wird hier aus den Forks [Sithies/EduMPI_measurement](https://github.com/Sithies/EduMPI_measurement)
> (mit Open MPI aus [FuldaHPC/code-ompi_edumpi_t](https://github.com/FuldaHPC/code-ompi_edumpi_t)) und
> [Sithies/EduMPI_GUI](https://github.com/Sithies/EduMPI_GUI); welcher Stand genau, steht in
> [`demo.lock`](demo.lock).

Ein Skript startet auf dem eigenen Rechner einen simulierten Slurm-Cluster mit EduMPI (Container),
eine TimescaleDB (Container) und die GUI (nativ). In der GUI wählt man ein MPI-Programm in C, gibt
die Anzahl der Prozesse an und sieht die Kommunikation live.

## Voraussetzungen

| | |
| --- | --- |
| Git | zum Klonen |
| **Docker** (Desktop oder Engine ab 28) **oder Podman** (ab 4.3, mit `podman compose` bzw. `podman-compose`) | für Cluster und Datenbank |
| Linux x86_64, macOS mit Apple Silicon oder Windows x86_64 | für die vorgebaute GUI |
| Windows zusätzlich: [Git für Windows](https://git-scm.com/download/win) | die GUI nutzt dessen `bash` und `ssh` |
| etwa 1,5 GB Platz für Images, 4 GB RAM frei | je mehr Kerne, desto mehr MPI-Prozesse |

Das Node-Image liegt direkt im Repo (`image/`, rund 70 MB je Architektur). Nur das Datenbank-Image
`timescale/timescaledb` wird von Docker Hub geladen.

## Schnellstart

```sh
git clone https://github.com/FuldaHPC/tool-edumpi-docker.git
cd tool-edumpi-docker
./start.sh          # Linux, macOS
```

```bat
start.cmd           # Windows: Doppelklick oder in der Eingabeaufforderung
```

Das Skript zeigt zuerst, was es tun wird, und fragt nach. `./start.sh -y` bzw. `start.cmd -Yes`
überspringt die Frage. Beenden mit `./stop.sh` bzw. `stop.cmd`.

Kein eigenes MPI-Programm zur Hand? In [`examples/`](examples/) liegen vier C-Programme zum
Ausprobieren, `edumpi_test.c` zeigt am meisten. Wie man sie in der GUI startet, steht in
[`examples/README.md`](examples/README.md).

## Was das Skript tut

1. Erkennt Betriebssystem, Architektur und Container-Engine (Docker oder Podman) und prüft, ob die
   Engine läuft.
2. Prüft die SHA256-Summen von Node-Image und GUI-Archiv gegen `demo.lock`.
3. Lädt das Node-Image `image/edumpi-node-<arch>.tar.gz` in die Engine, falls der Tag noch fehlt.
4. Zieht `timescale/timescaledb` von Docker Hub, falls nicht vorhanden.
5. Startet 1× Datenbank, 1× Login-Container (Slurm-Controller, SSH) und N× Rechenknoten. N und die
   CPUs je Knoten richten sich nach den Kernen und dem RAM der Engine; `--nodes 2` überschreibt N.
   Alle Ports liegen nur auf `127.0.0.1` (Datenbank 5432, SSH 2222). Ist ein Port belegt, nimmt das
   Skript den nächsten freien und sagt es.
6. Wartet, bis die Datenbank `healthy` ist und alle Knoten in Slurm `idle` melden.
7. Entpackt die GUI nach `.run/gui/` (macOS: entfernt vorher das Quarantäne-Attribut, Linux: setzt
   das Ausführungsrecht) und startet sie im Demo-Modus. Die Verbindungsdaten bekommt die GUI aus
   `.run/demo.env`.

Alles bleibt im Repo-Ordner (`.run/` ist gitignored). Außerhalb davon landet nur das Image in der
Engine und drei benannte Volumes (Datenbank, Home des Clusters, Slurm-Zustand).

## Stoppen und Aufräumen

| Befehl | Wirkung |
| --- | --- |
| `./stop.sh` / `stop.cmd` | Container entfernen; Daten in den Volumes bleiben, `./start.sh` macht da weiter |
| `./stop.sh --purge` / `stop.cmd -Purge` | zusätzlich Volumes, geladenes Node-Image und `.run/` löschen (fragt vorher) |

Das TimescaleDB-Image bleibt in beiden Fällen (`docker rmi timescale/timescaledb:...`).

## Zugangsdaten der Demo

Alle Werte sind öffentlich und gelten nur für diesen lokalen Cluster (`.env.demo`, `ssh/`):

| | |
| --- | --- |
| Datenbank | `127.0.0.1:5432`, Datenbank/Benutzer/Passwort `edumpi` |
| Cluster | `ssh -p 2222 -i .run/ssh/demo_key dev@127.0.0.1`, EduMPI unter `/opt/edumpi`, Partition `all` |

Der SSH-Schlüssel in `ssh/` ist absichtlich öffentlich. Der Cluster hört nur auf `127.0.0.1`.

## Troubleshooting

| Problem | Was tun |
| --- | --- |
| „Docker-Daemon läuft nicht“ | Docker Desktop starten bzw. `sudo systemctl start docker`. Podman auf macOS: `podman machine start` |
| Port belegt | Das Skript wählt automatisch den nächsten freien Port. Festlegen: `EDUMPI_DB_PORT=5433 ./start.sh` |
| macOS: „App ist beschädigt“ oder Gatekeeper-Warnung | Die App ist nicht signiert. `start.sh` entfernt das Quarantäne-Attribut; falls doch eine Meldung kommt: Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“ |
| Windows: PowerShell-Skripte sind deaktiviert | `start.cmd` benutzen, es ruft PowerShell mit `-ExecutionPolicy Bypass` nur für dieses Skript auf |
| Windows: GUI findet `bash.exe` nicht | Git für Windows nach `C:\Program Files\Git` installieren |
| Wenig RAM oder wenig Kerne | `./start.sh --nodes 1` oder `--nodes 2`; die GUI zeigt die maximale Prozesszahl an |
| Jobs bleiben PENDING | Mehr Prozesse angefordert als der Cluster hat (2 CPUs je Prozess). Weniger Prozesse wählen |
| Linux: AppImage startet nicht (FUSE) | `start.sh` setzt `APPIMAGE_EXTRACT_AND_RUN=1`, das AppImage entpackt sich dann selbst. Manuell: `.run/gui/*.AppImage --appimage-extract-and-run` |
| Alles kaputt | `./stop.sh --purge`, dann `./start.sh` |

Logs der Container: `docker compose --env-file .env.demo -f compose.yml -f .run/nodes.yml logs`
(bei Podman entsprechend `podman compose`).

## Welcher Stand steckt drin

`demo.lock` nennt den Namen der Demo, die Commits von EduMPI und GUI, das TimescaleDB-Image sowie
Dateinamen und Prüfsummen aller Artefakte. Es gibt keine Versionsnummern und keine GitHub-Releases,
weil die Demo kein Release ist. Jede neue Demo ersetzt die alte komplett (ein einziger Commit auf dem
Branch).

## Für Entwickler: wie die Demo gebaut wird

Der Workflow [`.github/workflows/demo-release.yml`](.github/workflows/demo-release.yml) wird nur
manuell gestartet (Actions → „Demo release“ → Run workflow) und ruft dieselben Skripte wie ein
lokaler Build:

| Skript | Was es tut |
| --- | --- |
| `build/build-node-local.sh` | baut `build/node.Dockerfile` (Multi-Stage: Release-Build von Open MPI und `libedumpi.so` aus EduMPI_measurement, dann schlankes Runtime-Image mit Slurm, SSH, gcc), packt es per `save \| gzip` nach `image/`, misst die Größe gegen das 95-MB-Limit und kopiert die Beispielprogramme aus dem Image nach `examples/` |
| `build/build-gui.sh` | Linux: AppImage mit linuxdeploy; macOS: `.app` mit macdeployqt. `--src ../EduMPI_GUI` baut aus einem lokalen Checkout |
| `build/build-gui.ps1` | Windows: MinGW-Build plus `windeployqt`, libpq-DLLs aus MSYS2 |
| `build/write-lock.sh` | schreibt `demo.lock` mit Commits und SHA256 der vorhandenen Artefakte |

Lokaler Durchlauf unter Linux:

```sh
build/build-node-local.sh                                   # Docker oder Podman
build/build-gui.sh --qt-dir ~/Qt/6.12.0/gcc_64 --ref master  # oder --src ../EduMPI_GUI
build/write-lock.sh --demo-name "lokal" --edumpi-ref master --gui-ref master
./start.sh                                                   # Tag "edumpi-demo-node:lokal" aus demo.lock
```

Der Workflow baut das Node-Image nativ auf `ubuntu-24.04` und `ubuntu-24.04-arm`, die GUI auf
`ubuntu-22.04`, `macos-14` und `windows-latest`, startet den Stack im Smoke-Test, schickt einen
MPI-Job ab, prüft die Messdaten in der Datenbank und schreibt dann mit `dry_run = false` einen
Orphan-Commit mit allem auf den Ziel-Branch (Force-Push, flache Historie).

Der Ziel-Branch ist die Eingabe `release_branch`. Der Standard `demo-release` ist die eigentliche
Demo und bleibt dauerhaft bestehen. Mit einem anderen Namen (z. B. `demo-test-gui`) und anderen
Werten für `edumpi_ref` bzw. `gui_ref` entsteht eine Testvariante auf einem eigenen Branch, die
die Demo nicht überschreibt und die man danach wieder löschen kann. Ihre README bekommt oben einen
Hinweis mit dem passenden `git clone -b`. Der Name ist frei wählbar; gesperrt sind nur `master` und
der Branch, auf dem der Workflow läuft. Vorsicht: Ein vorhandener Branch mit diesem Namen wird
komplett überschrieben.

### Demo-Modus der GUI

Die GUI liest im Demo-Build die Datei aus `EDUMPI_DEMO_ENV` (hier `.run/demo.env`) und verbindet
sich damit automatisch zu Datenbank und Cluster. Schlüssel: `EDUMPI_DEMO_DB_HOST`,
`EDUMPI_DEMO_DB_PORT`, `EDUMPI_DEMO_DB_NAME`, `EDUMPI_DEMO_DB_USER`, `EDUMPI_DEMO_DB_PW`,
`EDUMPI_DEMO_CLUSTER_HOST`, `EDUMPI_DEMO_CLUSTER_USER`, `EDUMPI_DEMO_EDUMPI_PATH`,
`EDUMPI_DEMO_SSH_PORT`, `EDUMPI_DEMO_SSH_KEY`, `EDUMPI_DEMO_SSH_KNOWN_HOSTS`,
`EDUMPI_DEMO_MAX_RANKS`, `EDUMPI_DEMO_NAME`.

## Später

- Beispiel-Trace (OTF2) in `traces/`, sobald der OTF2-Import in der GUI integriert ist.
- Windows auf arm64, Signierung bzw. Notarisierung für macOS: nur falls Tester darüber stolpern.
