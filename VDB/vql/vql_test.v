module vql

fn prog(lines []string) string {
	return lines.join('\n')
}

fn must_parse(input string) Program {
	return parse(input) or { panic(err.msg()) }
}

fn parse_err(input string) string {
	parse(input) or { return err.msg() }
	return ''
}

fn as_create(s Statement) CreateTable {
	if s is CreateTable {
		return s
	}
	panic('statement is not CreateTable')
}

fn as_insert(s Statement) Insert {
	if s is Insert {
		return s
	}
	panic('statement is not Insert')
}

fn as_query(s Statement) Query {
	if s is Query {
		return s
	}
	panic('statement is not Query')
}

fn as_update(s Statement) Update {
	if s is Update {
		return s
	}
	panic('statement is not Update')
}

fn as_delete(s Statement) Delete {
	if s is Delete {
		return s
	}
	panic('statement is not Delete')
}

fn as_comparison(n CondNode) Comparison {
	if n is Comparison {
		return n
	}
	panic('node is not Comparison')
}

fn as_group(n CondNode) GroupCondition {
	if n is GroupCondition {
		return n
	}
	panic('node is not GroupCondition')
}

fn as_tx(s Statement) TxBlock {
	if s is TxBlock {
		return s
	}
	panic('statement is not TxBlock')
}

fn full_program() string {
	return prog([
		'TABLE.CREATE users/',
		'\tid /i64/ NOT NULL/',
		'\tname /str/ NOT NULL/',
		'\tage /i64/ NOT NULL/',
		'\tactive /bool/ NOT NULL/',
		'\tscore /f64/ NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'\tage /i64/ = 36/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 3.5/',
		'DATA/',
		'DATA.QUERY name, age FROM users WHERE age /i64/ >= 18 AND active /bool/ == true/',
		'DATA.QUERY ALL FROM users WHERE id /i64/ == 1/',
		'DATA.UPDATE users SET age /i64/ = 37 WHERE id /i64/ == 1/',
		'DATA.DELETE FROM users WHERE id /i64/ == 1/',
		'TABLE.DESCRIBE users/',
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 2/',
		'\t\tname /str/ = "Bo"/',
		'\t\tage /i64/ = 28/',
		'\t\tactive /bool/ = false/',
		'\t\tscore /f64/ = 1.5/',
		'\tDATA/',
		'\tTX.COMMIT/',
		'TX/',
		'TABLE.DROP users CONFIRM/',
	])
}

fn test_full_program_parses() {
	p := must_parse(full_program())
	assert p.statements.len == 9
	create := as_create(p.statements[0])
	assert create.table == 'users'
	assert create.columns.len == 5
	assert create.columns[0].name == 'id'
	assert create.columns[0].typ == ValType.int
	assert create.columns[1].typ == ValType.string
	assert create.columns[3].typ == ValType.bool
	assert create.columns[4].typ == ValType.float
	insert := as_insert(p.statements[1])
	assert insert.table == 'users'
	assert insert.assignments.len == 5
	assert insert.assignments[0].value.int_value == 1
	assert insert.assignments[1].value.string_value == 'Ada'
	assert insert.assignments[1].typ == ValType.string
	assert insert.assignments[3].value.bool_value == true
	assert insert.assignments[4].value.float_value == 3.5
	query := as_query(p.statements[2])
	assert query.all == false
	assert query.columns.len == 2
	assert query.columns[0] == 'name'
	assert query.columns[1] == 'age'
	cond := query.cond or { panic('query condition missing') }
	assert cond.nodes.len == 2
	assert cond.joins.len == 1
	assert cond.joins[0] == LogicOp.and_op
	assert as_comparison(cond.nodes[0]).column == 'age'
	assert as_comparison(cond.nodes[0]).op == CmpOp.ge
	assert as_comparison(cond.nodes[0]).value.int_value == 18
	assert as_comparison(cond.nodes[1]).column == 'active'
	assert as_comparison(cond.nodes[1]).op == CmpOp.eq
	assert as_comparison(cond.nodes[1]).value.bool_value == true
	query_all := as_query(p.statements[3])
	assert query_all.all == true
	assert query_all.columns.len == 0
	update := as_update(p.statements[4])
	assert update.table == 'users'
	assert update.assignments.len == 1
	assert update.assignments[0].column == 'age'
	assert update.assignments[0].value.int_value == 37
	assert update.cond.nodes.len == 1
	delete := as_delete(p.statements[5])
	assert delete.table == 'users'
	assert as_comparison(delete.cond.nodes[0]).column == 'id'
	if p.statements[6] is Describe {
		assert (p.statements[6] as Describe).table == 'users'
	} else {
		assert false
	}
	tx := as_tx(p.statements[7])
	assert tx.outcome == TxOutcome.commit
	assert tx.statements.len == 1
	inner := as_insert(tx.statements[0])
	assert inner.assignments.len == 5
	assert inner.assignments[1].value.string_value == 'Bo'
	if p.statements[8] is DropTable {
		assert (p.statements[8] as DropTable).table == 'users'
	} else {
		assert false
	}
}

