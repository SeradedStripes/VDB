FROM alpine:3.25.0

RUN mkdir -p /var/lib/vdb

COPY dist/VDB /usr/local/bin/VDB

RUN chmod 0755 /usr/local/bin/VDB

ENV VDB_DATA_DIR=/var/lib/vdb
ENV VDB_LISTEN_ADDR=0.0.0.0:7680

EXPOSE 7680
VOLUME ["/var/lib/vdb"]
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
	CMD ["/usr/local/bin/VDB", "--healthcheck"]
ENTRYPOINT ["/usr/local/bin/VDB"]
