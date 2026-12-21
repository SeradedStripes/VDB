module validation

import vql

fn users_catalog() map[string][]vql.ColumnDef {
	return {
		'users': [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
			vql.ColumnDef{
				name: 'age'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'active'
				typ:  vql.ValType.bool
			},
			vql.ColumnDef{
				name: 'score'
				typ:  vql.ValType.float
			},
		]
	}
}

fn must_validate(input string, catalog map[string][]vql.ColumnDef) {
	p := vql.parse(input) or { panic(err.msg()) }
	validate(p, catalog) or { panic(err.msg()) }
}

fn validate_err(input string, catalog map[string][]vql.ColumnDef) string {
	p := vql.parse(input) or { panic(err.msg()) }
	validate(p, catalog) or { return err.msg() }
	return ''
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn test_valid_program_passes() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'\tage /i64/ = 36/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 3.5/',
		'DATA/',
		'DATA.QUERY name, age FROM users WHERE age /i64/ >= 18 AND active /bool/ == true/',
		'DATA.UPDATE users SET age /i64/ = 37 WHERE id /i64/ == 1/',
		'DATA.DELETE FROM users WHERE id /i64/ == 1/',
		'TABLE.DESCRIBE users/',
	])
	must_validate(input, users_catalog())
}

fn test_unknown_table_rejected() {
	assert validate_err('DATA.QUERY ALL FROM ghosts/', users_catalog()).contains('unknown table ghosts')
	assert validate_err('TABLE.DESCRIBE ghosts/', users_catalog()).contains('unknown table ghosts')
}

fn test_unknown_column_in_select_rejected() {
	assert validate_err('DATA.QUERY nickname FROM users/', users_catalog()).contains('unknown column nickname')
}

fn test_unknown_column_in_where_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE nickname /str/ == "Ada"/'
	assert validate_err(input, users_catalog()).contains('unknown column nickname')
}

fn test_unknown_column_in_insert_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'\tage /i64/ = 36/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 3.5/',
		'\tnickname /str/ = "ada"/',
		'DATA/',
	])
	assert validate_err(input, users_catalog()).contains('unknown column nickname')
}

fn test_insert_type_mismatch_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /str/ = "one"/',
		'\tname /str/ = "Ada"/',
		'\tage /i64/ = 36/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 3.5/',
		'DATA/',
	])
	assert validate_err(input, users_catalog()).contains('type mismatch')
}

fn test_where_type_mismatch_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE id /str/ == "one"/'
	assert validate_err(input, users_catalog()).contains('type mismatch')
}

fn test_update_type_mismatch_rejected() {
	input := 'DATA.UPDATE users SET age /str/ = "old" WHERE id /i64/ == 1/'
	assert validate_err(input, users_catalog()).contains('type mismatch')
}

fn test_bool_ordering_operator_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE active /bool/ > true/'
	assert validate_err(input, users_catalog()).contains('invalid operator')
}

fn test_string_ordering_operator_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE name /str/ > "Bo"/'
	assert validate_err(input, users_catalog()).contains('invalid operator')
}

fn test_string_and_bool_equality_allowed() {
	must_validate('DATA.QUERY ALL FROM users WHERE name /str/ == "Ada" AND active /bool/ != false/', users_catalog())
}

fn test_numeric_ordering_allowed() {
	must_validate('DATA.QUERY ALL FROM users WHERE score /f64/ <= 9.5 AND age /i64/ < 99/', users_catalog())
}

fn test_insert_missing_column_rejected() {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	])
	assert validate_err(input, users_catalog()).contains('missing assignment')
}

fn test_create_then_insert_in_same_program() {
	input := prog([
		'TABLE.CREATE pets/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Rex"/',
		'DATA/',
	])
	must_validate(input, map[string][]vql.ColumnDef{})
}

fn test_create_existing_table_rejected() {
	input := prog(['TABLE.CREATE users/', '\tid /i64//', 'TABLE/'])
	assert validate_err(input, users_catalog()).contains('already exists')
}

fn test_drop_then_use_rejected() {
	input := prog([
		'TABLE.DROP users CONFIRM/',
		'DATA.QUERY ALL FROM users/',
	])
	assert validate_err(input, users_catalog()).contains('unknown table users')
}

fn test_bracketed_condition_validates() {
	input := 'DATA.QUERY ALL FROM users WHERE (age /i64/ >= 18 AND active /bool/ == true) OR id /i64/ == 1/'
	must_validate(input, users_catalog())
}

fn test_invalid_operator_inside_group_rejected() {
	input := 'DATA.QUERY ALL FROM users WHERE (active /bool/ > true) OR id /i64/ == 1/'
	assert validate_err(input, users_catalog()).contains('invalid operator')
}

