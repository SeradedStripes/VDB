# Docker

This folder contains the Dockerfile for the VDB server image.
The image expects the statically linked binary at `dist/VDB` in the repository root build context.
Build the binary first by running `just build-oci` from the repository root.
Build the image by running `docker build -f docker/VDB/Dockerfile -t vdb .` from the repository root.
Run the image with a password of 16 to 64 characters provided through `VDB_PASSWORD`.
Replace `docker` with `nerdctl` to use nerdctl instead.
The image ships a `HEALTHCHECK` that runs `/usr/local/bin/VDB --healthcheck`.

```bash
docker run --rm -e VDB_PASSWORD='replace-with-a-16-to-64-character-password' -p 7680:7680 -v vdb-data:/var/lib/vdb vdb
```

The image defaults `VDB_DATA_DIR` to `/var/lib/vdb`.
The image defaults `VDB_LISTEN_ADDR` to `0.0.0.0:7680`.
The image exposes port `7680`.
The image declares `/var/lib/vdb` as a volume for database files.
Optional compaction settings can be passed through `VDB_MAX_WAL_RECORDS` and `VDB_MAX_WAL_BYTES`.

VDB is intended for private or trusted networks only.
The password is sent inside the framed TCP protocol and is not encrypted by the server itself.
Do not expose VDB directly to the public internet.

## Healthchecks

`VDB --healthcheck` connects to `VDB_LISTEN_ADDR`, performs a protocol version handshake, and, when `VDB_PASSWORD` is set, authenticates and sends `PING`.
It exits 0 when the server answers and 1 otherwise, printing the reason on stderr.
Compose platforms can gate traffic on this probe with `depends_on` health conditions or `condition: service_healthy`.
When only `VDB_PASSWORD_HASH` is configured, the probe still verifies the listener and protocol version but skips the authenticated ping.

## Zero-downtime deployments with compose

VDB is a single-writer database.
The data directory is protected by a filesystem lock, so only one container can serve it at a time.
Deployment platforms that run the old and new container side by side must follow the handoff order below.

1. Configure the new container with `VDB_LOCK_TIMEOUT_MS` (for example `60000`).
2. Start the new container.
   It waits for the data directory lock and only starts listening after it is acquired.
3. The platform sends `SIGTERM` to the old container (compose does this on recreate).
   The old process stops accepting, drains in-flight connections (up to 10 seconds), checkpoints, and releases the lock.
4. The new container acquires the lock, starts listening, and becomes healthy.
5. The reverse proxy (for example Traefik) routes to the new container once its healthcheck passes.

Set `stop_grace_period` in compose above the drain time plus checkpoint time, for example `30s`.
Do not configure a platform that refuses to stop the old container until the new one is healthy: the new container cannot become healthy before the old one releases the lock.
Platforms that require both containers to serve traffic simultaneously need read replicas, which belong to the future replication milestone.

During the handoff there is a short window where no container is listening.
Connections attempted in that window are refused by the kernel.
Keep the handoff window short, and use the proxy's retry configuration to absorb it.

## Two containers writing at once

Set `VDB_MULTI_WRITER=true` on both containers to let them serve the same data volume simultaneously.
Each container keeps its own listener and serves traffic while writing to the shared WAL.
Writes from each container become visible to the other before its next statement.
The proxy can then drain traffic from the old container to the new one gradually, as Cairn does, without stopping either.
Constraints such as unique keys are enforced across both writers because each statement runs against fully caught-up state.

Requirements and limits:

- Every container sharing the volume must use multi-writer mode.
- Checkpoints, compaction, backups, restores, and explicit transactions are rejected in this mode.
- The WAL grows until all containers stop, after which a single-writer start compacts it.
- Long queries hold the shared write lock, so keep statements short in this mode.
