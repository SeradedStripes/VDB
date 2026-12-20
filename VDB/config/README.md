# Configuration

VDB reads runtime settings from environment variables.
Exactly one of `VDB_PASSWORD` or `VDB_PASSWORD_HASH` is required.
`VDB_PASSWORD` must be 16 to 64 characters.
`VDB_PASSWORD_HASH` is a `pbkdf2-sha256` hash in the form `pbkdf2-sha256:<iterations>:<salt hex>:<key hex>` and keeps the plaintext password out of the environment.

| Environment variable | Default | Description |
| --- | --- | --- |
| `VDB_PASSWORD` | one of these is required | Connection password of 16 to 64 characters |
| `VDB_PASSWORD_HASH` | one of these is required | PBKDF2-SHA256 password hash instead of a plaintext password |
| `VDB_DATA_DIR` | `./vdb_data` | Database directory |
| `VDB_LISTEN_ADDR` | `127.0.0.1:7680` | TCP listen address |
| `VDB_MAX_WAL_RECORDS` | `0` | WAL record count that triggers compaction when set |
| `VDB_MAX_WAL_BYTES` | `0` | WAL byte size that triggers compaction when set |

Run VDB from source from the repository root.

```bash
export VDB_PASSWORD='replace-with-a-16-to-64-character-password'
export VDB_DATA_DIR='./vdb_data'
export VDB_LISTEN_ADDR='127.0.0.1:7680'
just run
```

VDB is intended for private or trusted networks only.
Do not expose VDB directly to the public internet.
