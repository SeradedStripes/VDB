module planner

import indexing
import os
import types
import validation
import vql

// One in-memory table with a fixed column schema and ordered rows.
pub struct Table {
pub:
	name    string
	columns []vql.ColumnDef
pub mut:
	row_store      &RowStore = unsafe { nil }
	version        u64
	indexes        map[string]indexing.HashIndex
	sorted_indexes map[string]indexing.BTreeIndex
}

// An in-memory database holding named tables.
pub struct Database {
pub mut:
	dir    string
	tables map[string]Table
}

// The resolved result of one DATA.QUERY statement.
pub struct QueryResult {
pub:
	columns    []string
	rows       [][]types.Value
	used_index bool
}

// Creates an empty in-memory database.
pub fn new_database() Database {
	return Database{
		tables: map[string]Table{}
	}
}

// Builds a table backed by a row store populated with the given rows.
pub fn make_table(dir string, name string, columns []vql.ColumnDef, rows [][]types.Value, row_ids []i64, next_row_id i64, indexes map[string]indexing.HashIndex, sorted_indexes map[string]indexing.BTreeIndex) !Table {
	mut store := new_row_store(dir, name)!
	for ri, row in rows {
		store.append_with_id(row_ids[ri], row)!
	}
	store.next_row_id = next_row_id
	return Table{
		name:           name
		columns:        columns
		row_store:      store
		version:        u64(0)
		indexes:        indexes
		sorted_indexes: sorted_indexes
	}
}

// Returns every live located row in a table in insertion order.
pub fn located_rows(table Table) ![]LocatedRow {
	mut store := table.row_store
	return store.scan_all()!
}

pub fn clone_database(db Database) Database {
	mut tables := map[string]Table{}
	for name, table in db.tables {
		mut indexes := map[string]indexing.HashIndex{}
		for idx_name, idx in table.indexes {
			indexes[idx_name] = idx.clone()
		}
		mut sorted_indexes := map[string]indexing.BTreeIndex{}
		for idx_name, idx in table.sorted_indexes {
			sorted_indexes[idx_name] = idx.clone_btree()
		}
		cloned_store := table.row_store.clone_store() or { panic(err.msg()) }
		tables[name] = Table{
			name:           table.name
			columns:        table.columns
			row_store:      cloned_store
			version:        table.version
			indexes:        indexes
			sorted_indexes: sorted_indexes
		}
	}
	return Database{
		dir:    db.dir
		tables: tables
	}
}

// Returns the index definitions currently installed across all tables.
pub fn index_specs(db Database) []vql.CreateIndex {
	mut specs := []vql.CreateIndex{}
	for table in db.tables.values() {
		for idx in table.indexes.values() {
			specs << vql.CreateIndex{
				name:   idx.name
				table:  idx.table
				column: idx.column
				kind:   .hash
			}
		}
		for idx in table.sorted_indexes.values() {
			specs << vql.CreateIndex{
				name:   idx.name
				table:  idx.table
				column: idx.column
				kind:   .btree
			}
		}
	}
	return specs
}

fn find_index_name_for_column(table Table, column string) string {
	for idx_name, idx in table.indexes {
		if idx.column == column {
			return idx_name
		}
	}
	for idx_name, idx in table.sorted_indexes {
		if idx.column == column {
			return idx_name
		}
	}
	return ''
}

fn find_sorted_index_name_for_column(table Table, column string) string {
	for idx_name, idx in table.sorted_indexes {
		if idx.column == column {
			return idx_name
		}
	}
	return ''
}

fn index_add_all(mut table Table, row_id i64, row []types.Value) {
	for idx_name in table.indexes.keys() {
		mut idx := table.indexes[idx_name] or { continue }
		col_idx := column_index(table.columns, idx.column)
		if col_idx >= 0 && col_idx < row.len {
			idx.add(row_id, row[col_idx])
			table.indexes[idx_name] = idx
		}
	}
	for idx_name in table.sorted_indexes.keys() {
		mut idx := table.sorted_indexes[idx_name] or { continue }
		col_idx := column_index(table.columns, idx.column)
		if col_idx >= 0 && col_idx < row.len {
			idx.add(row_id, row[col_idx])
			table.sorted_indexes[idx_name] = idx
		}
	}
}

