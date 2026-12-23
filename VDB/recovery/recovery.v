module recovery

import os
import planner
import storage
import validation
import vql
import wal

// A recovered database plus the number of valid WAL records it reflects.
pub struct OpenResult {
pub:
	db          planner.Database
	wal_records int
}

// The outcome of a durable execution plus the updated WAL record count.
pub struct ExecResult {
pub:
	outcomes    []planner.QueryResult
	wal_records int
}

fn catalog_of(db planner.Database) map[string][]vql.ColumnDef {
	mut catalog := map[string][]vql.ColumnDef{}
	for name, table in db.tables {
		catalog[name] = table.columns
	}
	return catalog
}

fn is_mutating(stmt vql.Statement) bool {
	if stmt is vql.Query {
		return false
	}
	if stmt is vql.Describe {
		return false
	}
	return true
}

// Recovers a database from a snapshot and WAL replay in a directory.
// The valid WAL prefix is replayed after the records the snapshot already reflects.
// A torn or corrupt WAL tail is truncated after successful replay.
// If the snapshot reflects records but the WAL is empty, the snapshot is accepted as a completed compaction and the WAL count resets to zero.
pub fn open(dir string) !OpenResult {
	info := storage.load_with_info(dir)!
	records := wal.read_records(dir)!
	mut wal_records := records.payloads.len
	if info.wal_records_applied > records.payloads.len {
		if records.payloads.len == 0 {
			wal_records = 0
		} else {
			return error('corrupt wal: snapshot reflects ${info.wal_records_applied} records but wal holds ${records.payloads.len}')
		}
	}
	mut db := info.db
	if wal_records > 0 {
		for payload in records.payloads[info.wal_records_applied..] {
			replayed := vql.parse(payload)!
			planner.execute(mut db, replayed)!
		}
	}
	if records.valid_bytes < records.total_bytes {
		wal.truncate(dir, records.valid_bytes)!
	}
	return OpenResult{
		db:          db
		wal_records: wal_records
	}
}

// A recovered shared-log database plus the WAL byte cursor it reflects.
pub struct SharedOpenResult {
pub:
	db     planner.Database
	cursor int
}

// A mutable WAL byte cursor shared with a caller.
// It advances even when the executed program fails, so applied records are never replayed twice.
pub struct SharedCursor {
pub mut:
	pos int
}

// The outcome of a shared-log execution.
pub struct SharedExecResult {
pub:
	outcomes []planner.QueryResult
}

// Recovers a database for multi-writer mode.
// The whole valid WAL is replayed under the shared WAL lock.
// The returned cursor is the WAL byte length already applied.
pub fn open_shared(dir string) !SharedOpenResult {
	mut guard := wal.lock(dir)!
	defer {
		wal.unlock(mut guard)
	}
	info := storage.load_with_info(dir)!
	records := wal.read_records(dir)!
	mut wal_records := records.payloads.len
	if info.wal_records_applied > records.payloads.len {
		if records.payloads.len == 0 {
			wal_records = 0
		} else {
			return error('corrupt wal: snapshot reflects ${info.wal_records_applied} records but wal holds ${records.payloads.len}')
		}
	}
	mut db := info.db
	if wal_records > 0 {
		for payload in records.payloads[info.wal_records_applied..] {
			replayed := vql.parse(payload)!
			planner.execute(mut db, replayed)!
		}
	}
	if records.valid_bytes < records.total_bytes {
		wal.truncate(dir, records.valid_bytes)!
	}
	return SharedOpenResult{
		db:     db
		cursor: records.valid_bytes
	}
}

