module lifecycle

import backup
import concurrency
import maintenance
import os
import planner
import recovery
import sync
import transactions
import vdb
import vql
import wal
import time

// An owned database session bound to one directory.
// Sessions must be obtained from open, open_with_registry, or open_shared.
// Read-only programs share the session lock so concurrent queries run in parallel.
// Mutating programs, checkpoint, and close take the lock exclusively.
// A filesystem lock on the directory prevents incompatible access from other processes.
// Single-writer sessions hold an exclusive lock.
// Shared sessions hold a shared lock and serialize writes through the WAL lock.
pub struct Session {
pub:
	dir string
pub mut:
	db            planner.Database
	wal_records   int
	opened        bool
	read_only     bool
	shared        bool
	shared_cursor recovery.SharedCursor
	exec_lock     &sync.RwMutex             = unsafe { nil }
	registry      &concurrency.DirRegistry  = unsafe { nil }
	tx            &transactions.Transaction = unsafe { nil }
	dir_lock      &concurrency.FileGuard    = unsafe { nil }
	presence_id   string
	presence      &concurrency.FileGuard = unsafe { nil }
}

// The sidecar lock file name inside a database directory.
pub const lock_filename = '.lock'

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
	return open_with_lock_timeout(dir, mut registry, 0)
}

// Opens a database directory, waiting up to lock_timeout_ms for a cross-process lock.
// A zero timeout fails immediately when another process holds the directory.
// Waiting is intended for deployments where a new process starts before the old one exits.
pub fn open_with_lock_timeout(dir string, mut registry &concurrency.DirRegistry, lock_timeout_ms int) !Session {
	if dir.len == 0 {
		return error('database directory must not be empty')
	}
	if !registry.try_acquire(dir) {
		return error('database ${dir} is already open')
	}
	os.mkdir_all(dir, mode: 0o700) or {
		registry.release(dir)
		return error('cannot create database directory ${dir}: ${err.msg()}')
	}
	mut dir_lock := concurrency.acquire_file_lock(os.join_path(dir, lock_filename), true, lock_timeout_ms) or {
		registry.release(dir)
		return error('database ${dir} is already open')
	}
	result := recovery.open(dir) or {
		concurrency.release_file_lock(mut dir_lock)
		registry.release(dir)
		return error(err.msg())
	}
	return Session{
		dir:         dir
		db:          result.db
		wal_records: result.wal_records
		opened:      true
		exec_lock:   concurrency.new_rw_mutex()
		registry:    registry
		dir_lock:    dir_lock
	}
}

// Opens a database directory for multi-writer mode.
// The session holds a shared directory lock, so several processes can open it together.
// A single-writer session holding the exclusive lock blocks this.
// Writes are serialized through the shared WAL lock, and no checkpoint or compaction runs.
pub fn open_shared(dir string) !Session {
	return open_shared_with_timeout(dir, 0)
}

// Opens a database directory for multi-writer mode, waiting up to lock_timeout_ms.
// Each instance publishes a locked presence file so others can detect it.
// The maintenance lock is held during recovery so a half-compacted directory is never read.
pub fn open_shared_with_timeout(dir string, lock_timeout_ms int) !Session {
	if dir.len == 0 {
		return error('database directory must not be empty')
	}
	os.mkdir_all(dir, mode: 0o700) or {
		return error('cannot create database directory ${dir}: ${err.msg()}')
	}
	mut dir_lock := concurrency.acquire_file_lock(os.join_path(dir, lock_filename), false, lock_timeout_ms) or {
		return error('database ${dir} is open in single-writer mode')
	}
	// The maintenance lock is only ever held briefly, so opening waits well past a transient holder.
	mut maint_lock := concurrency.acquire_file_lock(os.join_path(dir, vdb.maintenance_lock_filename), true, 60000) or {
		concurrency.release_file_lock(mut dir_lock)
		return error(err.msg())
	}
	presence_id := '${os.getpid()}-${time.now().unix_nano()}'
	mut presence := concurrency.acquire_file_lock(os.join_path(dir, vdb.presence_prefix + presence_id), true, 0) or {
		concurrency.release_file_lock(mut maint_lock)
		concurrency.release_file_lock(mut dir_lock)
		return error(err.msg())
	}
	concurrency.release_file_lock(mut maint_lock)
	result := recovery.open_shared(dir) or {
		concurrency.release_file_lock(mut presence)
		os.rm(os.join_path(dir, vdb.presence_prefix + presence_id)) or {}
		concurrency.release_file_lock(mut dir_lock)
		return error(err.msg())
	}
	return Session{
		dir:           dir
		db:            result.db
		opened:        true
		shared:        true
		shared_cursor: recovery.SharedCursor{
			pos: result.cursor
		}
		exec_lock:     concurrency.new_rw_mutex()
		registry:      concurrency.new_registry()
		dir_lock:      dir_lock
		presence_id:   presence_id
		presence:      presence
	}
}

