module planner

import types
import vql

fn prog(lines []string) string {
	return lines.join('\n')
}

fn exec(mut db Database, input string) []QueryResult {
	p := vql.parse(input) or { panic(err.msg()) }
	return execute(mut db, p) or { panic(err.msg()) }
}

fn exec_err(mut db Database, input string) string {
	p := vql.parse(input) or { panic(err.msg()) }
	execute(mut db, p) or { return err.msg() }
	return ''
}

fn create_users_lines() []string {
	return [
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tage /i64//',
		'\tactive /bool//',
		'\tscore /f64//',
		'TABLE/',
	]
}

fn insert_user_lines(id int, name string, age int, active bool, score string) []string {
	active_word := if active { 'true' } else { 'false' }
	return [
		'DATA.INSERT INTO users/',
		'\tid /i64/ = ${id}/',
		'\tname /str/ = "${name}"/',
		'\tage /i64/ = ${age}/',
		'\tactive /bool/ = ${active_word}/',
		'\tscore /f64/ = ${score}/',
		'DATA/',
	]
}

fn seed_one(mut db Database) {
	mut lines := create_users_lines()
	lines << insert_user_lines(1, 'Ada', 36, true, '3.5')
	_ = exec(mut db, prog(lines))
}

fn seed_three(mut db Database) {
	mut lines := create_users_lines()
	lines << insert_user_lines(1, 'Ada', 36, true, '3.5')
	lines << insert_user_lines(2, 'Bo', 17, false, '1.5')
	lines << insert_user_lines(3, 'Cy', 44, true, '4.5')
	_ = exec(mut db, prog(lines))
}

fn test_create_insert_query_all() {
	mut db := new_database()
	seed_one(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out.len == 1
	assert out[0].columns.len == 5
	assert out[0].columns[1] == 'name'
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 1
	assert out[0].rows[0][1].string_value == 'Ada'
	assert out[0].rows[0][2].int_value == 36
	assert out[0].rows[0][3].bool_value == true
	assert out[0].rows[0][4].float_value == 3.5
	assert out[0].rows[0][1].kind == types.Kind.string
}

fn test_query_projection_order() {
	mut db := new_database()
	seed_one(mut db)
	out := exec(mut db, 'DATA.QUERY name, id FROM users/')
	assert out[0].columns.len == 2
	assert out[0].columns[0] == 'name'
	assert out[0].columns[1] == 'id'
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[0][1].int_value == 1
}

fn test_query_where_filters_rows() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 18/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[1][0].string_value == 'Cy'
}

fn test_bracketed_condition_semantics() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE (age /i64/ >= 18 AND active /bool/ == true) OR id /i64/ == 2/')
	assert out[0].rows.len == 3
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 18 AND (active /bool/ == true OR id /i64/ == 2)/')
	assert out2[0].rows.len == 2
	assert out2[0].rows[0][0].string_value == 'Ada'
	assert out2[0].rows[1][0].string_value == 'Cy'
}

fn test_update_only_matching_rows() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'DATA.UPDATE users SET age /i64/ = 99 WHERE active /bool/ == false/')
	out := exec(mut db, 'DATA.QUERY name, age FROM users/')
	assert out[0].rows[0][1].int_value == 36
	assert out[0].rows[1][1].int_value == 99
	assert out[0].rows[2][1].int_value == 44
}

fn test_update_multiple_assignments() {
	mut db := new_database()
	seed_one(mut db)
	_ = exec(mut db, 'DATA.UPDATE users SET age /i64/ = 37, active /bool/ = false WHERE id /i64/ == 1/')
	out := exec(mut db, 'DATA.QUERY age, active FROM users/')
	assert out[0].rows[0][0].int_value == 37
	assert out[0].rows[0][1].bool_value == false
}

fn test_delete_only_matching_rows() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'DATA.DELETE FROM users WHERE age /i64/ < 18/')
	out := exec(mut db, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[1][0].string_value == 'Cy'
}

fn test_describe_existing_table() {
	mut db := new_database()
	seed_one(mut db)
	out := exec(mut db, 'TABLE.DESCRIBE users/')
	assert out.len == 0
}

fn test_query_no_matches_returns_columns() {
	mut db := new_database()
	seed_one(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users WHERE age /i64/ > 1000/')
	assert out[0].columns.len == 5
	assert out[0].rows.len == 0
}

fn test_float_and_bool_comparisons() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE score /f64/ > 4.0 AND active /bool/ != false/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
}