fn test_comments_and_semicolon_in_string() {
	input := prog([
		'; a leading comment',
		'DATA.INSERT INTO users/',
		'\tname /str/ = "a;b"/ ; trailing comment',
		'DATA/',
	])
	p := must_parse(input)
	insert := as_insert(p.statements[0])
	assert insert.assignments[0].value.string_value == 'a;b'
}

fn test_rollback_outcome() {
	input := prog([
		'TX.BEGIN/',
		'\tDATA.DELETE FROM users WHERE id /i64/ == 1/',
		'\tTX.ROLLBACK/',
		'TX/',
	])
	p := must_parse(input)
	tx := as_tx(p.statements[0])
	assert tx.outcome == TxOutcome.rollback
	assert tx.statements.len == 1
}

fn test_query_without_where_parses() {
	p := must_parse('DATA.QUERY ALL FROM users/')
	q := as_query(p.statements[0])
	assert q.all == true
	assert q.cond == none
}

fn test_lexer_string_escapes() {
	input := 'DATA.QUERY ALL FROM users WHERE name /str/ == "a\\nb\\t\\"q\\"\\\\"/'
	tokens := tokenize(input) or { panic(err.msg()) }
	mut found := false
	for tok in tokens {
		if tok.kind == .string_lit {
			found = true
			assert tok.string_value == 'a\nb\t"q"\\'
		}
	}
	assert found
}

fn test_negative_numbers() {
	input := prog([
		'DATA.INSERT INTO t/',
		'\ta /i64/ = -5/',
		'\tb /f64/ = -1.25/',
		'DATA/',
	])
	p := must_parse(input)
	insert := as_insert(p.statements[0])
	assert insert.assignments[0].value.int_value == -5
	assert insert.assignments[1].value.float_value == -1.25
}

fn test_i64_minimum() {
	input := prog([
		'DATA.INSERT INTO t/',
		'\ta /i64/ = -9223372036854775808/',
		'DATA/',
	])
	p := must_parse(input)
	insert := as_insert(p.statements[0])
	assert insert.assignments[0].value.int_value == -9223372036854775807 - 1
}

fn test_empty_program_rejected() {
	assert parse_err('').contains('empty program')
	assert parse_err('; only a comment\n').contains('empty program')
}

fn test_lowercase_namespace_rejected() {
	input := prog(['table.DESCRIBE users/'])
	assert parse_err(input).contains('unknown namespace')
}

fn test_missing_terminator_rejected() {
	assert parse_err('TABLE.DESCRIBE users').contains('expected')
}

fn test_delete_requires_where() {
	assert parse_err('DATA.DELETE FROM users/').contains('requires a WHERE')
}

fn test_update_requires_where() {
	assert parse_err('DATA.UPDATE users SET age /i64/ = 37/').contains('requires a WHERE')
}

fn test_drop_requires_confirm() {
	assert parse_err('TABLE.DROP users/').contains('CONFIRM')
}

fn test_insert_duplicate_column_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tid /i64/ = 2/',
		'DATA/',
	])
	assert parse_err(input).contains('duplicate assignment')
}

fn test_create_duplicate_column_rejected() {
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64/ NOT NULL/',
		'\tid /i64/ NOT NULL/',
		'TABLE/',
	])
	assert parse_err(input).contains('duplicate column')
}

fn test_create_requires_column() {
	input := prog(['TABLE.CREATE users/', 'TABLE/'])
	assert parse_err(input).contains('at least one column')
}

