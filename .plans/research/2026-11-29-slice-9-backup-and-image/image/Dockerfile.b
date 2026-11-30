# syntax=docker/dockerfile:1
# Spike 9b, option B: an ordinary multi-stage build.
#
#   docker build -f build/spike-9/image/Dockerfile.b \
#     --build-context spike=build/spike-9/image/b-extra \
#     -t techo-spike:debian .
#
# The repo is the context, read only; Dockerfile.b.dockerignore beside this
# file filters it. The host has run `make submodules` and `make fetch`.
ARG BASE=debian:trixie-slim

# --- Chez 10.4.1, threaded, by CI's own script (its version and sha256 pin).
FROM ${BASE} AS chez
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends build-essential curl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY scripts/ci/build-chez.sh /tmp/build-chez.sh
RUN sh /tmp/build-chez.sh /opt/chez && rm /tmp/build-chez.sh

# --- make deps (the libuv shim, FLAVOR=prod), then one whole program.
FROM chez AS build
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends pkg-config libuv1-dev \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
ENV CHEZ=/opt/chez/bin/scheme FLAVOR=prod
RUN make deps
COPY --from=spike compile-repo.ss /tmp/compile-repo.ss
# config.sls is make's product. It names libuv by the dev symlink libuv.so,
# which only libuv1-dev installs, and the shim where make built it: point
# both where the runtime stage has them before they are compiled in.
RUN sed -i -e 's|"/src/build/chez-libuv/build/lib/libchezlibuv.so"|"/opt/techo/lib/libchezlibuv.so"|' \
           -e 's|/libuv.so"|/libuv.so.1"|' build/chez-libuv/src/libuv/private/config.sls \
 && cat build/chez-libuv/src/libuv/private/config.sls \
 && mkdir -p /out/obj \
 && "$CHEZ" --script /tmp/compile-repo.ss /out/obj "$(make -s libdirs)" \
 && cp /out/obj/techo-whole.so /out/techo.so \
 && cp build/chez-libuv/build/lib/libchezlibuv.so /out/libchezlibuv.so \
 && ldd /opt/chez/bin/scheme /out/libchezlibuv.so

# --- the runtime: Chez's binary and boot files, the program, the shim, and
# the three libraries it loads.
FROM ${BASE} AS runtime
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends libuv1t64 libsqlite3-0 libsodium23 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /opt/chez/bin/scheme /opt/chez/bin/scheme
COPY --from=build /opt/chez/lib/csv10.4.1/ta6le/petite.boot /opt/chez/lib/csv10.4.1/ta6le/scheme.boot /opt/chez/lib/csv10.4.1/ta6le/
COPY --from=build /out/techo.so /out/libchezlibuv.so /opt/techo/lib/
RUN printf '#!/bin/sh\nexec /opt/chez/bin/scheme --program /opt/techo/lib/techo.so "$@"\n' > /usr/local/bin/techo \
 && chmod 755 /usr/local/bin/techo \
 && useradd --system --uid 10001 --user-group --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin techo \
 && mkdir /data && chown 10001:10001 /data
ENV TECHO_DB_PATH=/data/techo.db \
    CHEZ_HTTP_HOST=0.0.0.0 \
    CHEZ_HTTP_PORT=8080
VOLUME /data
EXPOSE 8080
USER 10001:10001
ENTRYPOINT ["techo"]
CMD ["serve"]