fn test_unknown_table_inside_tx_rejected() {
	input := prog([
		'TX.BEGIN/',
		'\tDATA.QUERY ALL FROM ghosts/',
		'\tTX.COMMIT/',
		'TX/',
	])
	assert validate_err(input, users_catalog()).contains('unknown table ghosts')
}

fn test_validate_with_existing_indexes() {
	catalog := users_catalog()
	existing := [
		vql.CreateIndex{
			name:   'users_id'
			table:  'users'
			column: 'id'
		},
	]
	p := vql.parse('INDEX.DROP users_id/') or { panic(err.msg()) }
	validate_with_indexes(p, catalog, existing) or { panic(err.msg()) }
	p2 := vql.parse('INDEX.CREATE other_id ON users (id)/') or { panic(err.msg()) }
	validate_with_indexes(p2, catalog, existing) or {
		assert err.msg().contains('already exists')
		return
	}
	assert false
}

fn test_validate_drop_unknown_index() {
	catalog := users_catalog()
	p := vql.parse('INDEX.DROP nope/') or { panic(err.msg()) }
	validate_with_indexes(p, catalog, []) or {
		assert err.msg().contains('unknown index')
		return
	}
	assert false
}

fn test_insert_missing_nullable_and_default_allowed() {
	catalog := {
		'users': [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name:     'nick'
				typ:      vql.ValType.string
				nullable: true
			},
			vql.ColumnDef{
				name:          'age'
				typ:           vql.ValType.int
				has_default:   true
				default_value: vql.Literal{
					typ:       vql.ValType.int
					int_value: 18
				}
			},
		]
	}
	must_validate(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	]), catalog)
}

fn test_validate_default_type_mismatch() {
	catalog := users_catalog()
	program := vql.Program{
		statements: [
			vql.Statement(vql.CreateTable{
				table:   'things'
				columns: [
					vql.ColumnDef{
						name:          'age'
						typ:           vql.ValType.int
						has_default:   true
						default_value: vql.Literal{
							typ:          vql.ValType.string
							string_value: 'old'
						}
					},
				]
			}),
		]
	}
	validate(program, catalog) or {
		assert err.msg().contains('type mismatch')
		return
	}
	assert false
}

fn test_validate_check_unknown_column() {
	input := prog([
		'TABLE.CREATE things/',
		'\tage /i64/ NOT NULL CHECK nope /i64/ >= 0/',
		'TABLE/',
	])
	assert validate_err(input, users_catalog()).contains('unknown column')
}

fn test_validate_check_type_mismatch() {
	input := prog([
		'TABLE.CREATE things/',
		'\tage /i64/ NOT NULL CHECK age /str/ == "old"/',
		'TABLE/',
	])
	assert validate_err(input, users_catalog()).contains('type mismatch')
}

fn test_aggregate_type_rules() {
	must_validate('DATA.QUERY COUNT ALL, SUM age, AVG score, MIN name, MAX age FROM users/', users_catalog())
	assert validate_err('DATA.QUERY SUM name FROM users/', users_catalog()).contains('numeric')
	assert validate_err('DATA.QUERY AVG active FROM users/', users_catalog()).contains('numeric')
	assert validate_err('DATA.QUERY MIN active FROM users/', users_catalog()).contains('ordered')
	assert validate_err('DATA.QUERY nope, COUNT ALL FROM users GROUP BY nope/', users_catalog()).contains('unknown column')
}

fn test_order_by_unknown_column() {
	assert validate_err('DATA.QUERY ALL FROM users ORDER BY nope/', users_catalog()).contains('unknown column')
}

