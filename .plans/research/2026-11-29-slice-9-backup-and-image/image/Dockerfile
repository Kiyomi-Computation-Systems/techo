# Spike 9b, option A's last layer: what `guix pack -f docker` cannot say.
# The packed image has no shell and no coreutils, so nothing here RUNs: an
# empty directory, copied with its owner, makes /data.
#   docker build -t techo-spike:guix-final build/spike-9/image/a-final
FROM techo-spike:guix
COPY --chown=10001:10001 data /data
ENV TECHO_DB_PATH=/data/techo.db \
    CHEZ_HTTP_HOST=0.0.0.0 \
    CHEZ_HTTP_PORT=8080
VOLUME /data
EXPOSE 8080
USER 10001:10001
CMD ["serve"]
