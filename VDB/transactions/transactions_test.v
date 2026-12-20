module transactions

import planner
import vql

fn prog(lines []string) string {
	return lines.join('\n')
}

fn seeded_db() planner.Database {
	mut db := planner.new_database()
	p := vql.parse(prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'TABLE.CREATE pets/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	])) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	return db
}

fn exec_txn(mut txn &Transaction, input string) []planner.QueryResult {
	p := vql.parse(input) or { panic(err.msg()) }
	return execute(mut txn, p) or { panic(err.msg()) }
}

fn query_count(db planner.Database, text string) int {
	mut copy := db
	p := vql.parse(text) or { panic(err.msg()) }
	out := planner.execute(mut copy, p) or { panic(err.msg()) }
	if out.len == 0 {
		return 0
	}
	return out[0].rows.len
}

fn insert_user(id int, name string) string {
	return prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = ${id}/',
		'\tname /str/ = "${name}"/',
		'DATA/',
	])
}

fn test_snapshot_isolation_and_commit() {
	mut db := seeded_db()
	mut txn := begin(db)
	mut other := begin(db)
	_ = exec_txn(mut txn, insert_user(1, 'Ada'))
	assert query_count(db, 'DATA.QUERY ALL FROM users/') == 0
	other_out := exec_txn(mut other, 'DATA.QUERY ALL FROM users/')
	assert other_out[0].rows.len == 0
	commit(mut txn, mut db) or { panic(err.msg()) }
	assert txn.is_active() == false
	assert query_count(db, 'DATA.QUERY ALL FROM users/') == 1
}

fn test_write_write_conflict() {
	mut db := seeded_db()
	mut txn1 := begin(db)
	mut txn2 := begin(db)
	_ = exec_txn(mut txn1, insert_user(1, 'Ada'))
	_ = exec_txn(mut txn2, insert_user(2, 'Bo'))
	commit(mut txn1, mut db) or { panic(err.msg()) }
	commit(mut txn2, mut db) or {
		assert err.msg().contains('transaction conflict')
		assert txn2.is_active() == false
		return
	}
	assert false
}

fn test_disjoint_writes_both_commit() {
	mut db := seeded_db()
	mut txn1 := begin(db)
	mut txn2 := begin(db)
	_ = exec_txn(mut txn1, insert_user(1, 'Ada'))
	_ = exec_txn(mut txn2, prog([
		'DATA.INSERT INTO pets/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Rex"/',
		'DATA/',
	]))
	commit(mut txn1, mut db) or { panic(err.msg()) }
	commit(mut txn2, mut db) or { panic(err.msg()) }
	assert query_count(db, 'DATA.QUERY ALL FROM users/') == 1
	assert query_count(db, 'DATA.QUERY ALL FROM pets/') == 1
}

fn test_read_only_transaction_survives_writer() {
	mut db := seeded_db()
	mut reader := begin(db)
	mut writer := begin(db)
	_ = exec_txn(mut reader, 'DATA.QUERY ALL FROM users/')
	_ = exec_txn(mut writer, insert_user(1, 'Ada'))
	commit(mut writer, mut db) or { panic(err.msg()) }
	commit(mut reader, mut db) or { panic(err.msg()) }
	assert query_count(db, 'DATA.QUERY ALL FROM users/') == 1
}

fn test_rollback_discards() {
	mut db := seeded_db()
	mut txn := begin(db)
	_ = exec_txn(mut txn, insert_user(1, 'Ada'))
	rollback(mut txn)
	assert txn.is_active() == false
	assert query_count(db, 'DATA.QUERY ALL FROM users/') == 0
	p := vql.parse(insert_user(2, 'Bo')) or { panic(err.msg()) }
	execute(mut txn, p) or {
		assert err.msg().contains('not active')
		return
	}
	assert false
}

fn test_create_table_conflict() {
	mut db := seeded_db()
	mut txn1 := begin(db)
	mut txn2 := begin(db)
	_ = exec_txn(mut txn1, prog([
		'TABLE.CREATE tags/',
		'\tid /i64//',
		'TABLE/',
	]))
	_ = exec_txn(mut txn2, prog([
		'TABLE.CREATE tags/',
		'\tid /i64//',
		'TABLE/',
	]))
	commit(mut txn1, mut db) or { panic(err.msg()) }
	commit(mut txn2, mut db) or {
		assert err.msg().contains('transaction conflict')
		return
	}
	assert false
}