fn test_type_literal_mismatch_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /str/ = 1/',
		'DATA/',
	])
	assert parse_err(input).contains('expected a string literal')
}

fn test_float_requires_decimal_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tscore /f64/ = 3/',
		'DATA/',
	])
	assert parse_err(input).contains('f64 float literal')
}

fn test_int_overflow_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 9999999999999999999999/',
		'DATA/',
	])
	assert parse_err(input).contains('out of i64 range')
}

fn test_space_indentation_rejected() {
	assert parse_err(' TABLE.DESCRIBE users/').contains('tabs')
}

fn test_unterminated_block_rejected() {
	input := prog(['TABLE.CREATE users/', '\tid /i64/ NOT NULL/'])
	assert parse_err(input).contains('unterminated TABLE.CREATE')
}

fn test_tx_without_outcome_rejected() {
	input := prog([
		'TX.BEGIN/',
		'\tDATA.QUERY ALL FROM users/',
		'TX/',
	])
	assert parse_err(input).contains('without TX.COMMIT')
}

fn test_nested_tx_rejected() {
	input := prog([
		'TX.BEGIN/',
		'\tTX.BEGIN/',
		'\tTX.COMMIT/',
		'TX/',
	])
	assert parse_err(input).contains('nested TX')
}

fn test_reserved_namespace_rejected() {
	assert parse_err('STORAGE.OPEN users/').contains('reserved')
}

fn test_wrong_block_indent_rejected() {
	input := prog(['TABLE.CREATE users/', '\t\tid /i64//', 'TABLE/'])
	assert parse_err(input).contains('exactly one tab')
}

fn test_two_instructions_one_line_rejected() {
	input := 'TABLE.DESCRIBE users/ TABLE.DESCRIBE users/'
	assert parse_err(input).contains('after terminator')
}

fn test_parenthesis_rejected() {
	assert parse_err('DATA.QUERY (name) FROM users/').contains('lowercase identifier')
}

fn test_single_quoted_string_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		"\tname /str/ = 'Ada'/",
		'DATA/',
	])
	assert parse_err(input).contains('unexpected character')
}

fn test_tx_outcome_outside_block_rejected() {
	assert parse_err('TX.COMMIT/').contains('only allowed inside a TX block')
}

fn test_unknown_opcode_rejected() {
	assert parse_err('DATA.FROB users/').contains('unknown DATA opcode')
}

fn test_assignment_equals_in_where_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE id /i64/ = 1/'
	assert parse_err(input).contains('comparison operator')
}

fn test_unknown_type_rejected() {
	input := prog(['TABLE.CREATE users/', '\tid /i32//', 'TABLE/'])
	assert parse_err(input).contains('unknown type')
}

fn test_uppercase_bool_literal_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tactive /bool/ = TRUE/',
		'DATA/',
	])
	assert parse_err(input).contains('bool literal')
}

fn test_bracketed_and_then_or_parses() {
	input := 'DATA.QUERY ALL FROM users WHERE (age /i64/ >= 18 AND active /bool/ == true) OR id /i64/ == 1/'
	p := must_parse(input)
	q := as_query(p.statements[0])
	cond := q.cond or { panic('query condition missing') }
	assert cond.nodes.len == 2
	assert cond.joins.len == 1
	assert cond.joins[0] == LogicOp.or_op
	group := as_group(cond.nodes[0])
	assert group.cond.nodes.len == 2
	assert group.cond.joins[0] == LogicOp.and_op
	assert as_comparison(group.cond.nodes[0]).column == 'age'
	assert as_comparison(cond.nodes[1]).column == 'id'
}

fn test_bracketed_and_or_parses() {
	input := 'DATA.QUERY ALL FROM users WHERE age /i64/ >= 18 AND (id /i64/ == 1 OR name /str/ == "Bo")/'
	p := must_parse(input)
	q := as_query(p.statements[0])
	cond := q.cond or { panic('query condition missing') }
	assert cond.nodes.len == 2
	assert cond.joins[0] == LogicOp.and_op
	group := as_group(cond.nodes[1])
	assert group.cond.nodes.len == 2
	assert group.cond.joins[0] == LogicOp.or_op
}

