module validation

import vql

fn type_name(t vql.ValType) string {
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

fn agg_func_name(func vql.AggFunc) string {
	mut name := ''
	match func {
		.count { name = 'COUNT' }
		.sum { name = 'SUM' }
		.min { name = 'MIN' }
		.max { name = 'MAX' }
		.avg { name = 'AVG' }
	}
	return name
}

fn condition_references_column(cond vql.Condition, name string) bool {
	for node in cond.nodes {
		if node is vql.Comparison {
			if node.column == name {
				return true
			}
		} else if node is vql.GroupCondition {
			if condition_references_column(node.cond, name) {
				return true
			}
		}
	}
	return false
}

fn find_column(schema []vql.ColumnDef, name string) ?vql.ColumnDef {
	for col in schema {
		if col.name == name {
			return col
		}
	}
	return none
}

fn require_table(catalog map[string][]vql.ColumnDef, table string) ![]vql.ColumnDef {
	cols := catalog[table] or {
		return error('unknown table ${table}')
	}
	return cols
}

fn validate_assignments(assignments []vql.TypedAssign, schema []vql.ColumnDef, table string) ! {
	for assign in assignments {
		col := find_column(schema, assign.column) or {
			return error('unknown column ${assign.column} in table ${table}')
		}
		if assign.typ != col.typ {
			return error('type mismatch for column ${col.name} in table ${table}: expected ${type_name(col.typ)}, found ${type_name(assign.typ)}')
		}
	}
}

fn split_ref(ref string) (string, string) {
	dot := ref.index('.') or { return '', ref }
	return ref[..dot], ref[dot + 1..]
}

// One named table schema participating in a query scope.
struct RefScope {
	name    string
	columns []vql.ColumnDef
}

fn resolve_scoped_ref(ref string, scopes []RefScope) !vql.ColumnDef {
	table, name := split_ref(ref)
	if table.len > 0 {
		for scope in scopes {
			if scope.name == table {
				return find_column(scope.columns, name) or {
					return error('unknown column ${name} in table ${table}')
				}
			}
		}
		return error('unknown table ${table} in column reference ${ref}')
	}
	mut found := []vql.ColumnDef{}
	for scope in scopes {
		if col := find_column(scope.columns, name) {
			found << col
		}
	}
	if found.len > 1 {
		return error('ambiguous column ${name}, qualify it with a table name')
	}
	if found.len == 1 {
		return found[0]
	}
	return error('unknown column ${name}')
}

fn resolve_side_ref(ref string, table_name string, schema []vql.ColumnDef) !vql.ColumnDef {
	table, name := split_ref(ref)
	if table.len > 0 && table != table_name {
		return error('column ${ref} is not in table ${table_name}')
	}
	return find_column(schema, name) or {
		return error('unknown column ${name} in table ${table_name}')
	}
}

fn validate_ordered_operator(col vql.ColumnDef, op vql.CmpOp) ! {
	if col.typ == vql.ValType.int || col.typ == vql.ValType.float {
		if op == vql.CmpOp.like {
			return error('invalid operator ${op_symbol(op)} for ${type_name(col.typ)} column ${col.name}')
		}
		return
	}
	if col.typ == vql.ValType.string {
		if op != vql.CmpOp.eq && op != vql.CmpOp.ne && op != vql.CmpOp.like {
			return error('invalid operator ${op_symbol(op)} for ${type_name(col.typ)} column ${col.name}')
		}
		return
	}
	if op != vql.CmpOp.eq && op != vql.CmpOp.ne {
		return error('invalid operator ${op_symbol(op)} for ${type_name(col.typ)} column ${col.name}')
	}
}

fn validate_join_condition(cond vql.Condition, scopes []RefScope) ! {
	for node in cond.nodes {
		if node is vql.Comparison {
			col := resolve_scoped_ref(node.column, scopes)!
			if node.typ != col.typ {
				return error('type mismatch for column ${col.name}: expected ${type_name(col.typ)}, found ${type_name(node.typ)}')
			}
			validate_ordered_operator(col, node.op)!
		} else if node is vql.GroupCondition {
			validate_join_condition(node.cond, scopes)!
		}
	}
}

fn validate_comparison(cmp vql.Comparison, schema []vql.ColumnDef, table string) ! {
	col := find_column(schema, cmp.column) or {
		return error('unknown column ${cmp.column} in table ${table}')
	}
	if cmp.typ != col.typ {
		return error('type mismatch for column ${col.name} in table ${table}: expected ${type_name(col.typ)}, found ${type_name(cmp.typ)}')
	}
	validate_ordered_operator(col, cmp.op) or {
		return error('${err.msg()} in table ${table}')
	}
}

fn validate_in_condition(node vql.InCondition, schema []vql.ColumnDef, table string) ! {
	col := find_column(schema, node.column) or {
		return error('unknown column ${node.column} in table ${table}')
	}
	if node.typ != col.typ {
		return error('type mismatch for column ${col.name} in table ${table}: expected ${type_name(col.typ)}, found ${type_name(node.typ)}')
	}
	for value in node.values {
		if value.typ != col.typ {
			return error('type mismatch for column ${col.name} in table ${table}: expected ${type_name(col.typ)}, found ${type_name(value.typ)}')
		}
	}
}

fn validate_condition(cond vql.Condition, schema []vql.ColumnDef, table string) ! {
	for node in cond.nodes {
		if node is vql.Comparison {
			validate_comparison(node, schema, table)!
		} else if node is vql.GroupCondition {
			validate_condition(node.cond, schema, table)!
		} else if node is vql.InCondition {
			validate_in_condition(node, schema, table)!
		}
	}
}

fn validate_statement(stmt vql.Statement, mut catalog map[string][]vql.ColumnDef, mut indexes []vql.CreateIndex) ! {
	if stmt is vql.CreateTable {
		if stmt.table in catalog {
			return error('table ${stmt.table} already exists')
		}
		mut primary_count := 0
		for col in stmt.columns {
			if col.primary_key {
				primary_count++
				if col.nullable {
					return error('primary key column ${col.name} cannot be NULL')
				}
			}
			if col.has_default {
				lit := col.default_value or {
					return error('column ${col.name} in table ${stmt.table} has a default flag without a value')
				}
				if lit.typ != col.typ {
					return error('type mismatch for column ${col.name} in table ${stmt.table}: expected ${type_name(col.typ)}, found ${type_name(lit.typ)}')
				}
			}
			for check in col.checks {
				validate_condition(check, stmt.columns, stmt.table)!
			}
		}
		if primary_count > 1 {
			return error('multiple primary keys in table ${stmt.table}')
		}
		catalog[stmt.table] = stmt.columns
		return
	}
	if stmt is vql.Insert {
		schema := require_table(catalog, stmt.table)!
		validate_assignments(stmt.assignments, schema, stmt.table)!
		mut assigned := []string{}
		for assign in stmt.assignments {
			assigned << assign.column
		}
		for col in schema {
			if col.name !in assigned && !col.has_default && !col.nullable {
				return error('missing assignment for column ${col.name} in table ${stmt.table}')
			}
		}
		return
	}
	if stmt is vql.Query {
		schema := require_table(catalog, stmt.table)!
		if stmt.joins.len > 0 {
			mut scopes := [
				RefScope{
					name:    stmt.table
					columns: schema
				},
			]
			for join in stmt.joins {
				join_schema := require_table(catalog, join.table)!
				accumulated := scopes.clone()
				left_col := resolve_scoped_ref(join.left_column, accumulated)!
				right_col := resolve_side_ref(join.right_column, join.table, join_schema)!
				if left_col.typ != right_col.typ {
					return error('JOIN ON type mismatch: ${left_col.name} is ${type_name(left_col.typ)} but ${right_col.name} is ${type_name(right_col.typ)}')
				}
				if join.typ != left_col.typ {
					return error('type mismatch in JOIN ON: expected ${type_name(left_col.typ)}, found ${type_name(join.typ)}')
				}
				scopes << RefScope{
					name:    join.table
					columns: join_schema
				}
			}
			if !stmt.all {
				for col_name in stmt.columns {
					_ := resolve_scoped_ref(col_name, scopes)!
				}
			}
			if order := stmt.order_by {
				_ := resolve_scoped_ref(order.column, scopes)!
			}
			if cond := stmt.cond {
				validate_join_condition(cond, scopes)!
			}
			return
		}
		if !stmt.all {
			for col_name in stmt.columns {
				find_column(schema, col_name) or {
					return error('unknown column ${col_name} in table ${stmt.table}')
				}
			}
		}
		for agg in stmt.aggregates {
			if agg.all {
				continue
			}
			col := find_column(schema, agg.column) or {
				return error('unknown column ${agg.column} in table ${stmt.table}')
			}
			if agg.func == vql.AggFunc.sum || agg.func == vql.AggFunc.avg {
				if col.typ != vql.ValType.int && col.typ != vql.ValType.float {
					return error('aggregate ${agg_func_name(agg.func)} requires a numeric column, found ${type_name(col.typ)} column ${col.name}')
				}
			}
			if agg.func == vql.AggFunc.min || agg.func == vql.AggFunc.max {
				if col.typ == vql.ValType.bool {
					return error('aggregate ${agg_func_name(agg.func)} requires an ordered column, found ${type_name(col.typ)} column ${col.name}')
				}
			}
		}
		for group_col in stmt.group_by {
			find_column(schema, group_col) or {
				return error('unknown column ${group_col} in table ${stmt.table}')
			}
		}
		if having := stmt.having {
			mut found := false
			mut agg_typ := vql.ValType.int
			for agg in stmt.aggregates {
				if agg.func == having.func && agg.column == having.column && agg.all == having.all {
					found = true
					match agg.func {
						.count { agg_typ = .int }
						.avg { agg_typ = .float }
						else {
							col := find_column(schema, agg.column) or {
								return error('unknown column ${agg.column} in table ${stmt.table}')
							}
							agg_typ = col.typ
						}
					}
				}
			}
			if !found {
				return error('HAVING aggregate must also appear in the select list')
			}
			if having.typ != agg_typ {
				return error('type mismatch in HAVING: expected ${type_name(agg_typ)}, found ${type_name(having.typ)}')
			}
		}
		if order := stmt.order_by {
			find_column(schema, order.column) or {
				return error('unknown column ${order.column} in table ${stmt.table}')
			}
		}
		cond := stmt.cond or { return }
		validate_condition(cond, schema, stmt.table)!
		return
	}
	if stmt is vql.Update {
		schema := require_table(catalog, stmt.table)!
		validate_assignments(stmt.assignments, schema, stmt.table)!
		validate_condition(stmt.cond, schema, stmt.table)!
		return
	}
	if stmt is vql.Delete {
		schema := require_table(catalog, stmt.table)!
		validate_condition(stmt.cond, schema, stmt.table)!
		return
	}
	if stmt is vql.Describe {
		require_table(catalog, stmt.table)!
		return
	}
	if stmt is vql.DropTable {
		require_table(catalog, stmt.table)!
		catalog.delete(stmt.table)
		mut kept_indexes := []vql.CreateIndex{}
		for existing in indexes {
			if existing.table != stmt.table {
				kept_indexes << existing
			}
		}
		indexes = kept_indexes.clone()
		return
	}
	if stmt is vql.AddColumn {
		schema := require_table(catalog, stmt.table)!
		col := stmt.column
		for existing in schema {
			if existing.name == col.name {
				return error('column ${col.name} already exists in table ${stmt.table}')
			}
			if col.primary_key && existing.primary_key {
				return error('multiple primary keys in table ${stmt.table}')
			}
		}
		if col.nullable && col.primary_key {
			return error('primary key column ${col.name} cannot be NULL')
		}
		if col.has_default {
			lit := col.default_value or {
				return error('column ${col.name} in table ${stmt.table} has a default flag without a value')
			}
			if lit.typ != col.typ {
				return error('type mismatch for column ${col.name} in table ${stmt.table}: expected ${type_name(col.typ)}, found ${type_name(lit.typ)}')
			}
		}
		mut extended := schema.clone()
		extended << col
		for check in col.checks {
			validate_condition(check, extended, stmt.table)!
		}
		catalog[stmt.table] = extended
		return
	}
	if stmt is vql.DropColumn {
		schema := require_table(catalog, stmt.table)!
		mut found := false
		for existing in schema {
			if existing.name == stmt.column {
				found = true
				if existing.primary_key {
					return error('cannot drop primary key column ${stmt.column} in table ${stmt.table}')
				}
			}
			for check in existing.checks {
				if condition_references_column(check, stmt.column) {
					return error('cannot drop column ${stmt.column}, it is referenced by a check constraint on ${existing.name}')
				}
			}
		}
		if !found {
			return error('unknown column ${stmt.column} in table ${stmt.table}')
		}
		if schema.len <= 1 {
			return error('cannot drop the only column ${stmt.column} in table ${stmt.table}')
		}
		for existing_index in indexes {
			if existing_index.table == stmt.table && existing_index.column == stmt.column {
				return error('cannot drop column ${stmt.column}, index ${existing_index.name} depends on it')
			}
		}
		mut kept := []vql.ColumnDef{}
		for existing in schema {
			if existing.name != stmt.column {
				kept << existing
			}
		}
		catalog[stmt.table] = kept
		return
	}
	if stmt is vql.RenameColumn {
		schema := require_table(catalog, stmt.table)!
		mut found := false
		for existing in schema {
			if existing.name == stmt.new_name {
				return error('column ${stmt.new_name} already exists in table ${stmt.table}')
			}
			if existing.name == stmt.old_name {
				found = true
			}
		}
		if !found {
			return error('unknown column ${stmt.old_name} in table ${stmt.table}')
		}
		mut renamed := []vql.ColumnDef{}
		for existing in schema {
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
		catalog[stmt.table] = renamed
		for idx, existing_index in indexes {
			if existing_index.table == stmt.table && existing_index.column == stmt.old_name {
				indexes[idx] = vql.CreateIndex{
					name:   existing_index.name
					table:  existing_index.table
					column: stmt.new_name
					kind:   existing_index.kind
				}
			}
		}
		return
	}
	if stmt is vql.CreateIndex {
		schema := require_table(catalog, stmt.table)!
		find_column(schema, stmt.column) or {
			return error('unknown column ${stmt.column} in table ${stmt.table}')
		}
		for existing in indexes {
			if existing.name == stmt.name {
				return error('index ${stmt.name} already exists')
			}
			if existing.table == stmt.table && existing.column == stmt.column {
				return error('index already exists for table ${stmt.table} column ${stmt.column}')
			}
		}
		indexes << stmt
		return
	}
	if stmt is vql.DropIndex {
		mut found := false
		mut kept_indexes := []vql.CreateIndex{}
		for existing in indexes {
			if existing.name == stmt.name {
				found = true
			} else {
				kept_indexes << existing
			}
		}
		if !found {
			return error('unknown index ${stmt.name}')
		}
		indexes = kept_indexes.clone()
		return
	}
	if stmt is vql.TxBlock {
		for inner in stmt.statements {
			validate_statement(inner, mut catalog, mut indexes)!
		}
		return
	}
}

// Validates a parsed program against a table catalog.
// Unknown tables and columns, type mismatches against the schema,
// invalid operators for a column type, and incomplete inserts are validation errors.
// Duplicate assignments and columns are parse errors and are not rechecked here.
// Create and drop statements update the working catalog in program order.
pub fn validate(program vql.Program, catalog map[string][]vql.ColumnDef) ! {
	return validate_with_indexes(program, catalog, []vql.CreateIndex{})
}

// Validates a program against a table catalog and a set of existing index definitions.
// Index names must be unique across the database.
// Only one index may exist for a given table and column.
pub fn validate_with_indexes(program vql.Program, catalog map[string][]vql.ColumnDef, existing_indexes []vql.CreateIndex) ! {
	mut working := map[string][]vql.ColumnDef{}
	for name, cols in catalog {
		working[name] = cols
	}
	mut working_indexes := existing_indexes.clone()
	for stmt in program.statements {
		validate_statement(stmt, mut working, mut working_indexes)!
	}
}
