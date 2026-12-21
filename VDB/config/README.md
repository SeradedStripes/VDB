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
| `VDB_LOCK_TIMEOUT_MS` | `0` | Milliseconds to wait for the data directory lock held by another process |
| `VDB_MULTI_WRITER` | `false` | `true` makes every instance open the directory in shared multi-writer mode |
| `VDB_DRAIN_TIMEOUT_MS` | `30000` | Milliseconds to wait for in-flight connections on shutdown; `0` waits indefinitely |
| `VDB_REPLICA_UPSTREAM` | unset | `host:port` of a leader to replicate from; makes this instance a read-only follower |
| `VDB_CONFIG` | unset | Path to a config file whose entries override the environment |

## Config file

When `VDB_CONFIG` is set, VDB reads a `key = value` file.
Blank lines and lines starting with `#` are ignored.
File entries override environment variables with the same setting.
Unknown keys are rejected.
The recognised keys are `data_dir`, `listen_addr`, `password`, `password_hash`, `max_wal_records`, and `max_wal_bytes`.

```text
# vdb.conf
listen_addr = 0.0.0.0:7680
max_wal_records = 1000
```

## Zero-downtime handoff

A database directory is protected by a filesystem lock.
Only one process can hold it at a time.
For a rolling restart, start the new process first with `VDB_LOCK_TIMEOUT_MS` set (for example `30000`).
The new process waits for the lock while the old process drains.
Send `SIGTERM` to the old process: it stops accepting, drains in-flight connections (up to 10 seconds), checkpoints, and releases the lock.
The waiting process then acquires the lock and starts serving.
Connections already accepted by the old process finish normally; new connections during the gap queue in the kernel backlog only while a listener is open, so keep the handoff gap short.

## Multi-writer mode

`VDB_MULTI_WRITER=true` lets several processes serve the same database directory at once.
Every process holds a shared directory lock, and writes are serialized through an exclusive lock on the shared WAL.
Before executing a statement, each process applies the records other writers appended since it last ran.
Constraint checks therefore see every committed change, and a conflicting write fails without touching the WAL.
Every instance sharing a directory must run in multi-writer mode.
Single-writer and multi-writer processes cannot share a directory.
Checkpointing, compaction, backup, restore, and explicit transactions are rejected in multi-writer mode.
The WAL grows while several instances run.
When the last instance detects it is alone, it compacts the WAL automatically.
Detection uses per-instance presence files locked with flock, so no clocks or heartbeats are involved.
This mode exists for progressive drains where both containers serve traffic during a deploy.

## Replication

Setting `VDB_REPLICA_UPSTREAM` to a leader address turns this instance into a follower.
The follower connects to the leader, copies a full snapshot, then tails the leader WAL.
Replicated statements are applied and written to the follower's own WAL.
Follower clients can run queries and describe but every mutating statement is rejected as read-only.
`VDB_PASSWORD` authenticates to the leader, so leader and follower must share it.
Every reconnect resynchronizes the full snapshot because leader WAL offsets change after compaction.
Replication requires single-writer mode and is rejected in multi-writer mode.

## Hot reload

Sending `SIGHUP` to a running VDB process re-reads the configuration.
A changed `listen_addr` rebinds the listener without dropping existing connections.
A failed rebind keeps the old listener serving.
Changed credentials apply to new connections only.
A changed compaction policy applies to subsequent requests.
Changing `data_dir` at runtime is rejected.

Run VDB from source from the repository root.

```bash
export VDB_PASSWORD='replace-with-a-16-to-64-character-password'
export VDB_DATA_DIR='./vdb_data'
export VDB_LISTEN_ADDR='127.0.0.1:7680'
just run
```

VDB is intended for private or trusted networks only.
Do not expose VDB directly to the public internet.
