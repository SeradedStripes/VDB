module lifecycle

import concurrency
import maintenance
import planner
import recovery
import sync
import vql

// An owned database session bound to one directory.
// Sessions must be obtained from open or open_with_registry.
// Execution, checkpoint, and close are serialized by the session lock.
pub struct Session {
pub:
	dir string
pub mut:
	db          planner.Database
	wal_records int
	opened      bool
	exec_lock   &sync.Mutex              = unsafe { nil }
	registry    &concurrency.DirRegistry = unsafe { nil }
}

fn require_open(s Session) ! {
	if !s.opened {
		return error('session is not open')
	}
}

// Opens a database directory with its own single-session registry.
// Use open_with_registry when several sessions must share one registry.
pub fn open(dir string) !Session {
	mut registry := concurrency.new_registry()
	return open_with_registry(dir, mut registry)
}

// Opens a database directory and recovers its state.
// Opening a directory already registered in the given registry is an error.
// A failed recovery releases the directory registration again.
pub fn open_with_registry(dir string, mut registry &concurrency.DirRegistry) !Session {
	if dir.len == 0 {
		return error('database directory must not be empty')
	}
	if !registry.try_acquire(dir) {
		return error('database ${dir} is already open')
	}
	result := recovery.open(dir) or {
		registry.release(dir)
		return error(err.msg())
	}
	return Session{
		dir:         dir
		db:          result.db
		wal_records: result.wal_records
		opened:      true
		exec_lock:   concurrency.new_mutex()
		registry:    registry
	}
}

// Executes a parsed program against the session database.
// Concurrent executions, checkpoints, and close are serialized by the session lock.
pub fn execute(mut s Session, program vql.Program) ![]planner.QueryResult {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	res := recovery.execute(mut s.db, s.dir, program, s.wal_records)!
	s.wal_records = res.wal_records
	return res.outcomes
}

// Parses and executes VQL text against the session database.
pub fn execute_text(mut s Session, input string) ![]planner.QueryResult {
	program := vql.parse(input)!
	return execute(mut s, program)!
}

// Writes a snapshot reflecting every WAL record applied so far.
pub fn checkpoint(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	recovery.checkpoint(s.db, s.dir, s.wal_records)!
}

// Checkpoints the database and releases the session.
// Closing an already closed session is an error.
// A failed checkpoint leaves the session open so the caller can retry.
pub fn close(mut s Session) ! {
	if !s.opened {
		return error('session already closed')
	}
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	recovery.checkpoint(s.db, s.dir, s.wal_records)!
	s.opened = false
	s.registry.release(s.dir)
}

// Compacts the WAL by writing a full checkpoint and clearing the WAL.
// The session lock is held for the whole operation.
// On success the session WAL record count resets to 0.
pub fn compact(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	s.wal_records = recovery.compact(s.db, s.dir, s.wal_records)!
}

// Reports whether the session meets the given compaction policy.
pub fn should_compact(s Session, policy maintenance.CheckpointPolicy) bool {
	if !s.opened {
		return false
	}
	return maintenance.should_compact(s.wal_records, maintenance.wal_size(s.dir), policy)
}

// Compacts the session when the policy thresholds are met.
// Returns true when compaction ran.
pub fn compact_if_needed(mut s Session, policy maintenance.CheckpointPolicy) !bool {
	if !should_compact(s, policy) {
		return false
	}
	compact(mut s)!
	return true
}