// Executes a program against a shared-log database directory.
// The whole operation runs under the shared WAL lock, so statements from all writers are serialized.
// Records appended by other writers since the cursor are applied first.
// A torn WAL tail is truncated before new records are appended.
// Each mutating statement is preflighted or trial-executed before it is logged.
pub fn execute_shared(mut db planner.Database, dir string, program vql.Program, mut cursor SharedCursor) !SharedExecResult {
	mut guard := wal.lock(dir)!
	defer {
		wal.unlock(mut guard)
	}
	tail := wal.read_tail(dir, cursor.pos)!
	for payload in tail.payloads {
		foreign := vql.parse(payload)!
		planner.execute(mut db, foreign)!
	}
	if tail.valid_end < tail.total {
		wal.truncate(dir, tail.valid_end)!
	}
	cursor.pos = tail.valid_end
	validation.validate_with_indexes(program, catalog_of(db), planner.index_specs(db))!
	mut has_mutation := false
	for stmt in program.statements {
		if is_mutating(stmt) {
			has_mutation = true
		}
	}
	if has_mutation {
		mut handled := false
		if program.statements.len == 1 {
			handled = planner.preflight_statement(db, program.statements[0])!
		}
		if !handled {
			mut trial := planner.clone_database(db)
			for stmt in program.statements {
				single := vql.Program{
					statements: [stmt]
				}
				planner.execute(mut trial, single)!
			}
		}
	}
	mut outcomes := []planner.QueryResult{}
	for stmt in program.statements {
		single := vql.Program{
			statements: [stmt]
		}
		if is_mutating(stmt) {
			wal.append(dir, vql.statement_to_vql(stmt))!
		}
		outcomes << planner.execute_prevalidated(mut db, single)!
	}
	wal_path := os.join_path(dir, wal.wal_filename)
	cursor.pos = int(os.file_size(wal_path))
	return SharedExecResult{
		outcomes: outcomes
	}
}

// Executes a program durably against a database directory.
// The program is validated before anything is logged or applied.
// Single insert, update, and delete statements are preflighted in place before logging.
// Other mutating programs are trial-executed on a cloned database before logging.
// A statement that fails preflight or trial execution is neither logged nor applied.
// Each mutating statement is appended to the WAL before it is applied for real.
// Read-only statements are applied without logging and their outcomes are returned.
// A transaction block is logged as one record before the block is applied.
// The result carries the updated WAL record count for the caller to thread through later calls.
pub fn execute(mut db planner.Database, dir string, program vql.Program, wal_records int) !ExecResult {
	validation.validate_with_indexes(program, catalog_of(db), planner.index_specs(db))!
	mut outcomes := []planner.QueryResult{}
	mut count := wal_records
	mut has_mutation := false
	for stmt in program.statements {
		if is_mutating(stmt) {
			has_mutation = true
		}
	}
	if has_mutation {
		mut handled := false
		if program.statements.len == 1 {
			handled = planner.preflight_statement(db, program.statements[0])!
		}
		if !handled {
			mut trial := planner.clone_database(db)
			for stmt in program.statements {
				single := vql.Program{
					statements: [stmt]
				}
				planner.execute(mut trial, single)!
			}
		}
	}
	for stmt in program.statements {
		single := vql.Program{
			statements: [stmt]
		}
		if is_mutating(stmt) {
			wal.append(dir, vql.statement_to_vql(stmt))!
			count++
		}
		stmt_outcomes := planner.execute_prevalidated(mut db, single)!
		outcomes << stmt_outcomes
	}
	return ExecResult{
		outcomes:    outcomes
		wal_records: count
	}
}

// Writes a snapshot reflecting the given number of WAL records.
// The WAL itself is not cleared.
// Recovery skips the records the snapshot already reflects.
pub fn checkpoint(db planner.Database, dir string, wal_records_applied int) ! {
	storage.save(db, dir, wal_records_applied)!
}

// Compacts the WAL by checkpointing a full snapshot and clearing the WAL.
// The snapshot is written twice so recovery remains safe if a crash happens between clearing the WAL and rewriting the snapshot header.
// Returns the new WAL record count, which is always 0 on success.
pub fn compact(db planner.Database, dir string, wal_records int) !int {
	storage.save(db, dir, wal_records)!
	wal.clear(dir)!
	storage.save(db, dir, 0)!
	return 0
}