fn test_multiple_query_outcomes_in_order() {
	mut db := new_database()
	seed_one(mut db)
	out := exec(mut db, prog([
		'DATA.QUERY name FROM users/',
		'DATA.QUERY age FROM users/',
	]))
	assert out.len == 2
	assert out[0].columns[0] == 'name'
	assert out[1].columns[0] == 'age'
}

fn test_validation_failure_leaves_db_untouched() {
	mut db := new_database()
	seed_one(mut db)
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'\tage /i64/ = 17/',
		'\tactive /bool/ = false/',
		'\tscore /f64/ = 1.5/',
		'DATA/',
		'DATA.QUERY nickname FROM users/',
	])
	assert exec_err(mut db, input).contains('unknown column')
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 1
}

fn test_unknown_table_rejected() {
	mut db := new_database()
	assert exec_err(mut db, 'DATA.QUERY ALL FROM ghosts/').contains('unknown table')
}

fn test_string_ordering_rejected() {
	mut db := new_database()
	seed_one(mut db)
	input := 'DATA.QUERY ALL FROM users WHERE name /str/ > "Ada"/'
	assert exec_err(mut db, input).contains('invalid operator')
}

fn test_tx_commit_persists() {
	mut db := new_database()
	seed_one(mut db)
	input := prog([
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 2/',
		'\t\tname /str/ = "Bo"/',
		'\t\tage /i64/ = 17/',
		'\t\tactive /bool/ = false/',
		'\t\tscore /f64/ = 1.5/',
		'\tDATA/',
		'\tTX.COMMIT/',
		'TX/',
	])
	_ = exec(mut db, input)
	out := exec(mut db, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 2
}

fn test_tx_rollback_discards() {
	mut db := new_database()
	seed_one(mut db)
	input := prog([
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 2/',
		'\t\tname /str/ = "Bo"/',
		'\t\tage /i64/ = 17/',
		'\t\tactive /bool/ = false/',
		'\t\tscore /f64/ = 1.5/',
		'\tDATA/',
		'\tDATA.DELETE FROM users WHERE id /i64/ == 1/',
		'\tTX.ROLLBACK/',
		'TX/',
	])
	_ = exec(mut db, input)
	out := exec(mut db, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
}

fn test_drop_and_recreate_same_program() {
	mut db := new_database()
	seed_one(mut db)
	input := prog([
		'TABLE.DROP users CONFIRM/',
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 7/',
		'DATA/',
		'DATA.QUERY ALL FROM users/',
	])
	out := exec(mut db, input)
	assert out[0].columns.len == 1
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 7
}

fn test_create_existing_table_rejected() {
	mut db := new_database()
	seed_one(mut db)
	input := prog(['TABLE.CREATE users/', '\tid /i64//', 'TABLE/'])
	assert exec_err(mut db, input).contains('already exists')
}

fn test_index_equality_lookup() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ > 40/')
	assert out2[0].used_index == false
	assert out2[0].rows.len == 1
}

fn test_index_and_condition_filters_candidates() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44 AND active /bool/ == false/')
	assert out[0].used_index == true
	assert out[0].rows.len == 0
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44 AND active /bool/ == true/')
	assert out2[0].used_index == true
	assert out2[0].rows.len == 1
}

fn test_index_or_condition_scans() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE (age /i64/ == 44 OR id /i64/ == 1)/')
	assert out[0].used_index == false
	assert out[0].rows.len == 2
}

fn test_index_update_maintenance() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	_ = exec(mut db, 'DATA.UPDATE users SET age /i64/ = 45 WHERE id /i64/ == 3/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 0
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 45/')
	assert out2[0].rows.len == 1
	assert out2[0].rows[0][0].string_value == 'Cy'
}

fn test_index_delete_maintenance() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	_ = exec(mut db, 'DATA.DELETE FROM users WHERE id /i64/ == 3/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 0
}

