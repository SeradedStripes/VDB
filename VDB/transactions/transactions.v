module transactions

import planner
import vql

// A snapshot-isolated transaction over a private working database clone.
// Reads and writes inside the transaction see the working clone only.
// Commit validates write-set table versions against the current database.
@[heap]
pub struct Transaction {
pub mut:
	working       planner.Database
	base_versions map[string]u64
	read_set      []string
	write_set     []string
	active        bool
}

fn record_table(names []string, table string) []string {
	mut out := names.clone()
	if table !in out {
		out << table
	}
	return out
}

fn record_statement_sets(stmt vql.Statement, mut txn Transaction) {
	if stmt is vql.CreateTable {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.Insert {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.Query {
		txn.read_set = record_table(txn.read_set, stmt.table)
		return
	}
	if stmt is vql.Update {
		txn.read_set = record_table(txn.read_set, stmt.table)
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.Delete {
		txn.read_set = record_table(txn.read_set, stmt.table)
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.Describe {
		txn.read_set = record_table(txn.read_set, stmt.table)
		return
	}
	if stmt is vql.DropTable {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.AddColumn {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.DropColumn {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.RenameColumn {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.CreateIndex {
		txn.write_set = record_table(txn.write_set, stmt.table)
		return
	}
	if stmt is vql.DropIndex {
		for spec in planner.index_specs(txn.working) {
			if spec.name == stmt.name {
				txn.write_set = record_table(txn.write_set, spec.table)
			}
		}
		return
	}
	if stmt is vql.TxBlock {
		for inner in stmt.statements {
			record_statement_sets(inner, mut txn)
		}
		return
	}
}

fn table_version(db planner.Database, table string) (bool, u64) {
	table_obj := db.tables[table] or { return false, u64(0) }
	return true, table_obj.version
}

// Begins a transaction from a deep snapshot of the given database.
pub fn begin(db planner.Database) &Transaction {
	return begin_owned(planner.clone_database(db))
}

// Begins a transaction taking ownership of the given working database.
// The database must not be mutated by the caller after this call.
pub fn begin_owned(db planner.Database) &Transaction {
	mut base_versions := map[string]u64{}
	for name, table in db.tables {
		base_versions[name] = table.version
	}
	return &Transaction{
		working:       db
		base_versions: base_versions
		read_set:      []string{}
		write_set:     []string{}
		active:        true
	}
}

// Executes a program against the transaction working database only.
// Read and write sets are recorded from the program statements before execution.
pub fn execute(mut txn &Transaction, program vql.Program) ![]planner.QueryResult {
	if !txn.active {
		return error('transaction is not active')
	}
	for stmt in program.statements {
		record_statement_sets(stmt, mut txn)
	}
	return planner.execute(mut txn.working, program)!
}

// Validates that no table in the write set changed since the transaction began.
// Tables created or dropped by the transaction itself are handled by existence checks.
pub fn validate_commit(txn &Transaction, current planner.Database) ! {
	if !txn.active {
		return error('transaction is not active')
	}
	for table_name in txn.write_set {
		base_exists := table_name in txn.base_versions
		base_version := txn.base_versions[table_name] or { u64(0) }
		current_exists, current_version := table_version(current, table_name)
		if base_exists != current_exists {
			return error('transaction conflict on table ${table_name}')
		}
		if base_exists && base_version != current_version {
			return error('transaction conflict on table ${table_name}')
		}
	}
}

// Applies only the transaction write-set tables to the current database after validation.
// The transaction becomes inactive whether validation succeeds or conflicts.
pub fn commit(mut txn &Transaction, mut current planner.Database) ! {
	if !txn.active {
		return error('transaction is not active')
	}
	validate_commit(txn, current) or {
		txn.active = false
		return error(err.msg())
	}
	for table_name in txn.write_set {
		if table_name in txn.working.tables {
			mut single := planner.new_database()
			working_table := txn.working.tables[table_name] or { continue }
			single.tables[table_name] = working_table
			cloned := planner.clone_database(single)
			current.tables[table_name] = cloned.tables[table_name] or { continue }
		} else {
			current.tables.delete(table_name)
		}
	}
	txn.active = false
}

// Discards the transaction working database.
pub fn rollback(mut txn &Transaction) {
	txn.working = planner.new_database()
	txn.read_set = []string{}
	txn.write_set = []string{}
	txn.active = false
}

// Reports whether the transaction is still active.
pub fn (txn &Transaction) is_active() bool {
	return txn.active
}
