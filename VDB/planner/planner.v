module planner

import indexing
import os
import statistics
import sync
import types
import validation
import vql

// One in-memory table with a fixed column schema and ordered rows.
pub struct Table {
pub:
	name string
pub mut:
	columns        []vql.ColumnDef
	row_store      &RowStore = unsafe { nil }
	version        u64
	indexes        map[string]indexing.HashIndex
	sorted_indexes map[string]indexing.BTreeIndex
}

// An in-memory database holding named tables.
pub struct Database {
pub mut:
	dir         string
	tables      map[string]Table
	stats_cache &StatsCache = unsafe { nil }
}

// The resolved result of one DATA.QUERY statement.
pub struct QueryResult {
pub:
	columns       []string
	rows          [][]types.Value
	used_index    bool
	index_skipped bool
}

struct CachedTableStats {
	version u64
	stats   statistics.TableStats
}

// A version-keyed cache of derived table statistics.
// Entries are recomputed whenever a table version changes.
// The reader-writer lock guards the entry map, so concurrent readers can share one cache without serializing.
@[heap]
pub struct StatsCache {
pub mut:
	mu      &sync.RwMutex = unsafe { nil }
	entries map[string]CachedTableStats
}

// Creates an empty statistics cache.
pub fn new_stats_cache() &StatsCache {
	return &StatsCache{
		mu:      sync.new_rwmutex()
		entries: map[string]CachedTableStats{}
	}
}

// Returns cached statistics for the table, computing them on a version change.
// A cache miss computes outside the lock and then stores the fresh entry.
fn (mut c StatsCache) get_or_compute(table Table) !statistics.TableStats {
	c.mu.rlock()
	if table.name in c.entries {
		entry := c.entries[table.name] or { CachedTableStats{} }
		if entry.version == table.version {
			stats := entry.stats
			c.mu.runlock()
			return stats
		}
	}
	c.mu.runlock()
	mut rows := [][]types.Value{}
	located := located_rows(table)!
	for located_row in located {
		rows << located_row.values
	}
	mut specs := []statistics.IndexSpec{}
	for idx in table.indexes.values() {
		specs << statistics.IndexSpec{
			name:   idx.name
			column: idx.column
		}
	}
	for idx in table.sorted_indexes.values() {
		specs << statistics.IndexSpec{
			name:   idx.name
			column: idx.column
		}
	}
	computed := statistics.compute(table.name, table.columns, rows, specs)
	c.mu.lock()
	c.entries[table.name] = CachedTableStats{
		version: table.version
		stats:   computed
	}
	c.mu.unlock()
	return computed
}

const small_table_rows = 32

fn should_use_index(stats statistics.TableStats, estimated_matches f64) bool {
	if stats.row_count <= small_table_rows {
		return true
	}
	return statistics.prefer_index(stats, estimated_matches)
}

// Creates an empty in-memory database.
pub fn new_database() Database {
	return Database{
		tables:      map[string]Table{}
		stats_cache: new_stats_cache()
	}
}