fn test_index_creation_errors() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	assert exec_err(mut db, 'INDEX.CREATE users_age ON users (id)/').contains('already exists')
	assert exec_err(mut db, 'INDEX.CREATE other_age ON users (age)/').contains('already exists')
	assert exec_err(mut db, 'INDEX.CREATE bad_idx ON users (nope)/').contains('unknown column')
	assert exec_err(mut db, 'INDEX.CREATE bad_idx ON ghosts (id)/').contains('unknown table')
	assert exec_err(mut db, 'INDEX.DROP nope_idx/').contains('unknown index')
	_ = exec(mut db, 'INDEX.DROP users_age/')
	assert exec_err(mut db, 'INDEX.DROP users_age/').contains('unknown index')
}

fn test_index_tx_rollback() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	input := prog([
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 4/',
		'\t\tname /str/ = "Di"/',
		'\t\tage /i64/ = 44/',
		'\t\tactive /bool/ = true/',
		'\t\tscore /f64/ = 2.5/',
		'\tDATA/',
		'\tTX.ROLLBACK/',
		'TX/',
	])
	_ = exec(mut db, input)
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
}

fn test_btree_range_lookup() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age_btree ON users (age) BTREE/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 18 AND age /i64/ < 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ > 36/')
	assert out2[0].used_index == true
	assert out2[0].rows.len == 1
	assert out2[0].rows[0][0].string_value == 'Cy'
	out3 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ == 17/')
	assert out3[0].used_index == true
	assert out3[0].rows.len == 1
	assert out3[0].rows[0][0].string_value == 'Bo'
}

fn test_btree_range_with_extra_filter() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age_btree ON users (age) BTREE/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 18 AND active /bool/ == false/')
	assert out[0].used_index == true
	assert out[0].rows.len == 0
}

fn test_btree_update_delete_maintenance() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age_btree ON users (age) BTREE/')
	_ = exec(mut db, 'DATA.UPDATE users SET age /i64/ = 45 WHERE id /i64/ == 3/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 45/')
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
	_ = exec(mut db, 'DATA.DELETE FROM users WHERE id /i64/ == 3/')
	out2 := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 45/')
	assert out2[0].used_index == true
	assert out2[0].rows.len == 0
}

fn test_btree_conflicts_with_hash_on_same_column() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	assert exec_err(mut db, 'INDEX.CREATE users_age_btree ON users (age) BTREE/').contains('already exists')
}

fn test_btree_drop_then_range_scans() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age_btree ON users (age) BTREE/')
	_ = exec(mut db, 'INDEX.DROP users_age_btree/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE age /i64/ >= 18/')
	assert out[0].used_index == false
	assert out[0].rows.len == 2
}

fn create_constrained_users(mut db Database) {
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\temail /str/ UNIQUE NOT NULL/',
		'\tnick /str/ NULL/',
		'\tage /i64/ NOT NULL DEFAULT 18/',
		'TABLE/',
	]))
}

fn test_primary_key_and_unique_enforced() {
	mut db := new_database()
	create_constrained_users(mut db)
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\temail /str/ = "ada@x"/',
		'\tnick /str/ = "a"/',
		'\tage /i64/ = 36/',
		'DATA/',
	]))
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\temail /str/ = "other@x"/',
		'DATA/',
	])).contains('unique constraint')
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\temail /str/ = "ada@x"/',
		'DATA/',
	])).contains('unique constraint')
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 1
}

fn test_unique_update_enforced() {
	mut db := new_database()
	create_constrained_users(mut db)
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\temail /str/ = "ada@x"/',
		'DATA/',
	]))
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\temail /str/ = "bo@x"/',
		'DATA/',
	]))
	assert exec_err(mut db, 'DATA.UPDATE users SET email /str/ = "ada@x" WHERE id /i64/ == 2/').contains('unique constraint')
	out := exec(mut db, 'DATA.QUERY email FROM users WHERE id /i64/ == 2/')
	assert out[0].rows[0][0].string_value == 'bo@x'
}

fn test_default_and_nullable_fill_on_insert() {
	mut db := new_database()
	create_constrained_users(mut db)
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 7/',
		'\temail /str/ = "zed@x"/',
		'DATA/',
	]))
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][2].string_value == ''
	assert out[0].rows[0][3].int_value == 18
}

fn test_required_column_missing_rejected() {
	mut db := new_database()
	create_constrained_users(mut db)
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 7/',
		'\tnick /str/ = "z"/',
		'DATA/',
	])).contains('missing assignment')
}