fn test_mixed_and_or_without_brackets_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE age /i64/ >= 18 AND active /bool/ == true OR id /i64/ == 1/'
	assert parse_err(input).contains('brackets')
}

fn test_pure_or_chain_parses() {
	input := 'DATA.QUERY ALL FROM users WHERE id /i64/ == 1 OR id /i64/ == 2 OR id /i64/ == 3/'
	p := must_parse(input)
	q := as_query(p.statements[0])
	cond := q.cond or { panic('query condition missing') }
	assert cond.nodes.len == 3
	assert cond.joins.len == 2
	assert cond.joins[0] == LogicOp.or_op
	assert cond.joins[1] == LogicOp.or_op
}

fn test_empty_condition_group_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE ()/'
	assert parse_err(input).contains('empty condition group')
}

fn test_unclosed_condition_group_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE (age /i64/ >= 18/'
	assert parse_err(input).contains('close condition group')
}

fn test_float_overflow_rejected() {
	line := '\tscore /f64/ = ' + '9'.repeat(400) + '.0/'
	input := prog(['DATA.INSERT INTO users/', line, 'DATA/'])
	assert parse_err(input).contains('out of f64 range')
}

fn test_empty_string_allowed() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tname /str/ = ""/',
		'DATA/',
	])
	p := must_parse(input)
	insert := as_insert(p.statements[0])
	assert insert.assignments[0].value.string_value == ''
}

fn test_unicode_string_allowed() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tname /str/ = "héllo 🌍"/',
		'DATA/',
	])
	p := must_parse(input)
	insert := as_insert(p.statements[0])
	assert insert.assignments[0].value.string_value == 'héllo 🌍'
}

fn test_printer_roundtrip_full_program() {
	input := full_program()
	printed_once := program_to_vql(must_parse(input))
	printed_twice := program_to_vql(must_parse(printed_once))
	assert printed_once == printed_twice
	assert printed_once == input.trim_space()
}

fn test_printer_keeps_brackets() {
	input := 'DATA.QUERY ALL FROM users WHERE (age /i64/ >= 18 AND active /bool/ == true) OR id /i64/ == 1/'
	printed := program_to_vql(must_parse(input))
	assert printed.contains('(age /i64/ >= 18 AND active /bool/ == true) OR id /i64/ == 1')
}

fn test_printer_escapes_strings() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tname /str/ = "a\\nb\\t\\"q\\"\\\\;x"/',
		'DATA/',
	])
	p := must_parse(input)
	original := as_insert(p.statements[0]).assignments[0].value.string_value
	printed := program_to_vql(p)
	assert printed.contains('a\\nb\\t\\"q\\"\\\\;x')
	reparsed := must_parse(printed)
	assert as_insert(reparsed.statements[0]).assignments[0].value.string_value == original
}

fn test_printer_float_formats() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tscore /f64/ = 1.0/',
		'DATA/',
	])
	printed := program_to_vql(must_parse(input))
	assert printed.contains('score /f64/ = 1.0/')
}

fn test_index_statements_parse_and_print() {
	input := prog([
		'INDEX.CREATE users_id ON users (id)/',
		'INDEX.DROP users_id/',
	])
	p := must_parse(input)
	assert p.statements.len == 2
	if p.statements[0] is CreateIndex {
		ci := p.statements[0] as CreateIndex
		assert ci.name == 'users_id'
		assert ci.table == 'users'
		assert ci.column == 'id'
	} else {
		assert false
	}
	if p.statements[1] is DropIndex {
		assert (p.statements[1] as DropIndex).name == 'users_id'
	} else {
		assert false
	}
	assert program_to_vql(p) == input
}

fn test_index_inside_tx_rejected() {
	input := prog([
		'TX.BEGIN/',
		'\tINDEX.CREATE users_id ON users (id)/',
		'\tTX.COMMIT/',
		'TX/',
	])
	assert parse_err(input).contains('not allowed inside a TX block')
}

