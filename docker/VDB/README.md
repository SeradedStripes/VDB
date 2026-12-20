# Docker

This folder contains the Dockerfile for the VDB server image.
The image expects the statically linked binary at `dist/VDB` in the repository root build context.
Build the binary first by running `just build-oci` from the repository root.
Build the image by running `docker build -f docker/VDB/Dockerfile -t vdb .` from the repository root.
Run the image with a password of 16 to 64 characters provided through `VDB_PASSWORD`.
Replace `docker` with `nerdctl` to use nerdctl instead.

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
