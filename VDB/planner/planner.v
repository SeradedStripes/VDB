module planner

import types
import validation
import vql

// One in-memory table with a fixed column schema and ordered rows.
pub struct Table {
pub:
	name    string
	columns []vql.ColumnDef
pub mut:
	rows [][]types.Value
}

// An in-memory database holding named tables.
pub struct Database {
pub mut:
	tables map[string]Table
}

// The resolved result of one DATA.QUERY statement.
pub struct QueryResult {
pub:
	columns []string
	rows    [][]types.Value
}

// Creates an empty in-memory database.
pub fn new_database() Database {
	return Database{
		tables: map[string]Table{}
	}
}

fn clone_database(db Database) Database {
	mut tables := map[string]Table{}
	for name, table in db.tables {
		mut rows := [][]types.Value{}
		for row in table.rows {
			rows << row.clone()
		}
		tables[name] = Table{
			name:    table.name
			columns: table.columns
			rows:    rows
		}
	}
	return Database{
		tables: tables
	}
}

fn catalog_of(db Database) map[string][]vql.ColumnDef {
	mut catalog := map[string][]vql.ColumnDef{}
	for name, table in db.tables {
		catalog[name] = table.columns
	}
	return catalog
}

fn column_index(schema []vql.ColumnDef, name string) int {
	for idx, col in schema {
		if col.name == name {
			return idx
		}
	}
	return -1
}

fn syntax_type_name(t vql.ValType) string {
	mut name := ''
	match t {
		.int { name = 'i64' }
		.string { name = 'str' }
		.bool { name = 'bool' }
		.float { name = 'f64' }
	}
	return name
}

fn op_symbol(op vql.CmpOp) string {
	mut sym := ''
	match op {
		.eq { sym = '==' }
		.ne { sym = '!=' }
		.lt { sym = '<' }
		.gt { sym = '>' }
		.le { sym = '<=' }
		.ge { sym = '>=' }
	}
	return sym
}

fn get_table(db Database, name string) !Table {
	table := db.tables[name] or {
		return error('unknown table ${name}')
	}
	return table
}

fn literal_to_value(lit vql.Literal) types.Value {
	mut value := types.from_int(0)
	match lit.typ {
		.int { value = types.from_int(lit.int_value) }
		.string { value = types.from_string(lit.string_value) }
		.bool { value = types.from_bool(lit.bool_value) }
		.float { value = types.from_float(lit.float_value) }
	}
	return value
}

fn value_for_assign(assign vql.TypedAssign, schema []vql.ColumnDef, table string) !types.Value {
	idx := column_index(schema, assign.column)
	if idx < 0 {
		return error('unknown column ${assign.column} in table ${table}')
	}
	col := schema[idx]
	if assign.typ != col.typ {
		return error('type mismatch for column ${col.name} in table ${table}: expected ${syntax_type_name(col.typ)}, found ${syntax_type_name(assign.typ)}')
	}
	return literal_to_value(assign.value)
}