fn test_check_constraint_enforced_on_insert_and_update() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL CHECK age /i64/ >= 0 AND age /i64/ < 150/',
		'TABLE/',
	]))
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 40/',
		'DATA/',
	]))
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = -1/',
		'DATA/',
	])).contains('check constraint')
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 3/',
		'\tage /i64/ = 200/',
		'DATA/',
	])).contains('check constraint')
	assert exec_err(mut db, 'DATA.UPDATE users SET age /i64/ = -5 WHERE id /i64/ == 1/').contains('check constraint')
	out := exec(mut db, 'DATA.QUERY age FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 40
}

fn test_update_is_atomic_on_constraint_failure() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ UNIQUE NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 10/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = 20/',
		'DATA/',
	]))
	assert exec_err(mut db, 'DATA.UPDATE users SET age /i64/ = 30 WHERE id /i64/ >= 1/').contains('unique constraint')
	out := exec(mut db, 'DATA.QUERY id, age FROM users/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][1].int_value == 10
	assert out[0].rows[1][1].int_value == 20
}

fn test_update_is_atomic_on_check_failure() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL CHECK age /i64/ >= 0/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 10/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = 20/',
		'DATA/',
	]))
	assert exec_err(mut db, 'DATA.UPDATE users SET age /i64/ = -1 WHERE id /i64/ >= 1/').contains('check constraint')
	out := exec(mut db, 'DATA.QUERY age FROM users/')
	assert out[0].rows[0][0].int_value == 10
	assert out[0].rows[1][0].int_value == 20
}

fn test_update_conflict_with_untouched_row_is_atomic() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ UNIQUE NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 10/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = 20/',
		'DATA/',
	]))
	assert exec_err(mut db, 'DATA.UPDATE users SET age /i64/ = 20 WHERE id /i64/ == 1/').contains('unique constraint')
	out := exec(mut db, 'DATA.QUERY id, age FROM users/')
	assert out[0].rows[0][1].int_value == 10
}

fn test_aggregate_count_sum_avg_min_max() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY COUNT ALL FROM users/')
	assert out[0].columns == ['count']
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 3
	out2 := exec(mut db, 'DATA.QUERY SUM age, AVG age, MIN age, MAX age FROM users/')
	assert out2[0].columns == ['sum_age', 'avg_age', 'min_age', 'max_age']
	assert out2[0].rows[0][0].int_value == 97
	assert out2[0].rows[0][1].float_value == 97.0 / 3.0
	assert out2[0].rows[0][2].int_value == 17
	assert out2[0].rows[0][3].int_value == 44
}

fn test_aggregate_with_where() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY COUNT ALL FROM users WHERE age /i64/ >= 18/')
	assert out[0].rows[0][0].int_value == 2
}

fn test_aggregate_empty_input() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY COUNT ALL, SUM age, AVG score FROM users WHERE id /i64/ > 100/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 0
	assert out[0].rows[0][1].int_value == 0
	assert out[0].rows[0][2].float_value == 0.0
}

fn test_group_by_aggregates() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY active, COUNT ALL, SUM age FROM users GROUP BY active/')
	assert out[0].columns == ['active', 'count', 'sum_age']
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].bool_value == false
	assert out[0].rows[0][1].int_value == 1
	assert out[0].rows[0][2].int_value == 17
	assert out[0].rows[1][0].bool_value == true
	assert out[0].rows[1][1].int_value == 2
	assert out[0].rows[1][2].int_value == 80
}

fn test_group_by_limit() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY active, COUNT ALL FROM users GROUP BY active LIMIT 1/')
	assert out[0].rows.len == 1
}

fn test_order_by_asc_desc() {
	mut db := new_database()
	seed_three(mut db)
	asc := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age/')
	assert asc[0].rows[0][0].string_value == 'Bo'
	assert asc[0].rows[1][0].string_value == 'Ada'
	assert asc[0].rows[2][0].string_value == 'Cy'
	desc := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age DESC/')
	assert desc[0].rows[0][0].string_value == 'Cy'
	assert desc[0].rows[2][0].string_value == 'Bo'
}

fn test_order_by_string_column() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name FROM users ORDER BY name/')
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[1][0].string_value == 'Bo'
	assert out[0].rows[2][0].string_value == 'Cy'
}

fn test_order_by_with_where_and_limit() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name, age FROM users WHERE age /i64/ >= 18 ORDER BY age DESC LIMIT 1/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
	assert out[0].rows[0][1].int_value == 44
}

