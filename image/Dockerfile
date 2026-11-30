# The image's last layer: what `guix pack -f docker` cannot say. `make
# image` builds it from build/image/layer, which holds this file and two
# empty directories, data and backups.
#
# The pack, techo-pack:latest, holds techo and tini, linked at /bin, and no
# shell at /bin/sh: so nothing here RUNs. An empty directory, copied with
# its owner, makes each of /data and /backups (a fresh named volume mounted
# on one takes its owner from it).
FROM techo-pack:latest

ARG REVISION
ARG VERSION
LABEL org.opencontainers.image.revision=$REVISION \
      org.opencontainers.image.source=https://github.com/Kiyomi-Computation-Systems/techo \
      org.opencontainers.image.version=$VERSION

COPY --chown=10001:10001 data /data
COPY --chown=10001:10001 backups /backups

ENV TECHO_DB_PATH=/data/techo.db \
    CHEZ_HTTP_HOST=0.0.0.0 \
    CHEZ_HTTP_PORT=8080
VOLUME /data
EXPOSE 8080
USER 10001:10001

# tini forwards a stop to techo even in its first milliseconds, before
# techo has its own handler. -s: under `docker run --init` it is no longer
# PID 1, and it then reaps as a subreaper instead of warning.
ENTRYPOINT ["/bin/tini", "-s", "--", "/bin/techo"]
CMD ["serve"]

# `techo health` asks the server's /health (no database). Its own timeout
# is 3 s; Docker's must be longer.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["/bin/techo", "health"]
