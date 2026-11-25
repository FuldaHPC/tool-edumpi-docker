# syntax=docker/dockerfile:1
# Schlankes Runtime-Image für die EduMPI-Demo: Open MPI mit MPI_T-Events
# (FuldaHPC/code-ompi_edumpi_t) plus die Messbibliothek aus EduMPI_measurement (libedumpi.so,
# per LD_PRELOAD) plus simulierter Slurm-Cluster. Ein Image für die Rollen "login"
# (slurmctld + sshd) und "node" (slurmd); die Rolle setzt EDUMPI_ROLE, die Node-Anzahl EDUMPI_NODES.
#
# Abgeleitet vom Dev-Container in EduMPI_measurement/dev (Containerfile), aber ohne Toolchain,
# ohne Score-P und ohne Entwickler-Werkzeuge. gcc bleibt drin, weil die GUI das MPI-Programm im
# Slurm-Job mit mpicc kompiliert.
#
# Layout wie im Dev-Cluster: /opt/ompi = Open MPI, /opt/edumpi = Installationspfad der GUI
# (Wrapper bin/mpicc und bin/mpirun, mpirun lädt lib/libedumpi.so in die Ranks).
#
#   docker build -f build/node.Dockerfile --build-arg EDUMPI_REF=<ref> -t edumpi-demo-node build/
#   OMPI_REF leer = Standard aus EduMPI_measurement/dev/build-ompi.sh

ARG EDUMPI_REPO=https://github.com/Sithies/EduMPI_measurement
ARG EDUMPI_REF=feature/dev-container
ARG OMPI_REPO=
ARG OMPI_REF=

# ---------------------------------------------------------------------------------------
# Stage 1: Open MPI und Messbibliothek bauen (Release, ohne Fortran, OpenSHMEM, ROMIO)
# ---------------------------------------------------------------------------------------
FROM ubuntu:24.04 AS build
ARG EDUMPI_REPO
ARG EDUMPI_REF
ARG OMPI_REPO
ARG OMPI_REF

RUN apt-get update && export DEBIAN_FRONTEND=noninteractive \
    && apt-get install -y --no-install-recommends \
        build-essential autoconf automake libtool libtool-bin m4 flex perl python3 \
        git ca-certificates zlib1g-dev libpq-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/EduMPI
# Messbibliothek: Fetch per Ref (Branch, Tag oder Commit-SHA), flach. Der aufgelöste Commit
# landet in /src/EDUMPI_SHA für demo.lock.
RUN git init -q . \
    && git remote add origin "$EDUMPI_REPO" \
    && git fetch -q --depth 1 origin "$EDUMPI_REF" \
    && git checkout -q FETCH_HEAD \
    && git rev-parse HEAD > /src/EDUMPI_SHA

# Open MPI mit dem Skript des Dev-Containers (Repo, Ref und configure-Grundoptionen kommen von
# dort; leere OMPI_REPO/OMPI_REF = Standard des Skripts), zusätzlich als Release ohne
# Debug-Symbole und ohne ROMIO
RUN OMPI_PREFIX=/opt/ompi OMPI_SRC=/src/ompi \
    OMPI_CONFIGURE_EXTRA="--disable-debug --disable-debug-symbols --disable-io-romio" \
    dev/build-ompi.sh

# libedumpi.so mit PostgreSQL-Sink und der Installationspfad der GUI (/opt/edumpi)
RUN make CC=/opt/ompi/bin/mpicc PG=1 \
        PQINC="$(pg_config --includedir)" PQLIB="$(pg_config --libdir)" libedumpi.so \
    && dev/make-prefix.sh /opt/ompi /opt/edumpi libedumpi.so \
    && cat /opt/edumpi/VERSION