// Returns a deep snapshot clone of the committed session database.
// The clone reads the committed database, so it runs under the shared side of the session lock.
pub fn snapshot_database(mut s Session) !planner.Database {
	require_open(s)!
	s.exec_lock.rlock()
	defer {
		s.exec_lock.runlock()
	}
	return planner.clone_database(s.db)
}

// Applies an external snapshot-isolated transaction to the session database.
// Write-set conflicts abort the transaction without applying it.
// On success the merged database is checkpointed before it becomes the session database.
pub fn apply_transaction(mut s Session, mut txn &transactions.Transaction) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.has_transaction() {
		return error('session transaction already active')
	}
	transactions.validate_commit(txn, s.db) or {
		transactions.rollback(mut txn)
		return error(err.msg())
	}
	mut candidate := planner.clone_database(s.db)
	transactions.commit(mut txn, mut candidate)!
	recovery.checkpoint(candidate, s.dir, s.wal_records)!
	s.db = candidate
}

fn is_read_only_statement(stmt vql.Statement) bool {
	return stmt is vql.Query || stmt is vql.Describe
}

// Executes a parsed program against the session database.
// Programs of only queries and describes share the session lock when no transaction is active and the session is not shared.
// Mutating programs, shared sessions, checkpoints, and close serialize exclusively.
// A read-only session rejects any mutating statement before execution.
pub fn execute(mut s Session, program vql.Program) ![]planner.QueryResult {
	require_open(s)!
	if s.read_only {
		for stmt in program.statements {
			if !is_read_only_statement(stmt) {
				return error('database is read-only')
			}
		}
	}
	mut read_only_program := true
	for stmt in program.statements {
		if !is_read_only_statement(stmt) {
			read_only_program = false
		}
	}
	use_read_lock := read_only_program && !s.shared && (s.tx == unsafe { nil } || !s.tx.is_active())
	if use_read_lock {
		s.exec_lock.rlock()
	} else {
		s.exec_lock.lock()
	}
	defer {
		if use_read_lock {
			s.exec_lock.runlock()
		} else {
			s.exec_lock.unlock()
		}
	}
	if s.shared {
		if s.tx != unsafe { nil } && s.tx.is_active() {
			return error('explicit transactions are not supported in multi-writer mode')
		}
		shared_res := recovery.execute_shared(mut s.db, s.dir, program, mut s.shared_cursor)!
		return shared_res.outcomes
	}
	if s.tx != unsafe { nil } && s.tx.is_active() {
		return transactions.execute(mut s.tx, program)!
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
// An active explicit transaction is not included in the snapshot.
pub fn checkpoint(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.shared {
		return error('checkpoint is not allowed in multi-writer mode')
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
	if s.shared {
		s.tx = unsafe { nil }
		s.opened = false
		if s.presence != unsafe { nil } {
			concurrency.release_file_lock(mut s.presence)
			os.rm(os.join_path(s.dir, vdb.presence_prefix + s.presence_id)) or {}
		}
		concurrency.release_file_lock(mut s.dir_lock)
		return
	}
	recovery.checkpoint(s.db, s.dir, s.wal_records)!
	s.tx = unsafe { nil }
	s.opened = false
	concurrency.release_file_lock(mut s.dir_lock)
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
	if s.shared {
		return error('compaction is not allowed in multi-writer mode')
	}
	s.wal_records = recovery.compact(s.db, s.dir, s.wal_records)!
}

// Reports whether the session meets the given compaction policy.
// The WAL file size is only read when a byte threshold is configured.
pub fn should_compact(s Session, policy maintenance.CheckpointPolicy) bool {
	if !s.opened || s.shared {
		return false
	}
	mut wal_bytes := u64(0)
	if policy.max_wal_bytes > 0 {
		wal_bytes = maintenance.wal_size(s.dir)
	}
	return maintenance.should_compact(s.wal_records, wal_bytes, policy)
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

// Reports whether an explicit transaction is currently active.
pub fn (s Session) has_transaction() bool {
	return s.tx != unsafe { nil } && s.tx.is_active()
}

// Begins an explicit snapshot-isolated transaction on this session.
// Subsequent executions run against the transaction working database only.
pub fn begin_transaction(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.has_transaction() {
		return error('transaction already active')
	}
	s.tx = transactions.begin(s.db)
}

// Commits the active explicit transaction.
// Write-set table versions are validated against the committed database.
// On success the working write set is checkpointed before it is applied.
// On conflict the transaction is aborted and discarded.
pub fn commit_transaction(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if !s.has_transaction() {
		return error('no active transaction')
	}
	mut txn := s.tx
	transactions.validate_commit(txn, s.db) or {
		s.tx = unsafe { nil }
		return error(err.msg())
	}
	recovery.checkpoint(txn.working, s.dir, s.wal_records)!
	transactions.commit(mut txn, mut s.db)!
	s.tx = unsafe { nil }
}

// Rolls back and discards the active explicit transaction.
pub fn rollback_transaction(mut s Session) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if !s.has_transaction() {
		return error('no active transaction')
	}
	transactions.rollback(mut s.tx)
	s.tx = unsafe { nil }
}

// Creates a verified backup artifact from the committed session database.
// An active explicit transaction is not included in the backup.
pub fn create_backup(mut s Session, backup_path string) !backup.BackupInfo {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.shared {
		return error('backup is not allowed in multi-writer mode')
	}
	return backup.create(s.db, s.dir, s.wal_records, backup_path)
}

// Restores a verified backup artifact into the session directory and reloads the session database.
// Restoring while an explicit transaction is active is rejected.
// Callers should quiesce other writers before restoring.
pub fn restore(mut s Session, backup_path string) !backup.RestoreInfo {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.shared {
		return error('restore is not allowed in multi-writer mode')
	}
	if s.has_transaction() {
		return error('cannot restore during an active transaction')
	}
	info := backup.restore(backup_path, s.dir)!
	recovered := recovery.open(s.dir)!
	s.db = recovered.db
	s.wal_records = recovered.wal_records
	return info
}

// Attempts to compact the WAL when this is the only live multi-writer instance.
// Presence files locked by live instances block compaction.
// Stale presence files left by dead instances are removed.
// The maintenance lock excludes openers and is held for the whole operation.
// Returns true when the WAL was compacted.
pub fn try_solo_compact(mut s Session) bool {
	if !s.opened || !s.shared {
		return false
	}
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	mut maint_lock := concurrency.acquire_file_lock(os.join_path(s.dir, vdb.maintenance_lock_filename), true, 0) or {
		return false
	}
	mut alone := true
	entries := os.ls(s.dir) or { []string{} }
	for entry in entries {
		if !entry.starts_with(vdb.presence_prefix) {
			continue
		}
		if entry == vdb.presence_prefix + s.presence_id {
			continue
		}
		path := os.join_path(s.dir, entry)
		mut other := concurrency.acquire_file_lock(path, true, 0) or {
			alone = false
			continue
		}
		concurrency.release_file_lock(mut other)
		os.rm(path) or {}
	}
	if !alone {
		concurrency.release_file_lock(mut maint_lock)
		return false
	}
	records := wal.read_records(s.dir) or {
		concurrency.release_file_lock(mut maint_lock)
		return false
	}
	if records.payloads.len == 0 && records.total_bytes == 0 {
		concurrency.release_file_lock(mut maint_lock)
		return false
	}
	recovery.compact(s.db, s.dir, records.payloads.len) or {
		concurrency.release_file_lock(mut maint_lock)
		return false
	}
	s.shared_cursor = recovery.SharedCursor{ pos: 0 }
	concurrency.release_file_lock(mut maint_lock)
	return true
}

// Applies statements replicated from a leader to the session database.
// Each statement is trial-executed, appended to the local WAL, and then applied.
// The session read-only flag does not block replication.
// The local WAL is compacted after many replicated records to bound its size.
pub fn apply_replicated(mut s Session, statements []string) ! {
	require_open(s)!
	s.exec_lock.lock()
	defer {
		s.exec_lock.unlock()
	}
	if s.shared {
		return error('replication is not supported in multi-writer mode')
	}
	for text in statements {
		program := vql.parse(text)!
		mut trial := planner.clone_database(s.db)
		planner.execute(mut trial, program)!
		wal.append(s.dir, text)!
		s.wal_records++
		planner.execute(mut s.db, program)!
	}
	if s.wal_records > 1000 {
		s.wal_records = recovery.compact(s.db, s.dir, s.wal_records)!
	}
}
