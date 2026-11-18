# Beispielprogramme

Zum Ausprobieren der Demo ohne eigenen Code. In der GUI rechts unter „MPI Application“ eine
`.c`-Datei aus diesem Ordner wählen, als Programmname den Dateinamen ohne `.c` eintragen, die
Anzahl der Prozesse wählen (Obergrenze steht im Feld) und „Start MPI-Program“ drücken.

| Datei | Was man sieht |
| --- | --- |
| `edumpi_test.c` | Wechselt alle 5 s das Kommunikationsmuster (Ring, Verschiebung, Hotspot, Zufallspaare, Kollektive, Ungleichgewicht), läuft 60 s. Zeigt am meisten in Zeitleiste, Matrix und 3D-Ansicht. |
| `ring_c.c` | Klassischer Ring: eine Nachricht wandert zehnmal durch alle Ranks. Kurz und übersichtlich. |
| `hello_c.c` | Jeder Rank meldet sich einmal. Fast keine Kommunikation, gut um den Ablauf eines Jobs zu sehen. |
| `connectivity_c.c` | Jeder Rank tauscht einmal mit jedem anderen eine Nachricht aus. Volle Matrix. |

Die Dateien stammen aus dem EduMPI-Stand, der im Node-Image steckt (`demo.lock`, Schlüssel
`EDUMPI_SHA`), und werden beim Bauen des Images von `build/build-node-local.sh` hierher kopiert.
Im Cluster liegen sie zusätzlich unter `/opt/edumpi/examples`. Eigene Programme müssen `MPI_Init`
aufrufen (nicht `MPI_Init_thread`), sonst zeichnet EduMPI nichts auf.