fn test_limit_zero_returns_no_rows() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users LIMIT 0/')
	assert out[0].rows.len == 0
}

fn test_limit_larger_than_matches() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users LIMIT 100/')
	assert out[0].rows.len == 3
}

fn test_order_by_with_index_lookup() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_active ON users (active)/')
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE active /bool/ == true ORDER BY age DESC/')
	assert out[0].used_index == true
	assert out[0].rows[0][0].string_value == 'Cy'
	assert out[0].rows[1][0].string_value == 'Ada'
}

fn test_sum_integer_overflow_rejected() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE big/',
		'\tn /i64//',
		'TABLE/',
		'DATA.INSERT INTO big/',
		'\tn /i64/ = 9223372036854775807/',
		'DATA/',
		'DATA.INSERT INTO big/',
		'\tn /i64/ = 1/',
		'DATA/',
	]))
	assert exec_err(mut db, 'DATA.QUERY SUM n FROM big/').contains('overflow')
}

fn seed_many(mut db Database, count int) {
	mut lines := [
		'TABLE.CREATE big/',
		'\tid /i64//',
		'\tflag /bool//',
		'\tgrp /i64//',
		'TABLE/',
	]
	for i := 1; i <= count; i++ {
		flag_word := if i <= 90 { 'true' } else { 'false' }
		lines << [
			'DATA.INSERT INTO big/',
			'\tid /i64/ = ${i}/',
			'\tflag /bool/ = ${flag_word}/',
			'\tgrp /i64/ = ${i % 10}/',
			'DATA/',
		]
	}
	_ = exec(mut db, prog(lines))
}

fn test_statistics_skip_low_selectivity_index() {
	mut db := new_database()
	seed_many(mut db, 100)
	_ = exec(mut db, 'INDEX.CREATE big_flag ON big (flag)/')
	out := exec(mut db, 'DATA.QUERY ALL FROM big WHERE flag /bool/ == true/')
	assert out[0].index_skipped == true
	assert out[0].used_index == false
	assert out[0].rows.len == 90
}

fn test_statistics_use_high_selectivity_index() {
	mut db := new_database()
	seed_many(mut db, 100)
	_ = exec(mut db, 'INDEX.CREATE big_id ON big (id)/')
	out := exec(mut db, 'DATA.QUERY ALL FROM big WHERE id /i64/ == 42/')
	assert out[0].index_skipped == false
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 42
}

fn test_statistics_range_decision() {
	mut db := new_database()
	seed_many(mut db, 100)
	_ = exec(mut db, 'INDEX.CREATE big_grp_btree ON big (grp) BTREE/')
	narrow := exec(mut db, 'DATA.QUERY ALL FROM big WHERE grp /i64/ >= 4 AND grp /i64/ <= 5/')
	assert narrow[0].used_index == true
	assert narrow[0].rows.len == 20
	wide := exec(mut db, 'DATA.QUERY ALL FROM big WHERE grp /i64/ >= 0/')
	assert wide[0].index_skipped == true
	assert wide[0].used_index == false
	assert wide[0].rows.len == 100
}

fn test_statistics_cache_follows_version_changes() {
	mut db := new_database()
	seed_many(mut db, 100)
	_ = exec(mut db, 'INDEX.CREATE big_grp ON big (grp)/')
	first := exec(mut db, 'DATA.QUERY ALL FROM big WHERE grp /i64/ == 3/')
	assert first[0].used_index == true
	assert first[0].index_skipped == false
	_ = exec(mut db, 'DATA.UPDATE big SET grp /i64/ = 7 WHERE id /i64/ >= 1/')
	second := exec(mut db, 'DATA.QUERY ALL FROM big WHERE grp /i64/ == 7/')
	assert second[0].index_skipped == true
	assert second[0].used_index == false
	assert second[0].rows.len == 100
}

fn test_alter_add_column_fills_rows() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'TABLE.ALTER users ADD COLUMN nick /str/ NOT NULL DEFAULT "n/a"/')
	out := exec(mut db, 'DATA.QUERY nick FROM users/')
	assert out[0].rows.len == 3
	for row in out[0].rows {
		assert row[0].string_value == 'n/a'
	}
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 4/',
		'\tname /str/ = "Di"/',
		'\tage /i64/ = 20/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 2.0/',
		'\tnick /str/ = "d"/',
		'DATA/',
	]))
	out2 := exec(mut db, 'DATA.QUERY nick FROM users WHERE id /i64/ == 4/')
	assert out2[0].rows[0][0].string_value == 'd'
}

