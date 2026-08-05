FROM alpine:3.20

RUN apk add --no-cache \
        bash \
        bind-tools \
        ca-certificates \
        iproute2 \
        iptables \
        procps-ng \
        qbittorrent-nox \
        wireguard-tools

COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/healthcheck.sh /usr/local/bin/healthcheck.sh

RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh

VOLUME ["/config", "/downloads"]

EXPOSE 8080
EXPOSE 6881
EXPOSE 6881/udp

HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