fn test_column_constraints_parse_and_print() {
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\temail /str/ UNIQUE NOT NULL/',
		'\tnick /str/ NULL DEFAULT "n/a"/',
		'\tage /i64/ NOT NULL DEFAULT 18/',
		'TABLE/',
	])
	p := must_parse(input)
	create := as_create(p.statements[0])
	assert create.columns[0].primary_key == true
	assert create.columns[0].nullable == false
	assert create.columns[1].unique == true
	assert create.columns[2].nullable == true
	assert create.columns[2].has_default == true
	assert create.columns[2].default_value or { panic('missing default') }.string_value == 'n/a'
	assert create.columns[3].has_default == true
	assert create.columns[3].default_value or { panic('missing default') }.int_value == 18
	assert program_to_vql(p) == input
}

fn test_multiple_primary_keys_rejected() {
	input := prog([
		'TABLE.CREATE t/',
		'\ta /i64/ PRIMARY KEY/',
		'\tb /i64/ PRIMARY KEY/',
		'TABLE/',
	])
	assert parse_err(input).contains('multiple primary keys')
}

fn test_primary_key_null_conflict_rejected() {
	input := prog([
		'TABLE.CREATE t/',
		'\ta /i64/ PRIMARY KEY NULL/',
		'TABLE/',
	])
	assert parse_err(input).contains('cannot be NULL')
	input2 := prog([
		'TABLE.CREATE t/',
		'\ta /i64/ NULL PRIMARY KEY/',
		'TABLE/',
	])
	assert parse_err(input2).contains('cannot be NULL')
}

fn test_duplicate_constraint_rejected() {
	input := prog([
		'TABLE.CREATE t/',
		'\ta /i64/ UNIQUE UNIQUE/',
		'TABLE/',
	])
	assert parse_err(input).contains('duplicate UNIQUE')
}

fn test_check_constraint_parses_and_prints() {
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL DEFAULT 18 CHECK age /i64/ >= 0 AND age /i64/ < 150/',
		'TABLE/',
	])
	p := must_parse(input)
	create := as_create(p.statements[0])
	assert create.columns[1].checks.len == 1
	assert create.columns[1].checks[0].nodes.len == 2
	assert create.columns[1].checks[0].joins[0] == LogicOp.and_op
	assert program_to_vql(p) == input
}

fn test_empty_check_rejected() {
	input := prog([
		'TABLE.CREATE t/',
		'\tage /i64/ CHECK/',
		'TABLE/',
	])
	assert parse_err(input).contains('lowercase identifier')
}

fn test_aggregate_parses_and_prints() {
	input := prog([
		'DATA.QUERY COUNT ALL FROM users/',
		'DATA.QUERY SUM age, AVG score FROM users/',
		'DATA.QUERY age, COUNT ALL FROM users GROUP BY age/',
		'DATA.QUERY active, MIN age, MAX age FROM users GROUP BY active/',
	])
	p := must_parse(input)
	q0 := as_query(p.statements[0])
	assert q0.aggregates.len == 1
	assert q0.aggregates[0].func == AggFunc.count
	assert q0.aggregates[0].all == true
	q1 := as_query(p.statements[1])
	assert q1.aggregates[0].column == 'age'
	assert q1.aggregates[1].func == AggFunc.avg
	q2 := as_query(p.statements[2])
	assert q2.group_by[0] == 'age'
	assert q2.columns[0] == 'age'
	assert program_to_vql(p) == input
}

fn test_order_by_and_limit_parse_and_print() {
	input := prog([
		'DATA.QUERY ALL FROM users ORDER BY age DESC/',
		'DATA.QUERY name FROM users ORDER BY name LIMIT 10/',
		'DATA.QUERY ALL FROM users LIMIT 0/',
	])
	p := must_parse(input)
	q0 := as_query(p.statements[0])
	order := q0.order_by or { panic('missing order') }
	assert order.column == 'age'
	assert order.order == SortOrder.desc
	q1 := as_query(p.statements[1])
	assert q1.limit or { -1 } == 10
	assert (q1.order_by or { panic('missing order') }).order == SortOrder.asc
	assert program_to_vql(p) == input
}

fn test_query_clause_order_enforced() {
	assert parse_err('DATA.QUERY ALL FROM users LIMIT 5 ORDER BY age/').contains('terminator')
	assert parse_err('DATA.QUERY ALL FROM users ORDER BY age LIMIT -1/').contains('non-negative')
}

fn test_group_by_requires_aggregate() {
	assert parse_err('DATA.QUERY age FROM users GROUP BY age/').contains('GROUP BY requires')
}