# Abspecken: Symbole strippen, Werkzeuge und Doku entfernen, die der Cluster nicht braucht.
# include/ bleibt (mpicc braucht mpi.h), share/openmpi, share/prte und share/pmix bleiben
# (Hilfetexte, MCA-Parameter).
RUN cd /opt/ompi \
    && find lib bin -type f \( -name '*.so*' -o -perm -u+x \) -exec strip --strip-unneeded {} + 2>/dev/null; \
    strip --strip-unneeded /opt/edumpi/lib/libedumpi.so; \
    cd /opt/ompi \
    && rm -rf share/doc share/man lib/pkgconfig lib/*.la lib/*.a \
    && rm -f bin/hwloc-* bin/lstopo* bin/event_rpcgen.py bin/mpiCC bin/mpic++ bin/mpicxx bin/oshrun \
    && du -sh /opt/ompi /opt/ompi/* /opt/edumpi

# ---------------------------------------------------------------------------------------
# Stage 2: Runtime-Image
# ---------------------------------------------------------------------------------------
FROM ubuntu:24.04

# Slurm 23.11 (Ubuntu 24.04), munge, sshd für den simulierten Cluster; tini als init;
# socat leitet 127.0.0.1:<DB-Port> auf den DB-Container (siehe entrypoint.sh);
# gcc + libc6-dev, weil die GUI das Programm im Job mit mpicc kompiliert;
# libpq5 für die Messung; tzdata, damit der Cluster die Zeitzone des Rechners übernehmen kann.
RUN apt-get update && export DEBIAN_FRONTEND=noninteractive \
    && apt-get install -y --no-install-recommends \
        slurmctld slurmd slurm-client munge openssh-server tini socat \
        gcc libc6-dev libpq5 zlib1g tzdata \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt /usr/share/doc /usr/share/man \
        /usr/share/info /usr/share/lintian /var/log/*.log \
    # Abspecken im selben Schritt (eine spätere Layer könnte nichts mehr verkleinern), was ein
    # Rechenknoten der Demo nie braucht, zusammen rund 140 MB unkomprimiert:
    #  - LTO-Compiler (lto1, lto-dump; nur mit -flto), gold/dwp/gprofng aus binutils
    #  - Sanitizer-Laufzeiten (-fsanitize) als .so und .a
    #  - statische libc/libm (es wird dynamisch gelinkt; libc_nonshared.a und libgcc*.a bleiben)
    #  - apt und Paketlisten, dpkg-Datenbank bis auf die Statusdatei, perl (nur dpkg-Hilfsskripte)
    # Pfade mit Platzhaltern, damit es für amd64 und arm64 gleich funktioniert.
    && dpkg --purge --force-depends apt libapt-pkg6.0t64 \
    && rm -rf /usr/libexec/gcc/*/*/lto1 /usr/bin/*lto-dump* \
        /usr/bin/*ld.gold /usr/bin/*gold /usr/bin/*dwp /usr/bin/*gprofng* /usr/bin/gp-* \
        /usr/lib/*/libgprofng* /usr/lib/*/gprofng /usr/lib/*/bfd-plugins/libdep.so \
        /usr/lib/*/libasan.so* /usr/lib/*/libtsan.so* /usr/lib/*/libhwasan.so* \
        /usr/lib/*/liblsan.so* /usr/lib/*/libubsan.so* \
        /usr/lib/gcc/*/*/libasan* /usr/lib/gcc/*/*/libtsan* /usr/lib/gcc/*/*/libhwasan* \
        /usr/lib/gcc/*/*/liblsan* /usr/lib/gcc/*/*/libubsan* /usr/lib/gcc/*/*/libsanitizer.spec \
        /usr/lib/*/libc.a /usr/lib/*/libm-*.a /usr/lib/*/libm.a /usr/lib/*/libmvec.a \
        /usr/lib/*/libresolv.a /usr/lib/*/libanl.a /usr/lib/*/libBrokenLocale.a /usr/lib/*/librt.a \
        /usr/lib/*/libdl.a /usr/lib/*/libpthread.a /usr/lib/*/libutil.a /usr/lib/*/libcrypt.a \
        /usr/bin/perl* /usr/lib/*/perl-base /usr/share/perl* \
        /var/lib/dpkg/info /var/lib/apt /var/cache/apt /etc/apt /usr/lib/apt /usr/share/bash-completion \
    && gcc --version >/dev/null && echo 'int main(void){return 0;}' > /tmp/t.c && gcc /tmp/t.c -lm -o /tmp/t && /tmp/t && rm -f /tmp/t /tmp/t.c

# Nutzer für SSH-Login und Jobs; die GUI legt alles unter /home/<user>/eduMPI_files ab
RUN useradd -m -u 1001 -s /bin/bash dev

COPY --from=build /opt/ompi /opt/ompi
COPY --from=build /opt/edumpi /opt/edumpi

# Slurm: fester (unsicherer, öffentlicher) Demo-Munge-Key und cgroup-freie Konfiguration
COPY --from=build /src/EduMPI/dev/slurm/cgroup.conf /etc/slurm/
COPY --from=build /src/EduMPI/dev/slurm/munge.key /etc/edumpi/munge.key
COPY node/slurm.conf.in /etc/edumpi/slurm.conf.in

# SSH: feste Host-Keys und öffentlicher Demo-Key aus EduMPI/dev/ssh (dieselbe Identität wie
# der Dev-Cluster, nach jedem Neubau gleich)
COPY --from=build /src/EduMPI/dev/ssh/hostkeys/ssh_host_ed25519_key \
                  /src/EduMPI/dev/ssh/hostkeys/ssh_host_ed25519_key.pub /etc/ssh/
COPY --from=build /src/EduMPI/dev/ssh/dev_key.pub /etc/ssh/authorized_keys/dev
COPY --from=build /src/EduMPI/dev/container/sshd_edumpi.conf /etc/ssh/sshd_config.d/edumpi.conf
RUN rm -f /etc/ssh/ssh_host_rsa_key* /etc/ssh/ssh_host_ecdsa_key* \
    && chmod 600 /etc/ssh/ssh_host_ed25519_key \
    && chmod 644 /etc/ssh/authorized_keys/dev \
    && rm -f /etc/update-motd.d/* /etc/legal

# Umgebung für SSH-Sitzungen (pam_env); Slurm reicht sie an die Jobs weiter.
# nix-shell: Ersatz ohne Nix, die GUI schickt Jobs per "nix-shell -p --run 'sbatch …'" ab.
COPY --from=build /src/EduMPI/dev/container/environment /etc/environment
COPY --from=build /src/EduMPI/dev/container/nix-shell /usr/local/bin/nix-shell
COPY node/entrypoint.sh /usr/local/sbin/edumpi-entrypoint
RUN chmod 755 /usr/local/bin/nix-shell /usr/local/sbin/edumpi-entrypoint

COPY --from=build /src/EDUMPI_SHA /etc/edumpi/EDUMPI_SHA
COPY --from=build /opt/ompi/OMPI_SOURCE /etc/edumpi/OMPI_SOURCE

# Beispielprogramme: edumpi_test.c aus EduMPI_measurement/dev/examples zeigt alle
# Kommunikationsmuster, dazu die Klassiker aus den Open-MPI-Quellen.
# build-node-local.sh exportiert den Ordner ins Demo-Repo (examples/), im Cluster liegt er unter
# /opt/edumpi/examples für Tests per ssh.
COPY --from=build /src/EduMPI/dev/examples/edumpi_test.c \
                  /src/ompi/examples/hello_c.c \
                  /src/ompi/examples/ring_c.c \
                  /src/ompi/examples/connectivity_c.c /opt/edumpi/examples/

# Im PATH das reine Open MPI (GUI-Modus "ohne EduMPI"); gemessen wird über /opt/edumpi/bin/mpirun
ENV OMPI_PREFIX=/opt/ompi \
    EDUMPI_PREFIX=/opt/edumpi \
    TZ=UTC
ENV PATH=${OMPI_PREFIX}/bin:${PATH}

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/sbin/edumpi-entrypoint"]
