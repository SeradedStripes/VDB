module recovery

import os
import planner
import storage
import vql
import wal

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn exec_persistent(mut db planner.Database, dir string, input string, wal_records int) ExecResult {
	p := vql.parse(input) or { panic(err.msg()) }
	return execute(mut db, dir, p, wal_records) or { panic(err.msg()) }
}

fn create_and_insert_ada() string {
	return prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	])
}

fn insert_bo_lines() []string {
	return [
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]
}

fn query_names(mut db planner.Database) []string {
	p := vql.parse('DATA.QUERY name FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut db, p) or { panic(err.msg()) }
	mut names := []string{}
	for row in out[0].rows {
		names << row[0].string_value
	}
	return names
}

fn test_open_fresh_dir_is_empty() {
	dir := fresh_dir('vdb_recovery_fresh')
	result := open(dir) or { panic(err.msg()) }
	assert result.db.tables.len == 0
	assert result.wal_records == 0
}

fn test_persistent_execute_survives_reopen() {
	dir := fresh_dir('vdb_recovery_reopen')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	assert wal_records == 2
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 2
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 1
	assert names[0] == 'Ada'
}

fn test_torn_wal_tail_truncated_on_open() {
	dir := fresh_dir('vdb_recovery_torn')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	mut f := os.open_file(os.join_path(dir, wal.wal_filename), 'a') or { panic(err.msg()) }
	f.write([u8(31), u8(0), u8(0), u8(0), u8(9)]) or { panic(err.msg()) }
	f.flush()
	f.close()
	reopened := open(dir) or { panic(err.msg()) }
	mut db2 := reopened.db
	assert query_names(mut db2).len == 1
	records := wal.read_records(dir) or { panic(err.msg()) }
	assert records.valid_bytes == records.total_bytes
}

fn test_checkpoint_skips_applied_records() {
	dir := fresh_dir('vdb_recovery_checkpoint')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	checkpoint(db, dir, wal_records) or { panic(err.msg()) }
	wal_records = exec_persistent(mut db, dir, prog(insert_bo_lines()), wal_records).wal_records
	assert wal_records == 3
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 3
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 2
	assert names[0] == 'Ada'
	assert names[1] == 'Bo'
}

fn test_tx_commit_and_rollback_survive_reopen() {
	dir := fresh_dir('vdb_recovery_tx')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	commit_prog := prog([
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 2/',
		'\t\tname /str/ = "Bo"/',
		'\tDATA/',
		'\tTX.COMMIT/',
		'TX/',
	])
	wal_records = exec_persistent(mut db, dir, commit_prog, wal_records).wal_records
	rollback_prog := prog([
		'TX.BEGIN/',
		'\tDATA.INSERT INTO users/',
		'\t\tid /i64/ = 3/',
		'\t\tname /str/ = "Cy"/',
		'\tDATA/',
		'\tTX.ROLLBACK/',
		'TX/',
	])
	wal_records = exec_persistent(mut db, dir, rollback_prog, wal_records).wal_records
	reopened := open(dir) or { panic(err.msg()) }
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 2
	assert names[0] == 'Ada'
	assert names[1] == 'Bo'
}

fn test_compact_clears_wal_and_preserves_data() {
	dir := fresh_dir('vdb_recovery_compact')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	wal_records = exec_persistent(mut db, dir, prog(insert_bo_lines()), wal_records).wal_records
	assert wal_records == 3
	wal_records = compact(db, dir, wal_records) or { panic(err.msg()) }
	assert wal_records == 0
	records := wal.read_records(dir) or { panic(err.msg()) }
	assert records.payloads.len == 0
	assert records.total_bytes == 0
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 0
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 2
	assert names[0] == 'Ada'
	assert names[1] == 'Bo'
}

fn test_compact_then_write_then_reopen() {
	dir := fresh_dir('vdb_recovery_compact_then_write')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	wal_records = compact(db, dir, wal_records) or { panic(err.msg()) }
	wal_records = exec_persistent(mut db, dir, prog(insert_bo_lines()), wal_records).wal_records
	assert wal_records == 1
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 1
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 2
}

fn test_open_tolerates_compaction_window() {
	dir := fresh_dir('vdb_recovery_compaction_window')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, create_and_insert_ada(), wal_records).wal_records
	storage.save(db, dir, wal_records) or { panic(err.msg()) }
	wal.clear(dir) or { panic(err.msg()) }
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 0
	mut db2 := reopened.db
	names := query_names(mut db2)
	assert names.len == 1
	assert names[0] == 'Ada'
}

fn test_index_replayed_from_wal() {
	dir := fresh_dir('vdb_recovery_index_replay')
	mut db := planner.new_database()
	mut wal_records := 0
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
		'INDEX.CREATE users_id ON users (id)/',
	])
	wal_records = exec_persistent(mut db, dir, input, wal_records).wal_records
	reopened := open(dir) or { panic(err.msg()) }
	mut db2 := reopened.db
	q := vql.parse('DATA.QUERY name FROM users WHERE id /i64/ == 1/') or { panic(err.msg()) }
	out := planner.execute(mut db2, q) or { panic(err.msg()) }
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
}

fn test_btree_replayed_from_wal() {
	dir := fresh_dir('vdb_recovery_btree_replay')
	mut db := planner.new_database()
	mut wal_records := 0
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tage /i64//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'\tage /i64/ = 36/',
		'DATA/',
		'INDEX.CREATE users_age_btree ON users (age) BTREE/',
	])
	wal_records = exec_persistent(mut db, dir, input, wal_records).wal_records
	reopened := open(dir) or { panic(err.msg()) }
	mut db2 := reopened.db
	q := vql.parse('DATA.QUERY name FROM users WHERE age /i64/ >= 18/') or { panic(err.msg()) }
	out := planner.execute(mut db2, q) or { panic(err.msg()) }
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
}

fn test_unique_violation_is_not_logged() {
	dir := fresh_dir('vdb_recovery_unique_not_logged')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tname /str/ NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	]), wal_records).wal_records
	before := wal.read_records(dir) or { panic(err.msg()) }
	dup := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Other"/',
		'DATA/',
	])) or { panic(err.msg()) }
	mut msg := ''
	execute(mut db, dir, dup, wal_records) or {
		msg = err.msg()
	}
	assert msg.contains('unique constraint')
	after := wal.read_records(dir) or { panic(err.msg()) }
	assert after.payloads.len == before.payloads.len
	reopened := open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == before.payloads.len
	mut db2 := reopened.db
	q := vql.parse('DATA.QUERY name FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut db2, q) or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
}

fn test_check_violation_is_not_logged() {
	dir := fresh_dir('vdb_recovery_check_not_logged')
	mut db := planner.new_database()
	mut wal_records := 0
	wal_records = exec_persistent(mut db, dir, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL CHECK age /i64/ >= 0/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tage /i64/ = 36/',
		'DATA/',
	]), wal_records).wal_records
	before := wal.read_records(dir) or { panic(err.msg()) }
	bad := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = -1/',
		'DATA/',
	])) or { panic(err.msg()) }
	mut msg := ''
	_ = execute(mut db, dir, bad, wal_records) or {
		msg = err.msg()
		ExecResult{
			outcomes:    []planner.QueryResult{}
			wal_records: wal_records
		}
	}
	assert msg.contains('check constraint')
	after := wal.read_records(dir) or { panic(err.msg()) }
	assert after.payloads.len == before.payloads.len
	reopened := open(dir) or { panic(err.msg()) }
	mut db2 := reopened.db
	q := vql.parse('DATA.QUERY age FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut db2, q) or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].int_value == 36
}
