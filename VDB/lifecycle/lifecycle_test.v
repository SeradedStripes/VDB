module lifecycle

import os
import planner
import recovery
import storage
import vql

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn create_and_insert() string {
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

fn exec_text(mut s Session, input string) []planner.QueryResult {
	return execute_text(mut s, input) or { panic(err.msg()) }
}

fn test_open_execute_close_reopen() {
	dir := fresh_dir('vdb_lifecycle_reopen')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	assert s.wal_records == 2
	close(mut s) or { panic(err.msg()) }
	assert s.opened == false
	mut s2 := open(dir) or { panic(err.msg()) }
	out := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s2) or { panic(err.msg()) }
}

fn test_close_checkpoints_snapshot() {
	dir := fresh_dir('vdb_lifecycle_checkpoint')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	close(mut s) or { panic(err.msg()) }
	info := storage.load_with_info(dir) or { panic(err.msg()) }
	assert info.wal_records_applied == 2
	assert info.db.tables.len == 1
}

fn test_wal_only_recovery_without_close() {
	dir := fresh_dir('vdb_lifecycle_wal_only')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	recovered := recovery.open(dir) or { panic(err.msg()) }
	mut db := recovered.db
	p := vql.parse('DATA.QUERY name FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut db, p) or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_execute_on_closed_session_rejected() {
	dir := fresh_dir('vdb_lifecycle_closed')
	mut s := open(dir) or { panic(err.msg()) }
	close(mut s) or { panic(err.msg()) }
	execute_text(mut s, 'DATA.QUERY ALL FROM users/') or {
		assert err.msg().contains('not open')
	}
}

fn test_double_close_rejected() {
	dir := fresh_dir('vdb_lifecycle_double_close')
	mut s := open(dir) or { panic(err.msg()) }
	close(mut s) or { panic(err.msg()) }
	close(mut s) or {
		assert err.msg().contains('already closed')
	}
}

fn test_zero_value_session_rejected() {
	mut s := Session{}
	execute_text(mut s, 'DATA.QUERY ALL FROM users/') or {
		assert err.msg().contains('not open')
	}
}

fn test_failed_program_leaves_session_usable() {
	dir := fresh_dir('vdb_lifecycle_failed_program')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	assert s.wal_records == 2
	execute_text(mut s, 'DATA.QUERY nickname FROM users/') or {
		assert err.msg().contains('unknown column')
	}
	assert s.wal_records == 2
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_execute_parsed_program_api() {
	dir := fresh_dir('vdb_lifecycle_parsed')
	mut s := open(dir) or { panic(err.msg()) }
	p := vql.parse(create_and_insert()) or { panic(err.msg()) }
	out := execute(mut s, p) or { panic(err.msg()) }
	assert out.len == 0
	assert s.wal_records == 2
	close(mut s) or { panic(err.msg()) }
}

fn test_failed_open_then_retry_succeeds() {
	dir := fresh_dir('vdb_lifecycle_failed_open')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	close(mut s) or { panic(err.msg()) }
	path := os.join_path(dir, storage.snapshot_filename)
	mut data := os.read_bytes(path) or { panic(err.msg()) }
	data[data.len - 1] = data[data.len - 1] ^ u8(0xff)
	os.write_bytes(path, data) or { panic(err.msg()) }
	open(dir) or {
		assert err.msg().contains('corrupt snapshot')
	}
	storage.save(planner.new_database(), dir, 0) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	close(mut s2) or { panic(err.msg()) }
}

fn test_empty_dir_rejected() {
	open('') or {
		assert err.msg().contains('must not be empty')
	}
}