fn test_plain_and_aggregate_without_group_by_rejected() {
	assert parse_err('DATA.QUERY age, COUNT ALL FROM users/').contains('require GROUP BY')
}

fn test_group_by_column_must_be_selected() {
	assert parse_err('DATA.QUERY COUNT ALL FROM users GROUP BY age/').contains('must be selected')
}

fn test_order_by_with_aggregates_rejected() {
	assert parse_err('DATA.QUERY COUNT ALL FROM users ORDER BY age/').contains('not allowed with aggregates')
}

fn test_duplicate_aggregate_rejected() {
	assert parse_err('DATA.QUERY SUM age, SUM age FROM users/').contains('duplicate aggregate')
}

fn test_alter_statements_parse_and_print() {
	input := prog([
		'TABLE.ALTER users ADD COLUMN email /str/ UNIQUE NOT NULL DEFAULT "n/a"/',
		'TABLE.ALTER users DROP COLUMN nick/',
		'TABLE.ALTER users RENAME COLUMN name TO full_name/',
	])
	p := must_parse(input)
	assert p.statements.len == 3
	if p.statements[0] is AddColumn {
		added := p.statements[0] as AddColumn
		assert added.table == 'users'
		assert added.column.name == 'email'
		assert added.column.unique == true
		assert added.column.has_default == true
	} else {
		assert false
	}
	if p.statements[1] is DropColumn {
		assert (p.statements[1] as DropColumn).column == 'nick'
	} else {
		assert false
	}
	if p.statements[2] is RenameColumn {
		renamed := p.statements[2] as RenameColumn
		assert renamed.old_name == 'name'
		assert renamed.new_name == 'full_name'
	} else {
		assert false
	}
	assert program_to_vql(p) == input
}

fn test_alter_add_default_type_mismatch_rejected() {
	assert parse_err('TABLE.ALTER users ADD COLUMN bad /str/ DEFAULT 1/').contains('string literal')
}

fn test_alter_unknown_action_rejected() {
	assert parse_err('TABLE.ALTER users MODIFY COLUMN id /i64//').contains('unknown TABLE ALTER action')
}

fn test_alter_add_missing_column_keyword_rejected() {
	assert parse_err('TABLE.ALTER users ADD id /i64//').contains('COLUMN')
}

fn rename_condition_helper(cond Condition, old_name string, new_name string) Condition {
	return rename_condition_column(cond, old_name, new_name)
}

fn test_rename_condition_column_rewrites_groups() {
	cond := must_parse_query_condition('(age /i64/ >= 18 AND name /str/ == "a") OR age /i64/ < 5')
	renamed := rename_condition_helper(cond, 'age', 'years')
	text := condition_to_vql(renamed)
	assert text.contains('years /i64/ >= 18')
	assert text.contains('years /i64/ < 5')
	assert text.contains('name /str/ == "a"')
	assert !text.contains('age ')
}

fn must_parse_query_condition(text string) Condition {
	return parse_condition_text(text) or { panic(err.msg()) }
}

fn test_join_parses_and_prints() {
	input := prog([
		'DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/',
		'DATA.QUERY ALL FROM users LEFT JOIN pets ON id /i64/ == pets.owner_id WHERE pets.name /str/ == "Rex"/',
	])
	p := must_parse(input)
	q0 := as_query(p.statements[0])
	assert q0.joins.len == 1
	assert q0.joins[0].table == 'pets'
	assert q0.joins[0].kind == JoinKind.inner
	assert q0.joins[0].left_column == 'users.id'
	assert q0.joins[0].right_column == 'pets.owner_id'
	q1 := as_query(p.statements[1])
	assert q1.joins[0].kind == JoinKind.left
	assert program_to_vql(p) == input
}

fn test_join_errors() {
	assert parse_err('DATA.QUERY ALL FROM users JOIN users ON id /i64/ == id/').contains('self joins')
	assert parse_err('DATA.QUERY ALL FROM users JOIN pets ON id /i64/ == pets.owner_id JOIN pets ON id /i64/ == pets.owner_id/').contains('self joins')
	assert parse_err('DATA.QUERY COUNT ALL FROM users JOIN pets ON id /i64/ == pets.owner_id/').contains('aggregates are not supported with JOIN')
	assert parse_err('DATA.QUERY ALL FROM users JOIN pets id /i64/ == pets.owner_id/').contains('ON')
}