fn test_alter_add_nullable_column_fills_zero() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'TABLE.ALTER users ADD COLUMN note /str/ NULL/')
	out := exec(mut db, 'DATA.QUERY note FROM users/')
	assert out[0].rows[0][0].string_value == ''
}

fn test_alter_add_required_column_without_default_fails_atomically() {
	mut db := new_database()
	seed_three(mut db)
	assert exec_err(mut db, 'TABLE.ALTER users ADD COLUMN req /i64/ NOT NULL/').contains('without a DEFAULT')
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].columns.len == 5
}

fn test_alter_add_unique_column_with_duplicate_default_fails() {
	mut db := new_database()
	seed_three(mut db)
	assert exec_err(mut db, 'TABLE.ALTER users ADD COLUMN tag /str/ UNIQUE NOT NULL DEFAULT "same"/').contains('unique constraint')
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].columns.len == 5
}

fn test_alter_add_column_on_empty_table_without_default() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE empty/',
		'\tid /i64//',
		'TABLE/',
	]))
	_ = exec(mut db, 'TABLE.ALTER empty ADD COLUMN req /i64/ NOT NULL/')
	out := exec(mut db, 'TABLE.DESCRIBE empty/')
	assert out.len == 0
}

fn test_alter_drop_column_removes_values() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'TABLE.ALTER users DROP COLUMN score/')
	out := exec(mut db, 'DATA.QUERY ALL FROM users/')
	assert out[0].columns.len == 4
	assert 'score' !in out[0].columns
	assert out[0].rows[0][0].int_value == 1
	assert out[0].rows[0][3].bool_value == true
}

fn test_alter_rename_column_keeps_data_and_index() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'INDEX.CREATE users_age ON users (age)/')
	_ = exec(mut db, 'TABLE.ALTER users RENAME COLUMN age TO years/')
	out := exec(mut db, 'DATA.QUERY years FROM users WHERE years /i64/ == 44/')
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 44
	assert exec_err(mut db, 'INDEX.DROP users_age/').len == 0
}

fn test_alter_rename_updates_check_conditions() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE t/',
		'\tage /i64/ NOT NULL CHECK age /i64/ >= 0/',
		'TABLE/',
	]))
	_ = exec(mut db, 'TABLE.ALTER t RENAME COLUMN age TO years/')
	_ = exec(mut db, prog([
		'DATA.INSERT INTO t/',
		'\tyears /i64/ = 5/',
		'DATA/',
	]))
	assert exec_err(mut db, prog([
		'DATA.INSERT INTO t/',
		'\tyears /i64/ = -1/',
		'DATA/',
	])).contains('check constraint')
}

fn test_alter_then_insert_uses_new_schema() {
	mut db := new_database()
	seed_three(mut db)
	_ = exec(mut db, 'TABLE.ALTER users DROP COLUMN score/')
	_ = exec(mut db, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 4/',
		'\tname /str/ = "Di"/',
		'\tage /i64/ = 20/',
		'\tactive /bool/ = false/',
		'DATA/',
	]))
	out := exec(mut db, 'DATA.QUERY ALL FROM users WHERE id /i64/ == 4/')
	assert out[0].rows.len == 1
	assert out[0].rows[0].len == 4
}

fn seed_join_tables(mut db Database) {
	_ = exec(mut db, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'TABLE.CREATE pets/',
		'\tid /i64//',
		'\towner_id /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 3/',
		'\tname /str/ = "Cy"/',
		'DATA/',
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 10/',
		'\towner_id /i64/ = 1/',
		'\tname /str/ = "Rex"/',
		'DATA/',
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 11/',
		'\towner_id /i64/ = 1/',
		'\tname /str/ = "Tom"/',
		'DATA/',
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 12/',
		'\towner_id /i64/ = 3/',
		'\tname /str/ = "Zed"/',
		'DATA/',
	]))
}

