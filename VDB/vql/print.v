module vql

import types

fn syntax_type_name(t ValType) string {
	mut name := ''
	match t {
		.int { name = 'i64' }
		.string { name = 'str' }
		.bool { name = 'bool' }
		.float { name = 'f64' }
	}
	return name
}

fn op_symbol(op CmpOp) string {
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

fn agg_func_name(func AggFunc) string {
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

fn literal_text(lit Literal) string {
	mut out := ''
	match lit.typ {
		.int { out = '${lit.int_value}' }
		.string { out = '"${types.escape_string(lit.string_value)}"' }
		.bool {
			if lit.bool_value {
				out = 'true'
			} else {
				out = 'false'
			}
		}
		.float { out = types.format_float(lit.float_value) }
	}
	return out
}

fn typed_assign_text(assign TypedAssign) string {
	return '${assign.column} /${syntax_type_name(assign.typ)}/ = ${literal_text(assign.value)}'
}

fn comparison_text(cmp Comparison) string {
	return '${cmp.column} /${syntax_type_name(cmp.typ)}/ ${op_symbol(cmp.op)} ${literal_text(cmp.value)}'
}

fn node_text(node CondNode) string {
	if node is Comparison {
		return comparison_text(node)
	}
	if node is InCondition {
		mut values := []string{}
		for value in node.values {
			values << literal_text(value)
		}
		return '${node.column} /${syntax_type_name(node.typ)}/ IN (${values.join(', ')})'
	}
	if node is GroupCondition {
		return '(${condition_text(node.cond)})'
	}
	return ''
}

// Serializes a condition to canonical VQL text.
pub fn condition_to_vql(cond Condition) string {
	return condition_text(cond)
}

fn condition_text(cond Condition) string {
	mut out := ''
	for idx, node in cond.nodes {
		if idx > 0 {
			mut join := LogicOp.and_op
			if idx - 1 < cond.joins.len {
				join = cond.joins[idx - 1]
			}
			if join == LogicOp.and_op {
				out += ' AND '
			} else {
				out += ' OR '
			}
		}
		out += node_text(node)
	}
	return out
}

fn statement_lines(stmt Statement, indent int) []string {
	prefix := '\t'.repeat(indent)
	pad := '\t'.repeat(indent + 1)
	if stmt is CreateTable {
		mut lines := ['${prefix}TABLE.CREATE ${stmt.table}/']
		for col in stmt.columns {
			mut cline := '${pad}${col.name} /${syntax_type_name(col.typ)}/'
			if col.primary_key {
				cline += ' PRIMARY KEY'
			}
			if col.unique {
				cline += ' UNIQUE'
			}
			if col.nullable {
				cline += ' NULL'
			} else {
				cline += ' NOT NULL'
			}
			if col.has_default {
				default_lit := col.default_value or { Literal{ typ: col.typ } }
				cline += ' DEFAULT ${literal_text(default_lit)}'
			}
			for check in col.checks {
				cline += ' CHECK ${condition_text(check)}'
			}
			cline += '/'
			lines << cline
		}
		lines << '${prefix}TABLE/'
		return lines
	}
	if stmt is Insert {
		mut lines := ['${prefix}DATA.INSERT INTO ${stmt.table}/']
		for assign in stmt.assignments {
			lines << '${pad}${typed_assign_text(assign)}/'
		}
		lines << '${prefix}DATA/'
		return lines
	}
	if stmt is Query {
		mut items := []string{}
		if stmt.all {
			items << 'ALL'
		}
		for col in stmt.columns {
			items << col
		}
		for agg in stmt.aggregates {
			mut name := agg_func_name(agg.func)
			if agg.all {
				name += ' ALL'
			} else {
				name += ' ${agg.column}'
			}
			items << name
		}
		mut line := '${prefix}DATA.QUERY '
		if stmt.distinct {
			line += 'DISTINCT '
		}
		line += '${items.join(', ')} FROM ${stmt.table}'
		for join in stmt.joins {
			if join.kind == JoinKind.left {
				line += ' LEFT JOIN ${join.table}'
			} else {
				line += ' JOIN ${join.table}'
			}
			line += ' ON ${join.left_column} /${syntax_type_name(join.typ)}/ == ${join.right_column}'
		}
		if cond := stmt.cond {
			line += ' WHERE ${condition_text(cond)}'
		}
		if stmt.group_by.len > 0 {
			line += ' GROUP BY ${stmt.group_by.join(', ')}'
		}
		if having := stmt.having {
			mut hname := agg_func_name(having.func)
			if having.all {
				hname += ' ALL'
			} else {
				hname += ' ${having.column}'
			}
			line += ' HAVING ${hname} /${syntax_type_name(having.typ)}/ ${op_symbol(having.op)} ${literal_text(having.value)}'
		}
		if order := stmt.order_by {
			line += ' ORDER BY ${order.column}'
			if order.order == SortOrder.desc {
				line += ' DESC'
			}
		}
		if limit := stmt.limit {
			line += ' LIMIT ${limit}'
		}
		if offset := stmt.offset {
			line += ' OFFSET ${offset}'
		}
		line += '/'
		return [line]
	}
	if stmt is Update {
		mut assigns := []string{}
		for assign in stmt.assignments {
			assigns << typed_assign_text(assign)
		}
		return ['${prefix}DATA.UPDATE ${stmt.table} SET ${assigns.join(', ')} WHERE ${condition_text(stmt.cond)}/']
	}
	if stmt is Delete {
		return ['${prefix}DATA.DELETE FROM ${stmt.table} WHERE ${condition_text(stmt.cond)}/']
	}
	if stmt is Describe {
		return ['${prefix}TABLE.DESCRIBE ${stmt.table}/']
	}
	if stmt is DropTable {
		return ['${prefix}TABLE.DROP ${stmt.table} CONFIRM/']
	}
	if stmt is AddColumn {
		col := stmt.column
		mut cline := '${prefix}TABLE.ALTER ${stmt.table} ADD COLUMN ${col.name} /${syntax_type_name(col.typ)}/'
		if col.primary_key {
			cline += ' PRIMARY KEY'
		}
		if col.unique {
			cline += ' UNIQUE'
		}
		if col.nullable {
			cline += ' NULL'
		} else {
			cline += ' NOT NULL'
		}
		if col.has_default {
			default_lit := col.default_value or { Literal{ typ: col.typ } }
			cline += ' DEFAULT ${literal_text(default_lit)}'
		}
		for check in col.checks {
			cline += ' CHECK ${condition_text(check)}'
		}
		cline += '/'
		return [cline]
	}
	if stmt is DropColumn {
		return ['${prefix}TABLE.ALTER ${stmt.table} DROP COLUMN ${stmt.column}/']
	}
	if stmt is RenameColumn {
		return ['${prefix}TABLE.ALTER ${stmt.table} RENAME COLUMN ${stmt.old_name} TO ${stmt.new_name}/']
	}
	if stmt is CreateIndex {
		mut line := '${prefix}INDEX.CREATE ${stmt.name} ON ${stmt.table} (${stmt.column})'
		if stmt.kind == IndexKind.btree {
			line += ' BTREE'
		}
		line += '/'
		return [line]
	}
	if stmt is DropIndex {
		return ['${prefix}INDEX.DROP ${stmt.name}/']
	}
	if stmt is TxBlock {
		mut lines := ['${prefix}TX.BEGIN/']
		for inner in stmt.statements {
			lines << statement_lines(inner, indent + 1)
		}
		if stmt.outcome == TxOutcome.commit {
			lines << '${pad}TX.COMMIT/'
		} else {
			lines << '${pad}TX.ROLLBACK/'
		}
		lines << '${prefix}TX/'
		return lines
	}
	return []
}

// Serializes one statement to canonical VQL text without a trailing newline.
// The output parses back to an equal statement for parser-produced ASTs.
pub fn statement_to_vql(stmt Statement) string {
	return statement_lines(stmt, 0).join('\n')
}

// Serializes a program to canonical VQL text without a trailing newline.
pub fn program_to_vql(program Program) string {
	mut lines := []string{}
	for stmt in program.statements {
		lines << statement_lines(stmt, 0)
	}
	return lines.join('\n')
}
