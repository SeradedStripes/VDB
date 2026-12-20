module maintenance

import os
import planner
import recovery
import wal
import vdb

// Policy controlling when WAL compaction should run.
// A zero value for a field disables that threshold.
pub struct CheckpointPolicy {
pub:
	max_wal_records int
	max_wal_bytes   u64
}

// Reports whether the policy thresholds indicate compaction is needed.
pub fn should_compact(wal_records int, wal_bytes u64, policy CheckpointPolicy) bool {
	if policy.max_wal_records > 0 && wal_records >= policy.max_wal_records {
		return true
	}
	if policy.max_wal_bytes > 0 && wal_bytes >= policy.max_wal_bytes {
		return true
	}
	return false
}

// Returns the current WAL size in bytes for a database directory.
pub fn wal_size(dir string) u64 {
	return wal.file_size(dir)
}

// Compacts a database directory by checkpointing and clearing the WAL.
// Returns the new WAL record count, which is always 0 on success.
pub fn compact(db planner.Database, dir string, wal_records int) !int {
	return recovery.compact(db, dir, wal_records)
}

// Removes WAL and snapshot files from a directory when they exist.
// This is intended for controlled local cleanup, not normal runtime operation.
pub fn remove_durable_files(dir string) ! {
	snapshot := os.join_path(dir, vdb.snapshot_filename)
	if os.exists(snapshot) {
		os.rm(snapshot)!
	}
	wal_path := os.join_path(dir, wal.wal_filename)
	if os.exists(wal_path) {
		os.rm(wal_path)!
	}
}