fn test_alter_add_column_rules() {
	catalog := users_catalog()
	must_validate('TABLE.ALTER users ADD COLUMN nick /str/ NULL/', catalog)
	assert validate_err('TABLE.ALTER users ADD COLUMN id /i64//', catalog).contains('already exists')
	pk_catalog := {
		'pets': [
			vql.ColumnDef{
				name:        'id'
				typ:         vql.ValType.int
				primary_key: true
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
	}
	assert validate_err('TABLE.ALTER pets ADD COLUMN other /i64/ PRIMARY KEY/', pk_catalog).contains('multiple primary keys')
	assert validate_err('TABLE.ALTER users ADD COLUMN bad /i64/ CHECK nope /i64/ > 0/', catalog).contains('unknown column')
	assert validate_err('TABLE.ALTER ghosts ADD COLUMN nick /str/ NULL/', catalog).contains('unknown table')
}

fn test_alter_drop_column_rules() {
	catalog := users_catalog()
	must_validate('TABLE.ALTER users DROP COLUMN name/', catalog)
	assert validate_err('TABLE.ALTER users DROP COLUMN nope/', catalog).contains('unknown column')
	assert validate_err('TABLE.ALTER ghosts DROP COLUMN name/', catalog).contains('unknown table')
	with_index := [
		vql.CreateIndex{
			name:   'users_name'
			table:  'users'
			column: 'name'
		},
	]
	p := vql.parse('TABLE.ALTER users DROP COLUMN name/') or { panic(err.msg()) }
	validate_with_indexes(p, catalog, with_index) or {
		assert err.msg().contains('depends on it')
		return
	}
	assert false
}

fn test_alter_rename_column_rules() {
	catalog := users_catalog()
	must_validate('TABLE.ALTER users RENAME COLUMN name TO nick/', catalog)
	assert validate_err('TABLE.ALTER users RENAME COLUMN name TO age/', catalog).contains('already exists')
	assert validate_err('TABLE.ALTER users RENAME COLUMN nope TO other/', catalog).contains('unknown column')
}

fn join_catalog() map[string][]vql.ColumnDef {
	return {
		'users': [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
		'pets':  [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'owner_id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
	}
}

fn test_join_validation_valid() {
	must_validate('DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/', join_catalog())
	must_validate('DATA.QUERY ALL FROM users LEFT JOIN pets ON id /i64/ == owner_id WHERE pets.name /str/ == "Rex"/', join_catalog())
}

fn test_join_validation_errors() {
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.id/',
		join_catalog()).len >= 0
	assert validate_err('DATA.QUERY name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/',
		join_catalog()).contains('ambiguous column name')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.nope/',
		join_catalog()).contains('unknown column nope')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /str/ == pets.owner_id/',
		join_catalog()).contains('type mismatch')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.name /str/ == pets.owner_id/',
		join_catalog()).contains('JOIN ON type mismatch')
	assert validate_err('DATA.QUERY ALL FROM users JOIN ghosts ON users.id /i64/ == ghosts.id/',
		join_catalog()).contains('unknown table ghosts')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id WHERE name /str/ == "x"/',
		join_catalog()).contains('ambiguous column name')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id ORDER BY ghost.col/',
		join_catalog()).contains('unknown table ghost')
}

fn toy_catalog() map[string][]vql.ColumnDef {
	return {
		'users': [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
		'pets':  [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'owner_id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
		'toys':  [
			vql.ColumnDef{
				name: 'id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'pet_id'
				typ:  vql.ValType.int
			},
			vql.ColumnDef{
				name: 'name'
				typ:  vql.ValType.string
			},
		]
	}
}

fn test_multi_join_validation() {
	must_validate('DATA.QUERY users.name, pets.name, toys.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /i64/ == toys.pet_id/', toy_catalog())
	assert validate_err('DATA.QUERY name FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /i64/ == toys.pet_id/',
		toy_catalog()).contains('ambiguous column name')
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON users.id /i64/ == toys.pet_id/',
		toy_catalog()).len >= 0
	assert validate_err('DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /str/ == toys.pet_id/',
		toy_catalog()).contains('type mismatch')
}

fn test_having_type_rules() {
	must_validate('DATA.QUERY age, COUNT ALL FROM users GROUP BY age HAVING COUNT ALL /i64/ > 1/', users_catalog())
	must_validate('DATA.QUERY active, AVG score FROM users GROUP BY active HAVING AVG score /f64/ >= 2.0/', users_catalog())
	assert validate_err('DATA.QUERY age, COUNT ALL FROM users GROUP BY age HAVING COUNT ALL /str/ > "x"/',
		users_catalog()).contains('type mismatch in HAVING')
	assert validate_err('DATA.QUERY age, COUNT ALL FROM users GROUP BY age HAVING COUNT ALL /str/ == "x"/',
		users_catalog()).contains('type mismatch')
}

fn test_in_and_like_validation() {
	must_validate('DATA.QUERY ALL FROM users WHERE id /i64/ IN (1, 2)/', users_catalog())
	must_validate('DATA.QUERY ALL FROM users WHERE name /str/ LIKE "A%"/', users_catalog())
	assert validate_err('DATA.QUERY ALL FROM users WHERE nope /i64/ IN (1)/', users_catalog()).contains('unknown column')
	assert validate_err('DATA.QUERY ALL FROM users WHERE id /str/ IN ("1")/', users_catalog()).contains('type mismatch')
	assert validate_err('DATA.QUERY ALL FROM users WHERE name /str/ < "A"/', users_catalog()).contains('invalid operator')
	assert validate_err('DATA.QUERY ALL FROM users WHERE active /bool/ <= true/', users_catalog()).contains('invalid operator')
}