fn index_remove_all(mut table Table, row_id i64, row []types.Value) {
	for idx_name in table.indexes.keys() {
		mut idx := table.indexes[idx_name] or { continue }
		col_idx := column_index(table.columns, idx.column)
		if col_idx >= 0 && col_idx < row.len {
			idx.remove(row_id, row[col_idx])
			table.indexes[idx_name] = idx
		}
	}
	for idx_name in table.sorted_indexes.keys() {
		mut idx := table.sorted_indexes[idx_name] or { continue }
		col_idx := column_index(table.columns, idx.column)
		if col_idx >= 0 && col_idx < row.len {
			idx.remove(row_id, row[col_idx])
			table.sorted_indexes[idx_name] = idx
		}
	}
}

fn index_exists(db Database, name string) bool {
	for table in db.tables.values() {
		if name in table.indexes {
			return true
		}
		if name in table.sorted_indexes {
			return true
		}
	}
	return false
}

fn indexable_equality(table Table, cond vql.Condition) ?vql.Comparison {
	for join in cond.joins {
		if join != vql.LogicOp.and_op {
			return none
		}
	}
	for node in cond.nodes {
		if node is vql.Comparison && node.op == vql.CmpOp.eq {
			if find_index_name_for_column(table, node.column).len > 0 {
				return node
			}
		}
	}
	return none
}

struct RangeLookup {
pub mut:
	index_name   string
	has_lo       bool
	lo           types.Value
	lo_inclusive bool
	has_hi       bool
	hi           types.Value
	hi_inclusive bool
}

fn cmp_typed_values(a types.Value, b types.Value) int {
	if a.kind == types.Kind.int {
		return cmp_i64(a.int_value, b.int_value)
	}
	if a.kind == types.Kind.float {
		return cmp_f64(a.float_value, b.float_value)
	}
	if a.kind == types.Kind.string {
		if a.string_value < b.string_value {
			return -1
		}
		if a.string_value > b.string_value {
			return 1
		}
		return 0
	}
	if a.bool_value == b.bool_value {
		return 0
	}
	if !a.bool_value {
		return -1
	}
	return 1
}

