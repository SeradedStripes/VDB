module storage

import os
import memory
import planner
import vql

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn seeded_db(dir string) planner.Database {
	mut db := planner.new_database()
	input := prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'\tactive /bool//',
		'\tscore /f64//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada Lovelace"/',
		'\tactive /bool/ = true/',
		'\tscore /f64/ = 3.5/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = ""/',
		'\tactive /bool/ = false/',
		'\tscore /f64/ = 1.0/',
		'DATA/',
	])
	p := vql.parse(input) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 2) or { panic(err.msg()) }
	return db
}

fn test_save_load_roundtrip() {
	dir := fresh_dir('vdb_storage_roundtrip')
	seeded_db(dir)
	info := load_with_info(dir) or { panic(err.msg()) }
	assert info.wal_records_applied == 2
	assert info.db.tables.len == 1
	table := info.db.tables['users'] or { panic('users table missing') }
	assert table.columns.len == 4
	located := planner.located_rows(table) or { panic(err.msg()) }
	assert located.len == 2
	assert located[0].values[1].string_value == 'Ada Lovelace'
	assert located[0].values[3].float_value == 3.5
	assert located[1].values[1].string_value == ''
	assert located[1].values[2].bool_value == false
}

fn test_load_missing_snapshot_is_empty() {
	dir := fresh_dir('vdb_storage_missing')
	info := load_with_info(dir) or { panic(err.msg()) }
	assert info.db.tables.len == 0
	assert info.wal_records_applied == 0
}

fn load_err(dir string) string {
	load_with_info(dir) or { return err.msg() }
	return ''
}

fn test_truncated_snapshot_rejected() {
	dir := fresh_dir('vdb_storage_truncated')
	seeded_db(dir)
	path := os.join_path(dir, snapshot_filename)
	data := os.read_bytes(path) or { panic(err.msg()) }
	os.write_bytes(path, data[..data.len / 2]) or { panic(err.msg()) }
	assert load_err(dir).contains('corrupt snapshot')
}

fn test_checksum_mismatch_rejected() {
	dir := fresh_dir('vdb_storage_checksum')
	seeded_db(dir)
	path := os.join_path(dir, snapshot_filename)
	mut data := os.read_bytes(path) or { panic(err.msg()) }
	data[memory.page_header_len + snapshot_header_len] = data[memory.page_header_len + snapshot_header_len] ^ u8(0xff)
	os.write_bytes(path, data) or { panic(err.msg()) }
	assert load_err(dir).contains('checksum')
}

fn test_index_definitions_persist() {
	dir := fresh_dir('vdb_storage_index')
	mut db := seeded_db(dir)
	p := vql.parse('INDEX.CREATE users_score ON users (score)/') or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	loaded := load(dir) or { panic(err.msg()) }
	q := vql.parse('DATA.QUERY name FROM users WHERE score /f64/ == 3.5/') or { panic(err.msg()) }
	mut loaded_mut := loaded
	out := planner.execute(mut loaded_mut, q) or { panic(err.msg()) }
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada Lovelace'
}

fn test_btree_definitions_persist() {
	dir := fresh_dir('vdb_storage_btree')
	mut db := seeded_db(dir)
	p := vql.parse('INDEX.CREATE users_score_btree ON users (score) BTREE/') or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	loaded := load(dir) or { panic(err.msg()) }
	mut loaded_mut := loaded
	q := vql.parse('DATA.QUERY name FROM users WHERE score /f64/ >= 3.0/') or { panic(err.msg()) }
	out := planner.execute(mut loaded_mut, q) or { panic(err.msg()) }
	assert out[0].used_index == true
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada Lovelace'
}

fn test_column_constraints_persist() {
	dir := fresh_dir('vdb_storage_constraints')
	mut db := planner.new_database()
	p := vql.parse(prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\temail /str/ UNIQUE NOT NULL/',
		'\tnick /str/ NULL/',
		'\tage /i64/ NOT NULL DEFAULT 18/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\temail /str/ = "ada@x"/',
		'DATA/',
	])) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	loaded := load(dir) or { panic(err.msg()) }
	table := loaded.tables['users'] or { panic('users table missing') }
	assert table.columns[0].primary_key == true
	assert table.columns[1].unique == true
	assert table.columns[2].nullable == true
	assert table.columns[3].has_default == true
	assert table.columns[3].default_value or { panic('missing default') }.int_value == 18
	mut loaded_mut := loaded
	ins := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\temail /str/ = "bo@x"/',
		'DATA/',
	])) or { panic(err.msg()) }
	planner.execute(mut loaded_mut, ins) or { panic(err.msg()) }
	q := vql.parse('DATA.QUERY ALL FROM users WHERE id /i64/ == 2/') or { panic(err.msg()) }
	out := planner.execute(mut loaded_mut, q) or { panic(err.msg()) }
	assert out[0].rows[0][2].string_value == ''
	assert out[0].rows[0][3].int_value == 18
}

