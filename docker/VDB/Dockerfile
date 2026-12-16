FROM alpine:3.25.0

COPY dist/VDB /usr/local/bin/VDB

RUN chmod 0755 /usr/local/bin/VDB

ENTRYPOINT ["/usr/local/bin/VDB"]