fn test_multi_join_parses_and_prints() {
	input := 'DATA.QUERY users.name, pets.name, toys.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id LEFT JOIN toys ON pets.id /i64/ == toys.pet_id/'
	p := must_parse(input)
	q := as_query(p.statements[0])
	assert q.joins.len == 2
	assert q.joins[0].table == 'pets'
	assert q.joins[1].table == 'toys'
	assert q.joins[1].kind == JoinKind.left
	assert program_to_vql(p) == input
}

fn test_multi_join_self_join_rejected() {
	assert parse_err('DATA.QUERY ALL FROM users JOIN pets ON id /i64/ == owner_id JOIN users ON id /i64/ == owner_id/').contains('self joins')
}

fn test_distinct_having_offset_parse_and_print() {
	input := prog([
		'DATA.QUERY DISTINCT name FROM users/',
		'DATA.QUERY age, COUNT ALL FROM users GROUP BY age HAVING COUNT ALL /i64/ > 1/',
		'DATA.QUERY ALL FROM users ORDER BY age LIMIT 10 OFFSET 5/',
		'DATA.QUERY COUNT ALL FROM users HAVING COUNT ALL /i64/ >= 3 LIMIT 1 OFFSET 0/',
	])
	p := must_parse(input)
	q0 := as_query(p.statements[0])
	assert q0.distinct == true
	q1 := as_query(p.statements[1])
	having := q1.having or { panic('missing having') }
	assert having.func == AggFunc.count
	assert having.all == true
	assert having.op == CmpOp.gt
	assert having.value.int_value == 1
	q2 := as_query(p.statements[2])
	assert q2.limit or { -1 } == 10
	assert q2.offset or { -1 } == 5
	assert program_to_vql(p) == input
}

fn test_distinct_having_offset_errors() {
	assert parse_err('DATA.QUERY DISTINCT COUNT ALL FROM users/').contains('DISTINCT is not allowed with aggregates')
	assert parse_err('DATA.QUERY ALL FROM users HAVING COUNT ALL /i64/ > 1/').contains('HAVING requires an aggregate')
	assert parse_err('DATA.QUERY COUNT ALL FROM users HAVING SUM id /i64/ > 1/').contains('must also appear in the select list')
	assert parse_err('DATA.QUERY ALL FROM users OFFSET 5/').contains('OFFSET requires LIMIT')
	assert parse_err('DATA.QUERY ALL FROM users LIMIT 5 OFFSET -1/').contains('non-negative')
}

fn test_in_and_like_parse_and_print() {
	input := prog([
		'DATA.QUERY ALL FROM users WHERE id /i64/ IN (1, 2, 3)/',
		'DATA.QUERY ALL FROM users WHERE name /str/ LIKE "Ada%"/',
		'DATA.QUERY ALL FROM users WHERE (name /str/ LIKE "%a_" OR id /i64/ IN (7))/',
	])
	p := must_parse(input)
	q0 := as_query(p.statements[0])
	cond := q0.cond or { panic('missing cond') }
	assert cond.nodes.len == 1
	if cond.nodes[0] is InCondition {
		in_node := cond.nodes[0] as InCondition
		assert in_node.column == 'id'
		assert in_node.values.len == 3
		assert in_node.values[2].int_value == 3
	} else {
		assert false
	}
	q1 := as_query(p.statements[1])
	cond1 := q1.cond or { panic('missing cond') }
	assert as_comparison(cond1.nodes[0]).op == CmpOp.like
	assert program_to_vql(p) == input
}

fn test_in_and_like_errors() {
	assert parse_err('DATA.QUERY ALL FROM users WHERE id /i64/ IN ()/').contains('at least one value')
	assert parse_err('DATA.QUERY ALL FROM users WHERE id /i64/ IN (1, "x")/').contains('integer literal')
	assert parse_err('DATA.QUERY ALL FROM users WHERE id /i64/ LIKE "1%"/').contains('LIKE requires a str operand')
	assert parse_err('DATA.QUERY ALL FROM users WHERE id /i64/ IN (1/').contains('IN list')
}