fn test_check_constraints_persist() {
	dir := fresh_dir('vdb_storage_checks')
	mut db := planner.new_database()
	p := vql.parse(prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'\tage /i64/ NOT NULL DEFAULT 18 CHECK age /i64/ >= 0/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	])) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	loaded := load(dir) or { panic(err.msg()) }
	table := loaded.tables['users'] or { panic('users table missing') }
	assert table.columns[1].checks.len == 1
	mut loaded_mut := loaded
	bad := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tage /i64/ = -1/',
		'DATA/',
	])) or { panic(err.msg()) }
	mut msg := ''
	_ = planner.execute(mut loaded_mut, bad) or {
		msg = err.msg()
		[]planner.QueryResult{}
	}
	assert msg.contains('check constraint')
}

fn test_multipage_snapshot_roundtrip() {
	dir := fresh_dir('vdb_storage_multipage')
	mut db := planner.new_database()
	mut lines := [
		'TABLE.CREATE items/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	]
	for i := 1; i <= 600; i++ {
		lines << [
			'DATA.INSERT INTO items/',
			'\tid /i64/ = ${i}/',
			'\tname /str/ = "item-${i}-with-a-fairly-long-name"/',
			'DATA/',
		]
	}
	p := vql.parse(prog(lines)) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	path := os.join_path(dir, snapshot_filename)
	assert os.file_size(path) % u64(page_size) == 0
	assert os.file_size(path) > u64(page_size)
	info := load_with_info(dir) or { panic(err.msg()) }
	assert info.page_misses >= 2
	table := info.db.tables['items'] or { panic('items table missing') }
	located := planner.located_rows(table) or { panic(err.msg()) }
	assert located.len == 600
	assert located[599].values[1].string_value == 'item-600-with-a-fairly-long-name'
}

fn test_alter_schema_persists() {
	dir := fresh_dir('vdb_storage_alter')
	mut db := seeded_db(dir)
	p := vql.parse(prog([
		'TABLE.ALTER users ADD COLUMN nick /str/ NOT NULL DEFAULT "n/a"/',
		'TABLE.ALTER users RENAME COLUMN name TO full_name/',
		'TABLE.ALTER users DROP COLUMN active/',
	])) or { panic(err.msg()) }
	planner.execute(mut db, p) or { panic(err.msg()) }
	save(db, dir, 0) or { panic(err.msg()) }
	loaded := load(dir) or { panic(err.msg()) }
	table := loaded.tables['users'] or { panic('users table missing') }
	assert table.columns.len == 4
	assert table.columns[1].name == 'full_name'
	assert table.columns[3].name == 'nick'
	mut loaded_mut := loaded
	q := vql.parse('DATA.QUERY full_name, nick FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut loaded_mut, q) or { panic(err.msg()) }
	assert out[0].rows[0][0].string_value == 'Ada Lovelace'
	assert out[0].rows[0][1].string_value == 'n/a'
}

fn test_snapshot_permissions() {
	dir := fresh_dir('vdb_storage_perms')
	seeded_db(dir)
	dir_stat := os.stat(dir) or { panic(err.msg()) }
	assert (dir_stat.mode & 0o777) == 0o700
	file_stat := os.stat(os.join_path(dir, snapshot_filename)) or { panic(err.msg()) }
	assert (file_stat.mode & 0o777) == 0o600
}

fn test_applied_records_reads_header_only() {
	dir := fresh_dir('vdb_storage_applied')
	assert applied_records(dir) or { -1 } == 0
	seeded_db(dir)
	assert applied_records(dir) or { -1 } == 2
}

fn test_snapshot_payload_is_compressed() {
	dir := fresh_dir('vdb_storage_compressed')
	seeded_db(dir)
	path := os.join_path(dir, snapshot_filename)
	data := os.read_bytes(path) or { panic(err.msg()) }
	payload_start := memory.page_header_len + 32
	assert data[payload_start..payload_start + 4].bytestr() == 'VZC1'
	info := load_with_info(dir) or { panic(err.msg()) }
	assert info.db.tables.len == 1
}
