module maintenance

import os
import planner
import recovery
import vql

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn test_should_compact_by_records() {
	policy := CheckpointPolicy{
		max_wal_records: 3
	}
	assert should_compact(2, 0, policy) == false
	assert should_compact(3, 0, policy) == true
	assert should_compact(4, 0, policy) == true
}

fn test_should_compact_by_bytes() {
	policy := CheckpointPolicy{
		max_wal_bytes: 100
	}
	assert should_compact(0, 99, policy) == false
	assert should_compact(0, 100, policy) == true
}

fn test_should_compact_disabled_policy() {
	policy := CheckpointPolicy{}
	assert should_compact(999, 999999, policy) == false
}

fn test_compact_dir_resets_wal() {
	dir := fresh_dir('vdb_maintenance_compact')
	mut db := planner.new_database()
	mut wal_records := 0
	p := vql.parse(prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	])) or { panic(err.msg()) }
	res := recovery.execute(mut db, dir, p, wal_records) or { panic(err.msg()) }
	wal_records = res.wal_records
	assert wal_records > 0
	assert wal_size(dir) > 0
	new_count := compact(db, dir, wal_records) or { panic(err.msg()) }
	assert new_count == 0
	assert wal_size(dir) == 0
	reopened := recovery.open(dir) or { panic(err.msg()) }
	assert reopened.wal_records == 0
	assert reopened.db.tables.len == 1
}

fn test_remove_durable_files() {
	dir := fresh_dir('vdb_maintenance_remove')
	os.mkdir_all(dir, mode: 0o755) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'data.snapshot'), 'x') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'data.wal'), 'y') or { panic(err.msg()) }
	remove_durable_files(dir) or { panic(err.msg()) }
	assert os.exists(os.join_path(dir, 'data.snapshot')) == false
	assert os.exists(os.join_path(dir, 'data.wal')) == false
}
