module lifecycle

import planner
import recovery
import vql

// An owned database session bound to one directory.
// The caller must ensure only one session is open for a directory at a time.
// Single-open enforcement arrives with the concurrency milestone.
pub struct Session {
pub:
	dir string
pub mut:
	db          planner.Database
	wal_records int
	opened      bool
}

fn require_open(s Session) ! {
	if !s.opened {
		return error('session is not open')
	}
}

// Opens a database directory and recovers its state.
pub fn open(dir string) !Session {
	if dir.len == 0 {
		return error('database directory must not be empty')
	}
	result := recovery.open(dir)!
	return Session{
		dir:         dir
		db:          result.db
		wal_records: result.wal_records
		opened:      true
	}
}

// Executes a parsed program against the session database.
pub fn execute(mut s Session, program vql.Program) ![]planner.QueryResult {
	require_open(s)!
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
	recovery.checkpoint(s.db, s.dir, s.wal_records)!
}

// Checkpoints the database and releases the session.
// Closing an already closed session is an error.
// A failed checkpoint leaves the session open so the caller can retry.
pub fn close(mut s Session) ! {
	if !s.opened {
		return error('session already closed')
	}
	recovery.checkpoint(s.db, s.dir, s.wal_records)!
	s.opened = false
}