fn test_inner_join_rows() {
	mut db := new_database()
	seed_join_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/')
	assert out[0].columns == ['name', 'name']
	assert out[0].rows.len == 3
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[0][1].string_value == 'Rex'
	assert out[0].rows[1][1].string_value == 'Tom'
	assert out[0].rows[2][0].string_value == 'Cy'
	assert out[0].rows[2][1].string_value == 'Zed'
}

fn test_left_join_rows() {
	mut db := new_database()
	seed_join_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name, pets.name FROM users LEFT JOIN pets ON users.id /i64/ == pets.owner_id/')
	assert out[0].rows.len == 4
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[2][0].string_value == 'Bo'
	assert out[0].rows[2][1].string_value == ''
	assert out[0].rows[3][0].string_value == 'Cy'
}

fn test_join_with_where_and_order_and_limit() {
	mut db := new_database()
	seed_join_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id WHERE pets.name /str/ != "Tom" ORDER BY users.name DESC LIMIT 1/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
}

fn test_join_all_columns() {
	mut db := new_database()
	seed_join_tables(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id/')
	assert out[0].columns.len == 5
	assert out[0].rows.len == 3
	assert out[0].rows[0][0].int_value == 1
	assert out[0].rows[0][2].int_value == 10
}

fn seed_toy_tables(mut db Database) {
	_ = exec(mut db, prog([
		'TABLE.CREATE toys/',
		'\tid /i64//',
		'\tpet_id /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO toys/',
		'\tid /i64/ = 100/',
		'\tpet_id /i64/ = 10/',
		'\tname /str/ = "Ball"/',
		'DATA/',
		'DATA.INSERT INTO toys/',
		'\tid /i64/ = 101/',
		'\tpet_id /i64/ = 12/',
		'\tname /str/ = "Rope"/',
		'DATA/',
	]))
}

fn test_three_table_inner_join() {
	mut db := new_database()
	seed_join_tables(mut db)
	seed_toy_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name, pets.name, toys.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /i64/ == toys.pet_id/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[0][1].string_value == 'Rex'
	assert out[0].rows[0][2].string_value == 'Ball'
	assert out[0].rows[1][0].string_value == 'Cy'
	assert out[0].rows[1][2].string_value == 'Rope'
}

fn test_three_table_left_join_chain() {
	mut db := new_database()
	seed_join_tables(mut db)
	seed_toy_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name, pets.name, toys.name FROM users LEFT JOIN pets ON users.id /i64/ == pets.owner_id LEFT JOIN toys ON pets.id /i64/ == toys.pet_id/')
	assert out[0].rows.len == 4
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[0][2].string_value == 'Ball'
	assert out[0].rows[2][0].string_value == 'Bo'
	assert out[0].rows[2][1].string_value == ''
	assert out[0].rows[2][2].string_value == ''
	assert out[0].rows[3][0].string_value == 'Cy'
	assert out[0].rows[3][2].string_value == 'Rope'
}

fn test_three_table_join_where_order_limit() {
	mut db := new_database()
	seed_join_tables(mut db)
	seed_toy_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /i64/ == toys.pet_id WHERE toys.name /str/ != "Ball" ORDER BY users.name DESC LIMIT 1/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Cy'
}

fn test_three_table_join_all_columns() {
	mut db := new_database()
	seed_join_tables(mut db)
	seed_toy_tables(mut db)
	out := exec(mut db, 'DATA.QUERY ALL FROM users JOIN pets ON users.id /i64/ == pets.owner_id JOIN toys ON pets.id /i64/ == toys.pet_id/')
	assert out[0].columns.len == 8
	assert out[0].rows.len == 2
	assert out[0].rows[0][5].int_value == 100
}

fn test_distinct_rows() {
	mut db := new_database()
	_ = exec(mut db, prog([
		'TABLE.CREATE t/',
		'\ta /i64//',
		'\tb /str//',
		'TABLE/',
		'DATA.INSERT INTO t/',
		'\ta /i64/ = 1/',
		'\tb /str/ = "x"/',
		'DATA/',
		'DATA.INSERT INTO t/',
		'\ta /i64/ = 1/',
		'\tb /str/ = "x"/',
		'DATA/',
		'DATA.INSERT INTO t/',
		'\ta /i64/ = 2/',
		'\tb /str/ = "x"/',
		'DATA/',
		'DATA.INSERT INTO t/',
		'\ta /i64/ = 1/',
		'\tb /str/ = "y"/',
		'DATA/',
	]))
	out := exec(mut db, 'DATA.QUERY DISTINCT a FROM t/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].int_value == 1
	assert out[0].rows[1][0].int_value == 2
	out2 := exec(mut db, 'DATA.QUERY DISTINCT ALL FROM t/')
	assert out2[0].rows.len == 3
	out3 := exec(mut db, 'DATA.QUERY DISTINCT a FROM t ORDER BY a DESC/')
	assert out3[0].rows[0][0].int_value == 2
	assert out3[0].rows[1][0].int_value == 1
}

fn test_having_filters_groups() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY active, COUNT ALL FROM users GROUP BY active HAVING COUNT ALL /i64/ > 1/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].bool_value == true
	assert out[0].rows[0][1].int_value == 2
	out2 := exec(mut db, 'DATA.QUERY active, SUM age FROM users GROUP BY active HAVING SUM age /i64/ >= 80/')
	assert out2[0].rows.len == 1
	assert out2[0].rows[0][1].int_value == 80
}