// Builds a table backed by a row store populated with the given rows.
pub fn make_table(dir string, name string, columns []vql.ColumnDef, rows [][]types.Value, row_ids []i64, next_row_id i64, indexes map[string]indexing.HashIndex, sorted_indexes map[string]indexing.BTreeIndex) !Table {
	mut store := new_row_store(dir, name)!
	for ri, row in rows {
		store.append_bulk(row_ids[ri], row)!
	}
	store.next_row_id = next_row_id
	store.update_header()!
	store.pool.flush()!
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
		dir:         db.dir
		tables:      tables
		stats_cache: new_stats_cache()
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

fn (plan RangeLookup) index_name_to_column(table Table) string {
	for _, idx in table.sorted_indexes {
		if idx.name == plan.index_name {
			return idx.column
		}
	}
	return ''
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

// Returns index candidate row ids covering every possible match of the condition, if an indexed equality or range applies.
fn index_candidate_ids(table Table, cond vql.Condition) ?[]i64 {
	if eq_cmp := indexable_equality(table, cond) {
		if find_sorted_index_name_for_column(table, eq_cmp.column).len == 0 {
			idx_name := find_index_name_for_column(table, eq_cmp.column)
			if idx_name.len > 0 {
				mut idx := table.indexes[idx_name] or { return none }
				return idx.lookup(literal_to_value(eq_cmp.value))
			}
		}
	}
	if range_plan := indexable_range(table, cond) {
		mut idx := table.sorted_indexes[range_plan.index_name] or { return none }
		return idx.lookup_range(range_plan.has_lo, range_plan.lo, range_plan.lo_inclusive,
			range_plan.has_hi, range_plan.hi, range_plan.hi_inclusive)
	}
	return none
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
		.like { sym = 'LIKE' }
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

// Checks every unique column through its index when one exists, falling back to a scan per column.
fn check_unique(table Table, candidate []types.Value, exclude_row_id i64) ! {
	for ci, col in table.columns {
		if !col.unique && !col.primary_key {
			continue
		}
		if ci >= candidate.len {
			continue
		}
		value := candidate[ci]
		mut found := false
		hash_name := find_index_name_for_column(table, col.name)
		if hash_name.len > 0 {
			idx := table.indexes[hash_name] or { indexing.new_hash_index(hash_name, table.name, col.name) }
			for id in idx.lookup(value) {
				if id != exclude_row_id {
					found = true
				}
			}
		}
		if !found {
			sorted_name := find_sorted_index_name_for_column(table, col.name)
			if sorted_name.len > 0 {
				idx := table.sorted_indexes[sorted_name] or {
					indexing.new_btree_index(sorted_name, table.name, '', 16)
				}
				for id in idx.lookup(value) {
					if id != exclude_row_id {
						found = true
					}
				}
			}
		}
		if !found && hash_name.len == 0 && find_sorted_index_name_for_column(table, col.name).len == 0 {
			mut cursor := table.row_store.cursor()
			for {
				has_more, existing_row := cursor.next()!
				if !has_more {
					break
				}
				if existing_row.row_id == exclude_row_id {
					continue
				}
				if ci < existing_row.values.len
					&& cmp_typed_values(value, existing_row.values[ci]) == 0 {
					found = true
					break
				}
			}
		}
		if found {
			return error('unique constraint violated for column ${col.name} in table ${table.name}')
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
		.like { result = false }
	}
	return result
}

// Matches text against a SQL-style pattern.
// Percent matches any run of bytes and underscore matches exactly one byte.
fn like_match(pattern string, text string) bool {
	mut p := 0
	mut t := 0
	mut star := -1
	mut match_pos := 0
	for t < text.len {
		if p < pattern.len && (pattern[p] == text[t] || pattern[p] == `_`) {
			p++
			t++
		} else if p < pattern.len && pattern[p] == `%` {
			star = p
			match_pos = t
			p++
		} else if star != -1 {
			p = star + 1
			match_pos++
			t = match_pos
		} else {
			return false
		}
	}
	for p < pattern.len && pattern[p] == `%` {
		p++
	}
	return p == pattern.len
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
		if op == vql.CmpOp.like {
			return like_match(b.string_value, a.string_value)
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

fn eval_in_condition(node vql.InCondition, schema []vql.ColumnDef, row []types.Value, table string) !bool {
	idx := column_index(schema, node.column)
	if idx < 0 {
		return error('unknown column ${node.column} in table ${table}')
	}
	if row.len != schema.len {
		return error('row width mismatch in table ${table}')
	}
	col := schema[idx]
	if node.typ != col.typ {
		return error('type mismatch for column ${col.name} in table ${table}: expected ${syntax_type_name(col.typ)}, found ${syntax_type_name(node.typ)}')
	}
	for value in node.values {
		if compare_values(row[idx], literal_to_value(value), vql.CmpOp.eq)! {
			return true
		}
	}
	return false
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
		} else if node is vql.InCondition {
			results << eval_in_condition(node, schema, row, table)!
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

// Builds the row an insert would store, without mutating the table.
fn build_insert_row(table Table, stmt vql.Insert) ![]types.Value {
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
	return row
}

fn execute_insert(stmt vql.Insert, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	row := build_insert_row(table, stmt)!
	check_unique(table, row, i64(0))!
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

fn agg_column_name(agg vql.Aggregate) string {
	mut func_name := ''
	match agg.func {
		.count { func_name = 'count' }
		.sum { func_name = 'sum' }
		.min { func_name = 'min' }
		.max { func_name = 'max' }
		.avg { func_name = 'avg' }
	}
	if agg.all {
		return func_name
	}
	return '${func_name}_${agg.column}'
}

struct AggState {
mut:
	count   u64
	sum_i64 i64
	sum_f64 f64
	min     types.Value
	max     types.Value
	has     bool
}

struct GroupState {
mut:
	group_values []types.Value
	states       []AggState
}

fn checked_add_i64(a i64, b i64) !i64 {
	if b > 0 && a > 9223372036854775807 - b {
		return error('integer overflow in SUM aggregate')
	}
	if b < 0 && a < -9223372036854775807 - 1 - b {
		return error('integer overflow in SUM aggregate')
	}
	return a + b
}

fn zero_value(t vql.ValType) types.Value {
	mut value := types.from_int(0)
	match t {
		.int { value = types.from_int(0) }
		.string { value = types.from_string('') }
		.bool { value = types.from_bool(false) }
		.float { value = types.from_float(0.0) }
	}
	return value
}

fn update_agg(mut state AggState, agg vql.Aggregate, value types.Value) ! {
	state.count++
	if agg.func == vql.AggFunc.count {
		return
	}
	if !state.has {
		state.min = value
		state.max = value
		state.has = true
	}
	if agg.func == vql.AggFunc.sum {
		if value.kind == types.Kind.int {
			state.sum_i64 = checked_add_i64(state.sum_i64, value.int_value)!
		} else if value.kind == types.Kind.float {
			state.sum_f64 += value.float_value
		}
	} else if agg.func == vql.AggFunc.avg {
		if value.kind == types.Kind.int {
			state.sum_f64 += f64(value.int_value)
		} else if value.kind == types.Kind.float {
			state.sum_f64 += value.float_value
		}
	} else if agg.func == vql.AggFunc.min {
		if cmp_typed_values(value, state.min) < 0 {
			state.min = value
		}
	} else if agg.func == vql.AggFunc.max {
		if cmp_typed_values(value, state.max) > 0 {
			state.max = value
		}
	}
}

fn finalize_agg(state AggState, agg vql.Aggregate, col_typ vql.ValType) types.Value {
	if agg.func == vql.AggFunc.count {
		return types.from_int(i64(state.count))
	}
	if agg.func == vql.AggFunc.avg {
		if state.count == 0 {
			return types.from_float(0.0)
		}
		return types.from_float(state.sum_f64 / f64(state.count))
	}
	if agg.func == vql.AggFunc.sum {
		if col_typ == vql.ValType.float {
			return types.from_float(state.sum_f64)
		}
		return types.from_int(state.sum_i64)
	}
	if agg.func == vql.AggFunc.min {
		if !state.has {
			return zero_value(col_typ)
		}
		return state.min
	}
	if !state.has {
		return zero_value(col_typ)
	}
	return state.max
}

fn dedupe_rows(rows [][]types.Value) [][]types.Value {
	mut seen := map[string]bool{}
	mut out := [][]types.Value{}
	for row in rows {
		mut key := ''
		for value in row {
			key += types.encode(value)
			key += ' '
		}
		if key in seen {
			continue
		}
		seen[key] = true
		out << row
	}
	return out
}

fn window_rows(rows [][]types.Value, limit ?int, offset ?int) [][]types.Value {
	mut start := 0
	if off := offset {
		start = off
	}
	if start >= rows.len {
		return [][]types.Value{}
	}
	mut end := rows.len
	if lim := limit {
		end = start + lim
		if end > rows.len {
			end = rows.len
		}
	}
	return rows[start..end].clone()
}

struct SortableRow {
	sort_value types.Value
	desc       bool
	values     []types.Value
}

fn compare_sortable(a &SortableRow, b &SortableRow) int {
	c := cmp_typed_values(a.sort_value, b.sort_value)
	if a.desc {
		return -c
	}
	return c
}

struct SortableGroup {
	group_values []types.Value
	row          []types.Value
}

fn compare_sortable_group(a &SortableGroup, b &SortableGroup) int {
	for idx, value in a.group_values {
		if idx >= b.group_values.len {
			return 1
		}
		c := cmp_typed_values(value, b.group_values[idx])
		if c != 0 {
			return c
		}
	}
	return 0
}

// One named table inside an accumulated join scope.
struct JoinSide {
	name    string
	columns []vql.ColumnDef
	offset  int
}

fn split_ref(ref string) (string, string) {
	dot := ref.index('.') or { return '', ref }
	return ref[..dot], ref[dot + 1..]
}

// Resolves a column reference to a combined row position, or -1.
// Qualified references must match a side name.
// Unqualified references must be unambiguous across all sides.
fn resolve_side_position(ref string, sides []JoinSide) int {
	table, name := split_ref(ref)
	if table.len > 0 {
		for side in sides {
			if side.name == table {
				idx := column_index(side.columns, name)
				if idx >= 0 {
					return side.offset + idx
				}
				return -1
			}
		}
		return -1
	}
	mut found := -1
	for side in sides {
		idx := column_index(side.columns, name)
		if idx >= 0 {
			if found >= 0 {
				return -1
			}
			found = side.offset + idx
		}
	}
	return found
}

fn resolve_side_column(ref string, sides []JoinSide) ?vql.ColumnDef {
	table, name := split_ref(ref)
	for side in sides {
		if table.len > 0 && side.name != table {
			continue
		}
		if col := find_side_column(side.columns, name) {
			return col
		}
	}
	return none
}

fn find_side_column(schema []vql.ColumnDef, name string) ?vql.ColumnDef {
	for col in schema {
		if col.name == name {
			return col
		}
	}
	return none
}

fn eval_multi_comparison(cmp vql.Comparison, sides []JoinSide, row []types.Value) !bool {
	pos := resolve_side_position(cmp.column, sides)
	if pos < 0 {
		return error('unknown or ambiguous column ${cmp.column}')
	}
	col := resolve_side_column(cmp.column, sides) or {
		return error('unknown column ${cmp.column}')
	}
	if cmp.typ != col.typ {
		return error('type mismatch for column ${col.name}: expected ${syntax_type_name(col.typ)}, found ${syntax_type_name(cmp.typ)}')
	}
	if pos >= row.len {
		return error('row width mismatch in joined query')
	}
	operand := literal_to_value(cmp.value)
	return compare_values(row[pos], operand, cmp.op)
}

fn eval_multi_in_condition(node vql.InCondition, sides []JoinSide, row []types.Value) !bool {
	pos := resolve_side_position(node.column, sides)
	if pos < 0 {
		return error('unknown or ambiguous column ${node.column}')
	}
	col := resolve_side_column(node.column, sides) or {
		return error('unknown column ${node.column}')
	}
	if node.typ != col.typ {
		return error('type mismatch for column ${col.name}: expected ${syntax_type_name(col.typ)}, found ${syntax_type_name(node.typ)}')
	}
	for value in node.values {
		if compare_values(row[pos], literal_to_value(value), vql.CmpOp.eq)! {
			return true
		}
	}
	return false
}

fn eval_multi_condition(cond vql.Condition, sides []JoinSide, row []types.Value) !bool {
	mut results := []bool{}
	for node in cond.nodes {
		if node is vql.Comparison {
			results << eval_multi_comparison(node, sides, row)!
		} else if node is vql.GroupCondition {
			results << eval_multi_condition(node.cond, sides, row)!
		} else if node is vql.InCondition {
			results << eval_multi_in_condition(node, sides, row)!
		}
	}
	mut result := results[0]
	for idx, join_op in cond.joins {
		rhs := results[idx + 1]
		if join_op == vql.LogicOp.and_op {
			result = result && rhs
		} else {
			result = result || rhs
		}
	}
	return result
}

// Extends one partial row through the remaining join levels.
// Rights are hashed by ON key, so each level costs one bucket lookup.
fn extend_joins(level int, row []types.Value, sides []JoinSide, hashes []map[string][][]types.Value, left_positions []int, left_kinds []vql.JoinKind, mut matched [][]types.Value) {
	if level == hashes.len {
		matched << row.clone()
		return
	}
	key := types.encode(row[left_positions[level]])
	rights := hashes[level][key] or { [][]types.Value{} }
	if rights.len == 0 {
		if left_kinds[level] == vql.JoinKind.left {
			mut extended := row.clone()
			for col in sides[level + 1].columns {
				extended << zero_value(col.typ)
			}
			extend_joins(level + 1, extended, sides, hashes, left_positions, left_kinds, mut matched)
		}
		return
	}
	for right_row in rights {
		mut extended := row.clone()
		extended << right_row
		extend_joins(level + 1, extended, sides, hashes, left_positions, left_kinds, mut matched)
	}
}

fn execute_join_query(stmt vql.Query, db Database, mut outcomes []QueryResult) ! {
	base := get_table(db, stmt.table)!
	mut sides := [
		JoinSide{
			name:    stmt.table
			columns: base.columns
			offset:  0
		},
	]
	mut join_tables := []Table{}
	mut left_positions := []int{}
	mut right_indices := []int{}
	mut left_kinds := []vql.JoinKind{}
	for join in stmt.joins {
		joined := get_table(db, join.table)!
		left_pos := resolve_side_position(join.left_column, sides)
		if left_pos < 0 {
			return error('unknown or ambiguous column ${join.left_column}')
		}
		right_table, right_name := split_ref(join.right_column)
		if right_table.len > 0 && right_table != join.table {
			return error('column ${join.right_column} is not in table ${join.table}')
		}
		right_idx := column_index(joined.columns, right_name)
		if right_idx < 0 {
			return error('unknown column ${right_name} in table ${join.table}')
		}
		last := sides[sides.len - 1]
		sides << JoinSide{
			name:    join.table
			columns: joined.columns
			offset:  last.offset + last.columns.len
		}
		left_positions << left_pos
		right_indices << right_idx
		left_kinds << join.kind
		join_tables << joined
	}
	mut hashes := []map[string][][]types.Value{}
	for k, joined in join_tables {
		mut buckets := map[string][][]types.Value{}
		mut right_cursor := joined.row_store.cursor()
		for {
			has_more, located_row := right_cursor.next()!
			if !has_more {
				break
			}
			key := types.encode(located_row.values[right_indices[k]])
			mut bucket := buckets[key] or { [][]types.Value{} }
			bucket << located_row.values
			buckets[key] = bucket.clone()
		}
		hashes << buckets
	}
	mut joined_rows := [][]types.Value{}
	mut base_cursor := base.row_store.cursor()
	for {
		has_more, located_row := base_cursor.next()!
		if !has_more {
			break
		}
		extend_joins(0, located_row.values, sides, hashes, left_positions, left_kinds, mut joined_rows)
	}
	mut matched := [][]types.Value{}
	for row in joined_rows {
		mut include := true
		if cond := stmt.cond {
			include = eval_multi_condition(cond, sides, row)!
		}
		if include {
			matched << row
		}
	}
	mut resolved := []string{}
	mut select_positions := []int{}
	if stmt.all {
		for side in sides {
			for ci, col in side.columns {
				resolved << col.name
				select_positions << side.offset + ci
			}
		}
	} else {
		for ref in stmt.columns {
			pos := resolve_side_position(ref, sides)
			if pos < 0 {
				return error('unknown or ambiguous column ${ref}')
			}
			_, name := split_ref(ref)
			resolved << name
			select_positions << pos
		}
	}
	if order := stmt.order_by {
		order_pos := resolve_side_position(order.column, sides)
		if order_pos < 0 {
			return error('unknown or ambiguous column ${order.column}')
		}
		desc := order.order == vql.SortOrder.desc
		mut sortable := []SortableRow{}
		for row in matched {
			sortable << SortableRow{
				sort_value: row[order_pos]
				desc:       desc
				values:     row
			}
		}
		sortable.sort_with_compare(compare_sortable)
		mut ordered := [][]types.Value{}
		for item in sortable {
			ordered << item.values
		}
		matched = ordered.clone()
	}
	mut out_rows := [][]types.Value{}
	for row in matched {
		mut projected := []types.Value{}
		for pos in select_positions {
			projected << row[pos]
		}
		out_rows << projected
	}
	if stmt.distinct {
		out_rows = dedupe_rows(out_rows)
	}
	out_rows = window_rows(out_rows, stmt.limit, stmt.offset)
	outcomes << QueryResult{
		columns: resolved
		rows:    out_rows
	}
}

fn execute_query(stmt vql.Query, db Database, mut outcomes []QueryResult) ! {
	if stmt.joins.len > 0 {
		return execute_join_query(stmt, db, mut outcomes)
	}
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
	mut index_skipped := false
	if cond := stmt.cond {
		mut hash_done := false
		if eq_cmp := indexable_equality(table, cond) {
			if find_sorted_index_name_for_column(table, eq_cmp.column).len == 0 {
				mut use := true
				row_count := table.row_store.row_count()
				if row_count > small_table_rows {
					idx_name := find_index_name_for_column(table, eq_cmp.column)
					mut idx := table.indexes[idx_name] or {
						indexing.new_hash_index(idx_name, stmt.table, eq_cmp.column)
					}
					distinct := idx.distinct_count()
					mut estimated := f64(row_count) / 2.0
					if distinct > 0 {
						estimated = f64(row_count) / f64(distinct)
					}
					use = estimated < f64(row_count) * statistics.index_scan_threshold
				}
				if use {
					idx_name := find_index_name_for_column(table, eq_cmp.column)
					mut idx := table.indexes[idx_name] or { indexing.new_hash_index(idx_name, stmt.table, eq_cmp.column) }
					candidate_ids = idx.lookup(literal_to_value(eq_cmp.value))
					candidate_ids.sort()
					used_index = true
				} else {
					index_skipped = true
				}
				hash_done = true
			}
		}
		if !hash_done {
			if range_plan := indexable_range(table, cond) {
				mut use := true
				if db.stats_cache != unsafe { nil } {
					stats := db.stats_cache.get_or_compute(table)!
					estimate := statistics.estimate_range_matches(stats, range_plan.index_name_to_column(table), range_plan.has_lo, range_plan.lo, range_plan.has_hi, range_plan.hi)
					use = should_use_index(stats, estimate)
				}
				if use {
					mut idx := table.sorted_indexes[range_plan.index_name] or {
						indexing.new_btree_index(range_plan.index_name, stmt.table, '', 16)
					}
					candidate_ids = idx.lookup_range(range_plan.has_lo, range_plan.lo, range_plan.lo_inclusive, range_plan.has_hi, range_plan.hi, range_plan.hi_inclusive)
					candidate_ids.sort()
					used_index = true
				} else {
					index_skipped = true
				}
			}
		}
	}
	if stmt.aggregates.len > 0 {
		execute_aggregate(stmt, table, mut outcomes)!
		return
	}
	mut matched := [][]types.Value{}
	if used_index {
		located := table.row_store.scan_ids(candidate_ids)!
		for located_row in located {
			mut include := true
			if cond := stmt.cond {
				include = eval_condition(cond, table.columns, located_row.values, stmt.table)!
			}
			if include {
				matched << located_row.values
			}
		}
	} else {
		mut cursor := table.row_store.cursor()
		for {
			has_more, located_row := cursor.next()!
			if !has_more {
				break
			}
			mut include := true
			if cond := stmt.cond {
				include = eval_condition(cond, table.columns, located_row.values, stmt.table)!
			}
			if include {
				matched << located_row.values
			}
		}
	}
	if order := stmt.order_by {
		order_idx := column_index(table.columns, order.column)
		desc := order.order == vql.SortOrder.desc
		mut sortable := []SortableRow{}
		for row in matched {
			sortable << SortableRow{
				sort_value: row[order_idx]
				desc:       desc
				values:     row
			}
		}
		sortable.sort_with_compare(compare_sortable)
		mut ordered := [][]types.Value{}
		for item in sortable {
			ordered << item.values
		}
		matched = ordered.clone()
	}
	mut out_rows := [][]types.Value{}
	for row in matched {
		out_rows << project_row(row, resolved, table.columns)
	}
	if stmt.distinct {
		out_rows = dedupe_rows(out_rows)
	}
	out_rows = window_rows(out_rows, stmt.limit, stmt.offset)
	outcomes << QueryResult{
		columns:       resolved
		rows:          out_rows
		used_index:    used_index
		index_skipped: index_skipped
	}
}

fn execute_aggregate(stmt vql.Query, table Table, mut outcomes []QueryResult) ! {
	mut columns := []string{}
	for group_col in stmt.group_by {
		columns << group_col
	}
	mut agg_col_typs := []vql.ValType{}
	for agg in stmt.aggregates {
		columns << agg_column_name(agg)
		if agg.all {
			agg_col_typs << vql.ValType.int
			continue
		}
		col_idx := column_index(table.columns, agg.column)
		if col_idx < 0 {
			return error('unknown column ${agg.column} in table ${stmt.table}')
		}
		agg_col_typs << table.columns[col_idx].typ
	}
	mut groups := map[string]GroupState{}
	mut group_order := []string{}
	mut cursor := table.row_store.cursor()
	for {
		has_more, located_row := cursor.next()!
		if !has_more {
			break
		}
		if cond := stmt.cond {
			if !eval_condition(cond, table.columns, located_row.values, stmt.table)! {
				continue
			}
		}
		mut group_values := []types.Value{}
		mut key := ''
		for group_col in stmt.group_by {
			group_idx := column_index(table.columns, group_col)
			group_values << located_row.values[group_idx]
			key += types.encode(located_row.values[group_idx]) + ' '
		}
		if key !in groups {
			mut states := []AggState{}
			for ai in stmt.aggregates {
				_ = ai
				states << AggState{}
			}
			groups[key] = GroupState{
				group_values: group_values
				states:       states
			}
			group_order << key
		}
		mut group := groups[key] or { continue }
		for ai, agg in stmt.aggregates {
			mut state := group.states[ai]
			if agg.all {
				update_agg(mut state, agg, types.from_int(1))!
			} else {
				col_idx := column_index(table.columns, agg.column)
				update_agg(mut state, agg, located_row.values[col_idx])!
			}
			group.states[ai] = state
		}
		groups[key] = group
	}
	mut having_idx := -1
	if having := stmt.having {
		for ai, agg in stmt.aggregates {
			if agg.func == having.func && agg.column == having.column && agg.all == having.all {
				having_idx = ai
			}
		}
	}
	mut result_rows := [][]types.Value{}
	if stmt.group_by.len == 0 && groups.len == 0 {
		mut row := []types.Value{}
		for ai, agg in stmt.aggregates {
			row << finalize_agg(AggState{}, agg, agg_col_typs[ai])
		}
		mut include := true
		if having := stmt.having {
			if having_idx >= 0 {
				include = compare_values(row[having_idx], literal_to_value(having.value), having.op)!
			}
		}
		if include {
			result_rows << row
		}
	} else {
		mut ordered := []SortableGroup{}
		for key in group_order {
			group := groups[key] or { continue }
			mut row := []types.Value{}
			for value in group.group_values {
				row << value
			}
			for ai, agg in stmt.aggregates {
				row << finalize_agg(group.states[ai], agg, agg_col_typs[ai])
			}
			ordered << SortableGroup{
				group_values: group.group_values
				row:          row
			}
		}
		ordered.sort_with_compare(compare_sortable_group)
		for item in ordered {
			if having := stmt.having {
				if having_idx >= 0 {
					if !compare_values(item.row[stmt.group_by.len + having_idx], literal_to_value(having.value), having.op)! {
						continue
					}
				}
			}
			result_rows << item.row
		}
	}
	result_rows = window_rows(result_rows, stmt.limit, stmt.offset)
	outcomes << QueryResult{
		columns:    columns
		rows:       result_rows
		used_index: false
	}
}

struct RowUpdate {
	row_id i64
	old    []types.Value
	new    []types.Value
}

fn append_matching_update(table Table, stmt vql.Update, target_idxs []int, target_values []types.Value, located_row LocatedRow, mut updates []RowUpdate) ! {
	if !eval_condition(stmt.cond, table.columns, located_row.values, stmt.table)! {
		return
	}
	mut candidate := located_row.values.clone()
	for ti, target_idx in target_idxs {
		candidate[target_idx] = target_values[ti]
	}
	if 5 + encode_row(located_row.row_id, candidate).len > table.row_store.pool.chunk_capacity {
		return error('row too large for page in table ${table.name}')
	}
	updates << RowUpdate{
		row_id: located_row.row_id
		old:    located_row.values
		new:    candidate
	}
}

// Gathers and validates every row an update would change, without mutating the table.
fn gather_updates(table Table, stmt vql.Update) ![]RowUpdate {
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
	if cand_ids := index_candidate_ids(table, stmt.cond) {
		located := table.row_store.scan_ids(cand_ids)!
		for located_row in located {
			append_matching_update(table, stmt, target_idxs, target_values, located_row, mut updates)!
		}
	} else {
		mut cursor := table.row_store.cursor()
		for {
			has_more, located_row := cursor.next()!
			if !has_more {
				break
			}
			append_matching_update(table, stmt, target_idxs, target_values, located_row, mut updates)!
		}
	}
	for upd in updates {
		check_unique(table, upd.new, upd.row_id)!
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
	return updates
}

fn execute_update(stmt vql.Update, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	updates := gather_updates(table, stmt)!
	for upd in updates {
		index_remove_all(mut table, upd.row_id, upd.old)
		table.row_store.update(upd.row_id, upd.new)!
		index_add_all(mut table, upd.row_id, upd.new)
	}
	table.version++
	db.tables[stmt.table] = table
}

// Gathers the row ids a delete would remove, without mutating the table.
fn gather_delete_ids(table Table, stmt vql.Delete) ![]i64 {
	mut matching := []i64{}
	if cand_ids := index_candidate_ids(table, stmt.cond) {
		located := table.row_store.scan_ids(cand_ids)!
		for located_row in located {
			if eval_condition(stmt.cond, table.columns, located_row.values, stmt.table)! {
				matching << located_row.row_id
			}
		}
		return matching
	}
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
	return matching
}

fn execute_delete(stmt vql.Delete, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	matching := gather_delete_ids(table, stmt)!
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

fn execute_add_column(stmt vql.AddColumn, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	col := stmt.column
	for existing in table.columns {
		if existing.name == col.name {
			return error('column ${col.name} already exists in table ${stmt.table}')
		}
	}
	mut candidates := []RowUpdate{}
	mut cursor := table.row_store.cursor()
	for {
		has_more, located_row := cursor.next()!
		if !has_more {
			break
		}
		mut new_values := located_row.values.clone()
		if col.has_default {
			default_lit := col.default_value or { vql.Literal{ typ: col.typ } }
			new_values << literal_to_value(default_lit)
		} else if col.nullable {
			new_values << zero_value(col.typ)
		} else {
			return error('cannot add NOT NULL column ${col.name} without a DEFAULT to table ${stmt.table} with existing rows')
		}
		candidates << RowUpdate{
			row_id: located_row.row_id
			old:    located_row.values
			new:    new_values
		}
	}
	mut extended_schema := table.columns.clone()
	extended_schema << col
	for ci, existing_col in extended_schema {
		if !existing_col.unique && !existing_col.primary_key {
			continue
		}
		mut seen := map[string]bool{}
		for cand in candidates {
			key := types.encode(cand.new[ci])
			if key in seen {
				return error('unique constraint violated for column ${existing_col.name} in table ${stmt.table}')
			}
			seen[key] = true
		}
	}
	for cand in candidates {
		for check in col.checks {
			if !eval_condition(check, extended_schema, cand.new, stmt.table)! {
				return error('check constraint violated for column ${col.name} in table ${stmt.table}')
			}
		}
	}
	table.columns = extended_schema
	for cand in candidates {
		table.row_store.update(cand.row_id, cand.new)!
	}
	table.version++
	db.tables[stmt.table] = table
}

fn execute_drop_column(stmt vql.DropColumn, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	drop_idx := column_index(table.columns, stmt.column)
	if drop_idx < 0 {
		return error('unknown column ${stmt.column} in table ${stmt.table}')
	}
	if table.columns.len <= 1 {
		return error('cannot drop the only column ${stmt.column} in table ${stmt.table}')
	}
	mut kept := []vql.ColumnDef{}
	for ci, col in table.columns {
		if ci != drop_idx {
			kept << col
		}
	}
	mut ids := []i64{}
	mut cursor := table.row_store.cursor()
	for {
		has_more, located_row := cursor.next()!
		if !has_more {
			break
		}
		ids << located_row.row_id
	}
	for row_id in ids {
		values := table.row_store.get(row_id)!
		mut new_values := []types.Value{}
		for vi, value in values {
			if vi != drop_idx {
				new_values << value
			}
		}
		table.row_store.update(row_id, new_values)!
	}
	table.columns = kept
	table.version++
	db.tables[stmt.table] = table
}

fn execute_rename_column(stmt vql.RenameColumn, mut db Database) ! {
	mut table := get_table(db, stmt.table)!
	if column_index(table.columns, stmt.old_name) < 0 {
		return error('unknown column ${stmt.old_name} in table ${stmt.table}')
	}
	if column_index(table.columns, stmt.new_name) >= 0 {
		return error('column ${stmt.new_name} already exists in table ${stmt.table}')
	}
	mut renamed := []vql.ColumnDef{}
	for existing in table.columns {
		mut col := existing
		if col.name == stmt.old_name {
			col = col.with_name(stmt.new_name)
		}
		mut checks := []vql.Condition{}
		for check in col.checks {
			checks << vql.rename_condition_column(check, stmt.old_name, stmt.new_name)
		}
		col = col.with_checks(checks)
		renamed << col
	}
	table.columns = renamed
	for key in table.indexes.keys() {
		idx := table.indexes[key] or { continue }
		if idx.column == stmt.old_name {
			table.indexes[key] = idx.with_column(stmt.new_name)
		}
	}
	for key in table.sorted_indexes.keys() {
		idx := table.sorted_indexes[key] or { continue }
		if idx.column == stmt.old_name {
			table.sorted_indexes[key] = idx.with_column(stmt.new_name)
		}
	}
	table.version++
	db.tables[stmt.table] = table
}

// Checks that an insert, update, or delete would succeed, without mutating the database.
// Returns false for statements this fast path does not cover.
pub fn preflight_statement(db Database, stmt vql.Statement) !bool {
	if stmt is vql.Insert {
		table := get_table(db, stmt.table)!
		row := build_insert_row(table, stmt)!
		check_unique(table, row, i64(0))!
		check_constraints(table, row)!
		if 5 + encode_row(table.row_store.next_row_id, row).len > table.row_store.pool.chunk_capacity {
			return error('row too large for page in table ${table.name}')
		}
		return true
	}
	if stmt is vql.Update {
		table := get_table(db, stmt.table)!
		_ = gather_updates(table, stmt)!
		return true
	}
	if stmt is vql.Delete {
		table := get_table(db, stmt.table)!
		_ = gather_delete_ids(table, stmt)!
		return true
	}
	return false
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
	if stmt is vql.AddColumn {
		execute_add_column(stmt, mut db)!
		return
	}
	if stmt is vql.DropColumn {
		execute_drop_column(stmt, mut db)!
		return
	}
	if stmt is vql.RenameColumn {
		execute_rename_column(stmt, mut db)!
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
	return execute_prevalidated(mut db, program)!
}

// Executes a program against an in-memory database without validating it first.
// The caller must have validated the whole program against the current catalog.
// Transaction blocks keep their snapshot and rollback behavior.
pub fn execute_prevalidated(mut db Database, program vql.Program) ![]QueryResult {
	mut outcomes := []QueryResult{}
	for stmt in program.statements {
		execute_statement(stmt, mut db, mut outcomes)!
	}
	return outcomes
}