fn indexable_range(table Table, cond vql.Condition) ?RangeLookup {
	for join in cond.joins {
		if join != vql.LogicOp.and_op {
			return none
		}
	}
	mut plan := RangeLookup{
		index_name: ''
	}
	mut found := false
	for node in cond.nodes {
		if node is vql.Comparison {
			idx_name := find_sorted_index_name_for_column(table, node.column)
			if idx_name.len == 0 {
				continue
			}
			if !found {
				plan.index_name = idx_name
				found = true
			} else if plan.index_name != idx_name {
				continue
			}
			operand := literal_to_value(node.value)
			if node.op == vql.CmpOp.eq {
				plan.has_lo = true
				plan.lo = operand
				plan.lo_inclusive = true
				plan.has_hi = true
				plan.hi = operand
				plan.hi_inclusive = true
			} else if node.op == vql.CmpOp.gt || node.op == vql.CmpOp.ge {
				inclusive := node.op == vql.CmpOp.ge
				if !plan.has_lo || cmp_typed_values(operand, plan.lo) > 0 || (cmp_typed_values(operand, plan.lo) == 0 && !inclusive) {
					plan.has_lo = true
					plan.lo = operand
					plan.lo_inclusive = inclusive
				}
			} else if node.op == vql.CmpOp.lt || node.op == vql.CmpOp.le {
				inclusive := node.op == vql.CmpOp.le
				if !plan.has_hi || cmp_typed_values(operand, plan.hi) < 0 || (cmp_typed_values(operand, plan.hi) == 0 && !inclusive) {
					plan.has_hi = true
					plan.hi = operand
					plan.hi_inclusive = inclusive
				}
			}
		}
	}
	if !found {
		return none
	}
	return plan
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

fn filler_value(col vql.ColumnDef) types.Value {
	if col.has_default {
		if lit := col.default_value {
			return literal_to_value(lit)
		}
	}
	mut value := types.from_int(0)
	match col.typ {
		.int { value = types.from_int(0) }
		.string { value = types.from_string('') }
		.bool { value = types.from_bool(false) }
		.float { value = types.from_float(0.0) }
	}
	return value
}

fn check_unique_scan(table Table, candidate []types.Value) ! {
	return check_unique_scan_excluding(table, candidate, i64(0))
}

fn check_unique_scan_excluding(table Table, candidate []types.Value, exclude_row_id i64) ! {
	mut cursor := table.row_store.cursor()
	for {
		has_more, existing_row := cursor.next()!
		if !has_more {
			return
		}
		if existing_row.row_id == exclude_row_id {
			continue
		}
		for ci, col in table.columns {
			if !col.unique && !col.primary_key {
				continue
			}
			if ci >= candidate.len || ci >= existing_row.values.len {
				continue
			}
			if cmp_typed_values(candidate[ci], existing_row.values[ci]) == 0 {
				return error('unique constraint violated for column ${col.name} in table ${table.name}')
			}
		}
	}
}

fn check_constraints(table Table, candidate []types.Value) ! {
	for col in table.columns {
		for check in col.checks {
			if !eval_condition(check, table.columns, candidate, table.name)! {
				return error('check constraint violated for column ${col.name} in table ${table.name}')
			}
		}
	}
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
	store := new_row_store(db.dir, stmt.table)!
	db.tables[stmt.table] = Table{
		name:           stmt.table
		columns:        stmt.columns
		row_store:      store
		indexes:        map[string]indexing.HashIndex{}
		sorted_indexes: map[string]indexing.BTreeIndex{}
	}
}

fn execute_insert(stmt vql.Insert, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	mut row := []types.Value{}
	for ci := 0; ci < table.columns.len; ci++ {
		row << filler_value(table.columns[ci])
	}
	mut assigned_idxs := []int{}
	for assign in stmt.assignments {
		idx := column_index(table.columns, assign.column)
		if idx < 0 {
			return error('unknown column ${assign.column} in table ${stmt.table}')
		}
		assigned_idxs << idx
		row[idx] = value_for_assign(assign, table.columns, stmt.table)!
	}
	for ci, col in table.columns {
		if ci !in assigned_idxs && !col.has_default && !col.nullable {
			return error('missing assignment for column ${col.name} in table ${stmt.table}')
		}
	}
	check_unique_scan(table, row)!
	check_constraints(table, row)!
	row_id := table.row_store.append(row)!
	index_add_all(mut table, row_id, row)
	table.version++
	db.tables[stmt.table] = table
}

fn project_row(row []types.Value, resolved []string, schema []vql.ColumnDef) []types.Value {
	mut projected := []types.Value{}
	for col_name in resolved {
		idx := column_index(schema, col_name)
		projected << row[idx]
	}
	return projected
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
	mut candidate_ids := []i64{}
	mut used_index := false
	if cond := stmt.cond {
		mut hash_done := false
		if eq_cmp := indexable_equality(table, cond) {
			if find_sorted_index_name_for_column(table, eq_cmp.column).len == 0 {
				idx_name := find_index_name_for_column(table, eq_cmp.column)
				mut idx := table.indexes[idx_name] or { indexing.new_hash_index(idx_name, stmt.table, eq_cmp.column) }
				candidate_ids = idx.lookup(literal_to_value(eq_cmp.value))
				candidate_ids.sort()
				used_index = true
				hash_done = true
			}
		}
		if !hash_done {
			if range_plan := indexable_range(table, cond) {
				mut idx := table.sorted_indexes[range_plan.index_name] or {
					indexing.new_btree_index(range_plan.index_name, stmt.table, '', 16)
				}
				candidate_ids = idx.lookup_range(range_plan.has_lo, range_plan.lo, range_plan.lo_inclusive, range_plan.has_hi, range_plan.hi, range_plan.hi_inclusive)
				candidate_ids.sort()
				used_index = true
			}
		}
	}
	mut out_rows := [][]types.Value{}
	if used_index {
		located := table.row_store.scan_ids(candidate_ids)!
		for located_row in located {
			row := located_row.values
			mut include := true
			if cond := stmt.cond {
				include = eval_condition(cond, table.columns, row, stmt.table)!
			}
			if !include {
				continue
			}
			out_rows << project_row(row, resolved, table.columns)
		}
	} else {
		mut cursor := table.row_store.cursor()
		for {
			has_more, located_row := cursor.next()!
			if !has_more {
				break
			}
			row := located_row.values
			mut include := true
			if cond := stmt.cond {
				include = eval_condition(cond, table.columns, row, stmt.table)!
			}
			if !include {
				continue
			}
			out_rows << project_row(row, resolved, table.columns)
		}
	}
	outcomes << QueryResult{
		columns:    resolved
		rows:       out_rows
		used_index: used_index
	}
}

struct RowUpdate {
	row_id i64
	old    []types.Value
	new    []types.Value
}

fn execute_update(stmt vql.Update, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	mut target_idxs := []int{}
	mut target_values := []types.Value{}
	for assign in stmt.assignments {
		idx := column_index(table.columns, assign.column)
		if idx < 0 {
			return error('unknown column ${assign.column} in table ${stmt.table}')
		}
		value := value_for_assign(assign, table.columns, stmt.table)!
		target_idxs << idx
		target_values << value
	}
	mut updates := []RowUpdate{}
	mut cursor := table.row_store.cursor()
	for {
		has_more, located_row := cursor.next()!
		if !has_more {
			break
		}
		if !eval_condition(stmt.cond, table.columns, located_row.values, stmt.table)! {
			continue
		}
		mut candidate := located_row.values.clone()
		for ti, target_idx in target_idxs {
			candidate[target_idx] = target_values[ti]
		}
		updates << RowUpdate{
			row_id: located_row.row_id
			old:    located_row.values
			new:    candidate
		}
	}
	for upd in updates {
		check_unique_scan_excluding(table, upd.new, upd.row_id)!
		check_constraints(table, upd.new)!
	}
	for ci, col in table.columns {
		if !col.unique && !col.primary_key {
			continue
		}
		mut seen := map[string]i64{}
		for upd in updates {
			key := types.encode(upd.new[ci])
			existing_id := seen[key] or { i64(0) }
			if existing_id != 0 && existing_id != upd.row_id {
				return error('unique constraint violated for column ${col.name} in table ${table.name}')
			}
			seen[key] = upd.row_id
		}
	}
	for upd in updates {
		index_remove_all(mut table, upd.row_id, upd.old)
		table.row_store.update(upd.row_id, upd.new)!
		index_add_all(mut table, upd.row_id, upd.new)
	}
	table.version++
	db.tables[stmt.table] = table
}

fn execute_delete(stmt vql.Delete, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	mut matching := []i64{}
	mut cursor := table.row_store.cursor()
	for {
		has_more, located_row := cursor.next()!
		if !has_more {
			break
		}
		if eval_condition(stmt.cond, table.columns, located_row.values, stmt.table)! {
			matching << located_row.row_id
		}
	}
	for row_id in matching {
		values := table.row_store.get(row_id)!
		index_remove_all(mut table, row_id, values)
		table.row_store.delete(row_id)!
	}
	table.version++
	db.tables[stmt.table] = table
}

fn execute_create_index(stmt vql.CreateIndex, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	col_idx := column_index(table.columns, stmt.column)
	if col_idx < 0 {
		return error('unknown column ${stmt.column} in table ${stmt.table}')
	}
	if index_exists(db, stmt.name) {
		return error('index ${stmt.name} already exists')
	}
	if find_index_name_for_column(table, stmt.column).len > 0 {
		return error('index already exists for table ${stmt.table} column ${stmt.column}')
	}
	located := table.row_store.scan_all()!
	mut all_rows := [][]types.Value{}
	mut all_ids := []i64{}
	for located_row in located {
		all_rows << located_row.values
		all_ids << located_row.row_id
	}
	if stmt.kind == vql.IndexKind.btree {
		table.sorted_indexes[stmt.name] = indexing.build_btree(stmt.name, stmt.table, stmt.column, 16, col_idx, all_rows, all_ids)
	} else {
		table.indexes[stmt.name] = indexing.build(stmt.name, stmt.table, stmt.column, col_idx, all_rows, all_ids)
	}
	table.version++
	db.tables[stmt.table] = table
}

fn execute_drop_index(stmt vql.DropIndex, mut db Database) ! {
	for table_name in db.tables.keys() {
		mut table := db.tables[table_name] or { continue }
		if stmt.name in table.indexes {
			table.indexes.delete(stmt.name)
			table.version++
			db.tables[table_name] = table
			return
		}
		if stmt.name in table.sorted_indexes {
			table.sorted_indexes.delete(stmt.name)
			table.version++
			db.tables[table_name] = table
			return
		}
	}
	return error('unknown index ${stmt.name}')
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
	if stmt is vql.CreateIndex {
		execute_create_index(stmt, mut db)!
		return
	}
	if stmt is vql.DropIndex {
		execute_drop_index(stmt, mut db)!
		return
	}
	if stmt is vql.DropTable {
		dropped := get_table(db, stmt.table)!
		db.tables.delete(stmt.table)
		if dropped.row_store.path.len > 0 {
			os.rm(dropped.row_store.path)!
		}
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
// Runtime constraint failures may leave earlier statements of a direct planner program applied.
pub fn execute(mut db Database, program vql.Program) ![]QueryResult {
	validation.validate_with_indexes(program, catalog_of(db), index_specs(db))!
	mut outcomes := []QueryResult{}
	for stmt in program.statements {
		execute_statement(stmt, mut db, mut outcomes)!
	}
	return outcomes
}