fn test_having_without_group_filters_single_row() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY COUNT ALL FROM users HAVING COUNT ALL /i64/ >= 3/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 3
	empty := exec(mut db, 'DATA.QUERY COUNT ALL FROM users HAVING COUNT ALL /i64/ > 3/')
	assert empty[0].rows.len == 0
}

fn test_limit_offset_pagination() {
	mut db := new_database()
	seed_three(mut db)
	page1 := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age LIMIT 2 OFFSET 0/')
	assert page1[0].rows.len == 2
	assert page1[0].rows[0][0].string_value == 'Bo'
	page2 := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age LIMIT 2 OFFSET 2/')
	assert page2[0].rows.len == 1
	assert page2[0].rows[0][0].string_value == 'Cy'
	beyond := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age LIMIT 2 OFFSET 10/')
	assert beyond[0].rows.len == 0
	offset_only := exec(mut db, 'DATA.QUERY name FROM users ORDER BY age LIMIT 100 OFFSET 1/')
	assert offset_only[0].rows.len == 2
	assert offset_only[0].rows[0][0].string_value == 'Ada'
}

fn test_group_limit_offset() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY active, COUNT ALL FROM users GROUP BY active LIMIT 1 OFFSET 1/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].bool_value == true
}

fn test_in_condition_execution() {
	mut db := new_database()
	seed_three(mut db)
	out := exec(mut db, 'DATA.QUERY name FROM users WHERE id /i64/ IN (1, 3)/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[1][0].string_value == 'Cy'
	none_match := exec(mut db, 'DATA.QUERY name FROM users WHERE id /i64/ IN (99)/')
	assert none_match[0].rows.len == 0
	strings := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ IN ("Ada", "Bo")/')
	assert strings[0].rows.len == 2
	with_and := exec(mut db, 'DATA.QUERY name FROM users WHERE id /i64/ IN (1, 2) AND active /bool/ == true/')
	assert with_and[0].rows.len == 1
	assert with_and[0].rows[0][0].string_value == 'Ada'
}

fn test_like_condition_execution() {
	mut db := new_database()
	seed_three(mut db)
	prefix := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "A%"/')
	assert prefix[0].rows.len == 1
	assert prefix[0].rows[0][0].string_value == 'Ada'
	suffix := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "%o"/')
	assert suffix[0].rows.len == 1
	assert suffix[0].rows[0][0].string_value == 'Bo'
	underscore := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "_y"/')
	assert underscore[0].rows.len == 1
	assert underscore[0].rows[0][0].string_value == 'Cy'
	exact := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "Ada"/')
	assert exact[0].rows.len == 1
	all := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "%"/')
	assert all[0].rows.len == 3
	none_match := exec(mut db, 'DATA.QUERY name FROM users WHERE name /str/ LIKE "zz%"/')
	assert none_match[0].rows.len == 0
}

fn test_like_and_in_in_join() {
	mut db := new_database()
	seed_join_tables(mut db)
	out := exec(mut db, 'DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id WHERE pets.name /str/ LIKE "R%" OR pets.id /i64/ IN (12)/')
	assert out[0].rows.len == 2
	assert out[0].rows[0][1].string_value == 'Rex'
	assert out[0].rows[1][1].string_value == 'Zed'
}
