module integration

import lifecycle
import os
import planner

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

struct ModelRow {
mut:
	id     i64
	name   string
	age    i64
	active bool
	score  f64
}

struct Lcg {
mut:
	state u64
}

fn (mut l Lcg) next(n int) int {
	l.state = l.state * u64(6364136223846793005) + u64(1442695040888963407)
	return int((l.state >> 33) % u64(n))
}

fn assert_rows_match(out planner.QueryResult, expected []ModelRow) {
	assert out.rows.len == expected.len
	for idx, row in expected {
		assert out.rows[idx][0].int_value == row.id
		assert out.rows[idx][1].string_value == row.name
		assert out.rows[idx][2].int_value == row.age
		assert out.rows[idx][3].bool_value == row.active
		assert out.rows[idx][4].float_value == row.score
	}
}

fn assert_model(mut s lifecycle.Session, model []ModelRow) {
	out := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users/') or { panic(err.msg()) }
	assert out.len == 1
	assert_rows_match(out[0], model)
}

fn find_model(model []ModelRow, id i64) int {
	for idx, row in model {
		if row.id == id {
			return idx
		}
	}
	return -1
}

fn test_model_based_operations_survive_reopen() {
	dir := fresh_dir('vdb_integration_model')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tage /i64//',
		'\tactive /bool//',
		'\tscore /f64//',
		'TABLE/',
	])) or { panic(err.msg()) }
	mut model := []ModelRow{}
	mut rng := Lcg{
		state: u64(88172645463325252)
	}
	names := ['Ada', 'Bo', 'Cy', 'héllo 🌍', '', 'Dee']
	score_texts := ['0.0', '1.5', '3.5', '99.25']
	score_values := [0.0, 1.5, 3.5, 99.25]
	mut next_id := i64(1)
	for step := 0; step < 300; step++ {
		op := rng.next(8)
		if op == 0 {
			name_idx := rng.next(names.len)
			score_idx := rng.next(4)
			age := rng.next(91)
			active := rng.next(2) == 0
			active_text := if active { 'true' } else { 'false' }
			_ = lifecycle.execute_text(mut s, prog([
				'DATA.INSERT INTO users/',
				'\tid /i64/ = ${next_id}/',
				'\tname /str/ = "${names[name_idx]}"/',
				'\tage /i64/ = ${age}/',
				'\tactive /bool/ = ${active_text}/',
				'\tscore /f64/ = ${score_texts[score_idx]}/',
				'DATA/',
			])) or { panic(err.msg()) }
			model << ModelRow{
				id:     next_id
				name:   names[name_idx]
				age:    i64(age)
				active: active
				score:  score_values[score_idx]
			}
			next_id++
		} else if op == 1 {
			assert_model(mut s, model)
		} else if op == 2 {
			target := i64(1 + rng.next(int(next_id)))
			out := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE id /i64/ == ${target}/') or { panic(err.msg()) }
			found := find_model(model, target)
			if found < 0 {
				assert out[0].rows.len == 0
			} else {
				assert_rows_match(out[0], [model[found]])
			}
		} else if op == 3 {
			threshold := rng.next(100)
			out := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE age /i64/ >= ${threshold}/') or { panic(err.msg()) }
			mut expected := []ModelRow{}
			for row in model {
				if row.age >= i64(threshold) {
					expected << row
				}
			}
			assert_rows_match(out[0], expected)
		} else if op == 4 {
			target := i64(1 + rng.next(int(next_id)))
			new_age := rng.next(91)
			_ = lifecycle.execute_text(mut s, 'DATA.UPDATE users SET age /i64/ = ${new_age} WHERE id /i64/ == ${target}/') or { panic(err.msg()) }
			for idx := 0; idx < model.len; idx++ {
				if model[idx].id == target {
					model[idx].age = i64(new_age)
				}
			}
		} else if op == 5 {
			target := i64(1 + rng.next(int(next_id)))
			_ = lifecycle.execute_text(mut s, 'DATA.DELETE FROM users WHERE id /i64/ == ${target}/') or { panic(err.msg()) }
			mut kept := []ModelRow{}
			for row in model {
				if row.id != target {
					kept << row
				}
			}
			model = kept.clone()
		} else if op == 6 {
			threshold := rng.next(91)
			target := i64(1 + rng.next(int(next_id)))
			query := 'DATA.QUERY ALL FROM users WHERE (age /i64/ >= ${threshold} AND active /bool/ == true) OR id /i64/ == ${target}/'
			out := lifecycle.execute_text(mut s, query) or { panic(err.msg()) }
			mut expected := []ModelRow{}
			for row in model {
				if (row.age >= i64(threshold) && row.active) || row.id == target {
					expected << row
				}
			}
			assert_rows_match(out[0], expected)
		} else {
			lifecycle.close(mut s) or { panic(err.msg()) }
			s = lifecycle.open(dir) or { panic(err.msg()) }
			assert_model(mut s, model)
		}
		if step % 50 == 49 {
			lifecycle.close(mut s) or { panic(err.msg()) }
			s = lifecycle.open(dir) or { panic(err.msg()) }
			assert_model(mut s, model)
		}
	}
	assert_model(mut s, model)
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	assert_model(mut reopened, model)
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_index_equivalence() {
	dir := fresh_dir('vdb_integration_index')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tage /i64//',
		'\tactive /bool//',
		'\tscore /f64//',
		'TABLE/',
	])) or { panic(err.msg()) }
	mut model := []ModelRow{}
	for id := i64(1); id <= 30; id++ {
		age := (id * 37) % 90
		active := id % 2 == 0
		active_text := if active { 'true' } else { 'false' }
		_ = lifecycle.execute_text(mut s, prog([
			'DATA.INSERT INTO users/',
			'\tid /i64/ = ${id}/',
			'\tname /str/ = "u${id}"/',
			'\tage /i64/ = ${age}/',
			'\tactive /bool/ = ${active_text}/',
			'\tscore /f64/ = 1.5/',
			'DATA/',
		])) or { panic(err.msg()) }
		model << ModelRow{
			id:     id
			name:   'u${id}'
			age:    age
			active: active
			score:  1.5
		}
	}
	_ = lifecycle.execute_text(mut s, 'INDEX.CREATE users_age ON users (age)/') or { panic(err.msg()) }
	for probe_age := i64(0); probe_age < 90; probe_age += 7 {
		out := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE age /i64/ == ${probe_age}/') or { panic(err.msg()) }
		assert out[0].used_index == true
		mut expected := []ModelRow{}
		for row in model {
			if row.age == probe_age {
				expected << row
			}
		}
		assert_rows_match(out[0], expected)
	}
	_ = lifecycle.execute_text(mut s, 'DATA.UPDATE users SET age /i64/ = 44 WHERE id /i64/ == 5/') or { panic(err.msg()) }
	for idx := 0; idx < model.len; idx++ {
		if model[idx].id == 5 {
			model[idx].age = 44
		}
	}
	_ = lifecycle.execute_text(mut s, 'DATA.DELETE FROM users WHERE id /i64/ == 6/') or { panic(err.msg()) }
	mut kept := []ModelRow{}
	for row in model {
		if row.id != 6 {
			kept << row
		}
	}
	model = kept.clone()
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut reopened, 'DATA.QUERY ALL FROM users WHERE age /i64/ == 44/') or { panic(err.msg()) }
	assert out[0].used_index == true
	mut expected := []ModelRow{}
	for row in model {
		if row.age == 44 {
			expected << row
		}
	}
	assert_rows_match(out[0], expected)
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_btree_range_equivalence() {
	dir := fresh_dir('vdb_integration_btree')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tage /i64//',
		'\tactive /bool//',
		'\tscore /f64//',
		'TABLE/',
	])) or { panic(err.msg()) }
	mut model := []ModelRow{}
	for id := i64(1); id <= 30; id++ {
		age := (id * 37) % 90
		active := id % 2 == 0
		active_text := if active { 'true' } else { 'false' }
		_ = lifecycle.execute_text(mut s, prog([
			'DATA.INSERT INTO users/',
			'\tid /i64/ = ${id}/',
			'\tname /str/ = "u${id}"/',
			'\tage /i64/ = ${age}/',
			'\tactive /bool/ = ${active_text}/',
			'\tscore /f64/ = 1.5/',
			'DATA/',
		])) or { panic(err.msg()) }
		model << ModelRow{
			id:     id
			name:   'u${id}'
			age:    age
			active: active
			score:  1.5
		}
	}
	_ = lifecycle.execute_text(mut s, 'INDEX.CREATE users_age_btree ON users (age) BTREE/') or { panic(err.msg()) }
	out := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE age /i64/ >= 18 AND age /i64/ < 44/') or { panic(err.msg()) }
	assert out[0].used_index == true
	mut expected := []ModelRow{}
	for row in model {
		if row.age >= 18 && row.age < 44 {
			expected << row
		}
	}
	assert_rows_match(out[0], expected)
	out2 := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE age /i64/ > 80/') or { panic(err.msg()) }
	assert out2[0].used_index == true
	mut expected2 := []ModelRow{}
	for row in model {
		if row.age > 80 {
			expected2 << row
		}
	}
	assert_rows_match(out2[0], expected2)
	out3 := lifecycle.execute_text(mut s, 'DATA.QUERY ALL FROM users WHERE age /i64/ <= 7/') or { panic(err.msg()) }
	assert out3[0].used_index == true
	mut expected3 := []ModelRow{}
	for row in model {
		if row.age <= 7 {
			expected3 << row
		}
	}
	assert_rows_match(out3[0], expected3)
	_ = lifecycle.execute_text(mut s, 'DATA.UPDATE users SET age /i64/ = 44 WHERE id /i64/ == 5/') or { panic(err.msg()) }
	for idx := 0; idx < model.len; idx++ {
		if model[idx].id == 5 {
			model[idx].age = 44
		}
	}
	_ = lifecycle.execute_text(mut s, 'DATA.DELETE FROM users WHERE id /i64/ == 6/') or { panic(err.msg()) }
	mut kept := []ModelRow{}
	for row in model {
		if row.id != 6 {
			kept << row
		}
	}
	model = kept.clone()
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	out4 := lifecycle.execute_text(mut reopened, 'DATA.QUERY ALL FROM users WHERE age /i64/ >= 44/') or { panic(err.msg()) }
	assert out4[0].used_index == true
	mut expected4 := []ModelRow{}
	for row in model {
		if row.age >= 44 {
			expected4 << row
		}
	}
	assert_rows_match(out4[0], expected4)
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_constraints_end_to_end() {
	dir := fresh_dir('vdb_integration_constraints')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\temail /str/ UNIQUE NOT NULL/',
		'\tnick /str/ NULL/',
		'\tage /i64/ NOT NULL DEFAULT 18/',
		'TABLE/',
	])) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\temail /str/ = "ada@x"/',
		'DATA/',
	])) or { panic(err.msg()) }
	mut msg := ''
	lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\temail /str/ = "ada@x"/',
		'DATA/',
	])) or {
		msg = err.msg()
	}
	assert msg.contains('unique constraint')
	_ = lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\temail /str/ = "bo@x"/',
		'\tage /i64/ = 30/',
		'DATA/',
	])) or { panic(err.msg()) }
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut reopened, 'DATA.QUERY ALL FROM users/') or { panic(err.msg()) }
	assert out[0].rows.len == 2
	assert out[0].rows[0][2].string_value == ''
	assert out[0].rows[0][3].int_value == 18
	assert out[0].rows[1][3].int_value == 30
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_check_constraints_end_to_end() {
	dir := fresh_dir('vdb_integration_checks')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL CHECK age /i64/ >= 0/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 36/',
		'DATA/',
	])) or { panic(err.msg()) }
	mut msg := ''
	_ = lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = -1/',
		'DATA/',
	])) or {
		msg = err.msg()
		[]planner.QueryResult{}
	}
	assert msg.contains('check constraint')
	_ = lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = 20/',
		'DATA/',
	])) or { panic(err.msg()) }
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut reopened, 'DATA.QUERY age FROM users/') or { panic(err.msg()) }
	assert out[0].rows.len == 2
	assert out[0].rows[1][0].int_value == 20
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_aggregate_order_limit_equivalence() {
	dir := fresh_dir('vdb_integration_aggregate')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tage /i64//',
		'\tactive /bool//',
		'TABLE/',
	])) or { panic(err.msg()) }
	mut model := []ModelRow{}
	for id := i64(1); id <= 20; id++ {
		age := (id * 13) % 50
		active := id % 3 == 0
		active_text := if active { 'true' } else { 'false' }
		_ = lifecycle.execute_text(mut s, prog([
			'DATA.INSERT INTO users/',
			'\tid /i64/ = ${id}/',
			'\tage /i64/ = ${age}/',
			'\tactive /bool/ = ${active_text}/',
			'DATA/',
		])) or { panic(err.msg()) }
		model << ModelRow{
			id:     id
			age:    age
			active: active
		}
	}
	ordered := lifecycle.execute_text(mut s, 'DATA.QUERY id FROM users ORDER BY age DESC LIMIT 5/') or { panic(err.msg()) }
	mut sorted := model.clone()
	sorted.sort_with_compare(fn (a &ModelRow, b &ModelRow) int {
		if a.age > b.age {
			return -1
		}
		if a.age < b.age {
			return 1
		}
		if a.id < b.id {
			return -1
		}
		if a.id > b.id {
			return 1
		}
		return 0
	})
	assert ordered[0].rows.len == 5
	for idx := 0; idx < 5; idx++ {
		assert ordered[0].rows[idx][0].int_value == sorted[idx].id
	}
	grouped := lifecycle.execute_text(mut s, 'DATA.QUERY active, COUNT ALL, SUM age FROM users GROUP BY active/') or { panic(err.msg()) }
	assert grouped[0].rows.len == 2
	for row in grouped[0].rows {
		active_value := row[0].bool_value
		mut expected_count := i64(0)
		mut expected_sum := i64(0)
		for entry in model {
			if entry.active == active_value {
				expected_count++
				expected_sum += entry.age
			}
		}
		assert row[1].int_value == expected_count
		assert row[2].int_value == expected_sum
	}
	total := lifecycle.execute_text(mut s, 'DATA.QUERY COUNT ALL, MAX age FROM users/') or { panic(err.msg()) }
	mut expected_max := i64(0)
	for entry in model {
		if entry.age > expected_max {
			expected_max = entry.age
		}
	}
	assert total[0].rows[0][0].int_value == 20
	assert total[0].rows[0][1].int_value == expected_max
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_alter_end_to_end() {
	dir := fresh_dir('vdb_integration_alter')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tname /str/ NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	])) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, 'TABLE.ALTER users ADD COLUMN age /i64/ NOT NULL DEFAULT 18/') or {
		panic(err.msg())
	}
	_ = lifecycle.execute_text(mut s, 'TABLE.ALTER users RENAME COLUMN name TO full_name/') or {
		panic(err.msg())
	}
	_ = lifecycle.execute_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tfull_name /str/ = "Bo"/',
		'\tage /i64/ = 30/',
		'DATA/',
	])) or { panic(err.msg()) }
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut reopened, 'DATA.QUERY full_name, age FROM users ORDER BY id/') or {
		panic(err.msg())
	}
	assert out[0].columns == ['full_name', 'age']
	assert out[0].rows.len == 2
	assert out[0].rows[0][0].string_value == 'Ada'
	assert out[0].rows[0][1].int_value == 18
	assert out[0].rows[1][0].string_value == 'Bo'
	assert out[0].rows[1][1].int_value == 30
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}

fn test_join_end_to_end() {
	dir := fresh_dir('vdb_integration_join')
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut s, prog([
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
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 10/',
		'\towner_id /i64/ = 1/',
		'\tname /str/ = "Rex"/',
		'DATA/',
	])) or { panic(err.msg()) }
	lifecycle.close(mut s) or { panic(err.msg()) }
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	inner := lifecycle.execute_text(mut reopened, 'DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/') or {
		panic(err.msg())
	}
	assert inner[0].rows.len == 1
	assert inner[0].rows[0][0].string_value == 'Ada'
	assert inner[0].rows[0][1].string_value == 'Rex'
	left := lifecycle.execute_text(mut reopened, 'DATA.QUERY users.name, pets.name FROM users LEFT JOIN pets ON users.id /i64/ == pets.owner_id/') or {
		panic(err.msg())
	}
	assert left[0].rows.len == 2
	assert left[0].rows[1][0].string_value == 'Bo'
	assert left[0].rows[1][1].string_value == ''
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}
