module vdb

// Project-wide constants that are expected to change over time.
// Modules should read shared values from here instead of duplicating literals.

// The current VDB release version.
// The release script keeps this value in sync with v.mod.
pub const version = '0.0.1'

// The application name used in diagnostics and user-facing identification.
pub const app_name = 'VDB'

// The minimum permitted password length in characters.
pub const password_min_len = 16

// The maximum permitted password length in characters.
pub const password_max_len = 64

// The default database directory used when no directory is configured.
pub const default_data_dir = './vdb_data'

// The default TCP listen address used when no address is configured.
pub const default_listen_addr = '127.0.0.1:7680'

// The snapshot file name inside a database directory.
pub const snapshot_filename = 'data.snapshot'

// The temporary snapshot file name used during atomic snapshot writes.
pub const snapshot_tmp_filename = 'data.snapshot.tmp'

// The write-ahead log file name inside a database directory.
pub const wal_filename = 'data.wal'

// The current client/server protocol version.
pub const protocol_version = 1

// The default milliseconds to wait for in-flight connections during shutdown.
pub const default_drain_timeout_ms = 30000

// The file name prefix of per-instance presence files in multi-writer mode.
pub const presence_prefix = 'data.presence.'

// The file name of the maintenance lock coordinating multi-writer compaction.
pub const maintenance_lock_filename = 'data.maint.lock'

// Replication commands served over the framed protocol.
pub const repl_info_cmd = 'REPL.INFO'
pub const repl_snapshot_cmd = 'REPL.SNAPSHOT'
pub const repl_records_cmd = 'REPL.RECORDS'

// The snapshot chunk size in bytes for replication transfer.
pub const repl_snapshot_chunk = 65536
