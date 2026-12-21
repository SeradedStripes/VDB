module backup

import os
import planner
import recovery
import vdb
import vql

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn seeded_db(table string, name string) planner.Database {
	mut db := planner.new_database()
	p := vql.parse(prog([
		'TABLE.CREATE ${table}/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO ${table}/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "${name}"/',
		'DATA/',
	])) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	return db
}

fn query_names(dir string, table string) []string {
	reopened := recovery.open(dir) or { panic(err.msg()) }
	mut db := reopened.db
	q := vql.parse('DATA.QUERY name FROM ${table}/') or { panic(err.msg()) }
	out := planner.execute(mut db, q) or { panic(err.msg()) }
	mut names := []string{}
	for row in out[0].rows {
		names << row[0].string_value
	}
	return names
}

fn test_create_verify_and_restore() {
	dir_a := fresh_dir('vdb_backup_source')
	dir_b := fresh_dir('vdb_backup_target')
	backup_path := os.join_path(os.temp_dir(), 'vdb_backup_test_main.vdbbak')
	os.rm(backup_path) or {}
	db_a := seeded_db('users', 'Ada')
	info := create(db_a, dir_a, 0, backup_path) or { panic(err.msg()) }
	assert info.wal_records_applied == 0
	assert info.size_bytes > 40
	assert info.checksum != 0
	verified := verify(backup_path) or { panic(err.msg()) }
	assert verified.wal_records_applied == 0
	assert verified.size_bytes == info.size_bytes
	assert verified.checksum == info.checksum
	db_b := seeded_db('pets', 'Rex')
	other_path := os.join_path(os.temp_dir(), 'vdb_backup_test_other.vdbbak')
	create(db_b, dir_b, 0, other_path) or { panic(err.msg()) }
	restored := restore(backup_path, dir_b) or { panic(err.msg()) }
	assert restored.wal_records_applied == 0
	assert restored.snapshot_bytes > 0
	names := query_names(dir_b, 'users')
	assert names.len == 1
	assert names[0] == 'Ada'
	reopened := recovery.open(dir_b) or { panic(err.msg()) }
	assert reopened.db.tables.len == 1
}

fn test_tampered_backup_rejected_and_live_untouched() {
	dir_a := fresh_dir('vdb_backup_tamper_source')
	dir_b := fresh_dir('vdb_backup_tamper_target')
	backup_path := os.join_path(os.temp_dir(), 'vdb_backup_test_tampered.vdbbak')
	db_a := seeded_db('users', 'Ada')
	create(db_a, dir_a, 0, backup_path) or { panic(err.msg()) }
	db_b := seeded_db('pets', 'Rex')
	other_path := os.join_path(os.temp_dir(), 'vdb_backup_test_tamper_other.vdbbak')
	create(db_b, dir_b, 0, other_path) or { panic(err.msg()) }
	mut data := os.read_bytes(backup_path) or { panic(err.msg()) }
	data[data.len - 1] = data[data.len - 1] ^ u8(0xff)
	os.write_bytes(backup_path, data) or { panic(err.msg()) }
	verify(backup_path) or {
		assert err.msg().contains('checksum')
	}
	restore(backup_path, dir_b) or {
		assert err.msg().contains('checksum')
	}
	names := query_names(dir_b, 'pets')
	assert names.len == 1
	assert names[0] == 'Rex'
}

fn test_missing_backup_errors() {
	missing := os.join_path(os.temp_dir(), 'vdb_backup_does_not_exist.vdbbak')
	verify(missing) or {
		assert err.msg().contains('backup not found')
		return
	}
	assert false
}

fn test_create_from_snapshot_restores() {
	dir := fresh_dir('vdb_backup_from_snapshot_source')
	db := seeded_db('users', 'Ada')
	recovery.checkpoint(db, dir, 0) or { panic(err.msg()) }
	snapshot := os.read_bytes(os.join_path(dir, vdb.snapshot_filename)) or { panic(err.msg()) }
	artifact := os.join_path(os.temp_dir(), 'vdb_backup_test_from_snapshot.vdbbak')
	os.rm(artifact) or {}
	info := create_from_snapshot(snapshot, 0, artifact) or { panic(err.msg()) }
	assert info.size_bytes == snapshot.len + backup_header_len
	verified := verify(artifact) or { panic(err.msg()) }
	assert verified.checksum == info.checksum
	target := fresh_dir('vdb_backup_from_snapshot_target')
	restore(artifact, target) or { panic(err.msg()) }
	names := query_names(target, 'users')
	assert names.len == 1
	assert names[0] == 'Ada'
}
