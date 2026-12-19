module recovery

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
pub fn open(dir string) !OpenResult {
	info := storage.load_with_info(dir)!
	records := wal.read_records(dir)!
	if info.wal_records_applied > records.payloads.len {
		return error('corrupt wal: snapshot reflects ${info.wal_records_applied} records but wal holds ${records.payloads.len}')
	}
	mut db := info.db
	for payload in records.payloads[info.wal_records_applied..] {
		replayed := vql.parse(payload)!
		planner.execute(mut db, replayed)!
	}
	if records.valid_bytes < records.total_bytes {
		wal.truncate(dir, records.valid_bytes)!
	}
	return OpenResult{
		db:          db
		wal_records: records.payloads.len
	}
}

// Executes a program durably against a database directory.
// The program is validated before anything is logged or applied.
// Each mutating statement is appended to the WAL before it is applied.
// Read-only statements are applied without logging and their outcomes are returned.
// A transaction block is logged as one record before the block is applied.
// The result carries the updated WAL record count for the caller to thread through later calls.
pub fn execute(mut db planner.Database, dir string, program vql.Program, wal_records int) !ExecResult {
	validation.validate(program, catalog_of(db))!
	mut outcomes := []planner.QueryResult{}
	mut count := wal_records
	for stmt in program.statements {
		if is_mutating(stmt) {
			wal.append(dir, vql.statement_to_vql(stmt))!
			count++
		}
		single := vql.Program{
			statements: [stmt]
		}
		stmt_outcomes := planner.execute(mut db, single)!
		outcomes << stmt_outcomes
	}
	return ExecResult{
		outcomes:    outcomes
		wal_records: count
	}
}

// Writes a snapshot reflecting the given number of WAL records.
// The WAL itself is not cleared in this milestone.
// Recovery skips the records the snapshot already reflects.
// WAL compaction and clearing belong to a later maintenance milestone.
pub fn checkpoint(db planner.Database, dir string, wal_records_applied int) ! {
	storage.save(db, dir, wal_records_applied)!
}