fn cmp_i64(a i64, b i64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

fn cmp_f64(a f64, b f64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

fn apply_cmp(cmp int, op vql.CmpOp) bool {
	mut result := false
	match op {
		.eq { result = cmp == 0 }
		.ne { result = cmp != 0 }
		.lt { result = cmp < 0 }
		.gt { result = cmp > 0 }
		.le { result = cmp <= 0 }
		.ge { result = cmp >= 0 }
	}
	return result
}

fn compare_values(a types.Value, b types.Value, op vql.CmpOp) !bool {
	if a.kind != b.kind {
		return error('type mismatch in comparison: values have different kinds')
	}
	if a.kind == types.Kind.int {
		return apply_cmp(cmp_i64(a.int_value, b.int_value), op)
	}
	if a.kind == types.Kind.float {
		return apply_cmp(cmp_f64(a.float_value, b.float_value), op)
	}
	if a.kind == types.Kind.string {
		if op == vql.CmpOp.eq {
			return a.string_value == b.string_value
		}
		if op == vql.CmpOp.ne {
			return a.string_value != b.string_value
		}
		return error('invalid operator ${op_symbol(op)} for string values')
	}
	if op == vql.CmpOp.eq {
		return a.bool_value == b.bool_value
	}
	if op == vql.CmpOp.ne {
		return a.bool_value != b.bool_value
	}
	return error('invalid operator ${op_symbol(op)} for bool values')
}

fn eval_comparison(cmp vql.Comparison, schema []vql.ColumnDef, row []types.Value, table string) !bool {
	idx := column_index(schema, cmp.column)
	if idx < 0 {
		return error('unknown column ${cmp.column} in table ${table}')
	}
	if row.len != schema.len {
		return error('row width mismatch in table ${table}')
	}
	col := schema[idx]
	if cmp.typ != col.typ {
		return error('type mismatch for column ${col.name} in table ${table}: expected ${syntax_type_name(col.typ)}, found ${syntax_type_name(cmp.typ)}')
	}
	operand := literal_to_value(cmp.value)
	return compare_values(row[idx], operand, cmp.op)
}

fn eval_condition(cond vql.Condition, schema []vql.ColumnDef, row []types.Value, table string) !bool {
	if cond.nodes.len == 0 || cond.joins.len + 1 != cond.nodes.len {
		return error('malformed condition in table ${table}')
	}
	mut results := []bool{}
	for node in cond.nodes {
		if node is vql.Comparison {
			results << eval_comparison(node, schema, row, table)!
		} else if node is vql.GroupCondition {
			results << eval_condition(node.cond, schema, row, table)!
		}
	}
	mut result := results[0]
	for idx, join in cond.joins {
		rhs := results[idx + 1]
		if join == vql.LogicOp.and_op {
			result = result && rhs
		} else {
			result = result || rhs
		}
	}
	return result
}

fn execute_create(stmt vql.CreateTable, mut db Database) ! {
	if stmt.table in db.tables {
		return error('table ${stmt.table} already exists')
	}
	db.tables[stmt.table] = Table{
		name:    stmt.table
		columns: stmt.columns
		rows:    [][]types.Value{}
	}
}

fn execute_insert(stmt vql.Insert, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	mut row := []types.Value{}
	for ci := 0; ci < table.columns.len; ci++ {
		row << types.from_int(0)
	}
	for assign in stmt.assignments {
		idx := column_index(table.columns, assign.column)
		if idx < 0 {
			return error('unknown column ${assign.column} in table ${stmt.table}')
		}
		row[idx] = value_for_assign(assign, table.columns, stmt.table)!
	}
	table.rows << row
	db.tables[stmt.table] = table
}

fn execute_query(stmt vql.Query, db Database, mut outcomes []QueryResult) ! {
	table := get_table(db, stmt.table)!
	mut resolved := []string{}
	if stmt.all {
		for col in table.columns {
			resolved << col.name
		}
	} else {
		for col_name in stmt.columns {
			if column_index(table.columns, col_name) < 0 {
				return error('unknown column ${col_name} in table ${stmt.table}')
			}
			resolved << col_name
		}
	}
	mut out_rows := [][]types.Value{}
	for row in table.rows {
		mut include := true
		if cond := stmt.cond {
			include = eval_condition(cond, table.columns, row, stmt.table)!
		}
		if !include {
			continue
		}
		mut projected := []types.Value{}
		for col_name in resolved {
			idx := column_index(table.columns, col_name)
			projected << row[idx]
		}
		out_rows << projected
	}
	outcomes << QueryResult{
		columns: resolved
		rows:    out_rows
	}
}

fn execute_update(stmt vql.Update, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	for ri := 0; ri < table.rows.len; ri++ {
		if !eval_condition(stmt.cond, table.columns, table.rows[ri], stmt.table)! {
			continue
		}
		for assign in stmt.assignments {
			idx := column_index(table.columns, assign.column)
			if idx < 0 {
				return error('unknown column ${assign.column} in table ${stmt.table}')
			}
			value := value_for_assign(assign, table.columns, stmt.table)!
			table.rows[ri][idx] = value
		}
	}
	db.tables[stmt.table] = table
}

fn execute_delete(stmt vql.Delete, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	mut kept := [][]types.Value{}
	for row in table.rows {
		if !eval_condition(stmt.cond, table.columns, row, stmt.table)! {
			kept << row
		}
	}
	table.rows = kept
	db.tables[stmt.table] = table
}

fn execute_statement(stmt vql.Statement, mut db Database, mut outcomes []QueryResult) ! {
	if stmt is vql.CreateTable {
		execute_create(stmt, mut db)!
		return
	}
	if stmt is vql.Insert {
		execute_insert(stmt, mut db)!
		return
	}
	if stmt is vql.Query {
		execute_query(stmt, db, mut outcomes)!
		return
	}
	if stmt is vql.Update {
		execute_update(stmt, mut db)!
		return
	}
	if stmt is vql.Delete {
		execute_delete(stmt, mut db)!
		return
	}
	if stmt is vql.Describe {
		get_table(db, stmt.table)!
		return
	}
	if stmt is vql.DropTable {
		get_table(db, stmt.table)!
		db.tables.delete(stmt.table)
		return
	}
	if stmt is vql.TxBlock {
		snapshot := clone_database(db)
		for inner in stmt.statements {
			execute_statement(inner, mut db, mut outcomes) or {
				db.tables = snapshot.tables
				return error(err.msg())
			}
		}
		if stmt.outcome == vql.TxOutcome.rollback {
			db.tables = snapshot.tables
		}
		return
	}
}

// Executes a validated program against an in-memory database using plain scan strategies.
// The whole program is validated against the current catalog before any statement runs.
// A validation failure therefore leaves the database untouched.
// Query outcomes are returned in execution order, including queries inside transaction blocks.
// DESCRIBE produces no outcome in this milestone.
// A transaction block runs against a snapshot and restores it on rollback or on a runtime error.
pub fn execute(mut db Database, program vql.Program) ![]QueryResult {
	validation.validate(program, catalog_of(db))!
	mut outcomes := []QueryResult{}
	for stmt in program.statements {
		execute_statement(stmt, mut db, mut outcomes)!
	}
	return outcomes
}
