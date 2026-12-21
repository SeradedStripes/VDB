module wal

import os

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn append_raw(dir string, bytes []u8) {
	os.mkdir_all(dir, mode: 0o700) or { panic(err.msg()) }
	mut f := os.open_file(os.join_path(dir, wal_filename), 'a') or { panic(err.msg()) }
	f.write(bytes) or { panic(err.msg()) }
	f.flush()
	f.close()
}

fn test_append_and_read_records() {
	dir := fresh_dir('vdb_wal_roundtrip')
	append(dir, 'TABLE.CREATE users/') or { panic(err.msg()) }
	append(dir, 'DATA.INSERT INTO users/\n\tid /i64/ = 1/\nDATA/') or { panic(err.msg()) }
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 2
	assert result.payloads[0] == 'TABLE.CREATE users/'
	assert result.payloads[1] == 'DATA.INSERT INTO users/\n\tid /i64/ = 1/\nDATA/'
	assert result.valid_bytes == result.total_bytes
}

fn test_missing_wal_reads_empty() {
	dir := fresh_dir('vdb_wal_missing')
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 0
	assert result.total_bytes == 0
}

fn test_torn_tail_stops_at_last_valid_record() {
	dir := fresh_dir('vdb_wal_torn')
	append(dir, 'first/') or { panic(err.msg()) }
	append_raw(dir, [u8(20), u8(0), u8(0)])
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 1
	assert result.payloads[0] == 'first/'
	assert result.valid_bytes < result.total_bytes
	truncate(dir, result.valid_bytes) or { panic(err.msg()) }
	after := read_records(dir) or { panic(err.msg()) }
	assert after.valid_bytes == after.total_bytes
	assert after.payloads.len == 1
}

fn test_checksum_mismatch_stops_replay() {
	dir := fresh_dir('vdb_wal_checksum')
	append(dir, 'first/') or { panic(err.msg()) }
	append(dir, 'second/') or { panic(err.msg()) }
	path := os.join_path(dir, wal_filename)
	mut data := os.read_bytes(path) or { panic(err.msg()) }
	data[data.len - 1] = data[data.len - 1] ^ u8(0xff)
	os.write_bytes(path, data) or { panic(err.msg()) }
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 1
	assert result.valid_bytes < result.total_bytes
}

fn test_clear_removes_records() {
	dir := fresh_dir('vdb_wal_clear')
	append(dir, 'first/') or { panic(err.msg()) }
	append(dir, 'second/') or { panic(err.msg()) }
	clear(dir) or { panic(err.msg()) }
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 0
	assert result.valid_bytes == 0
	assert result.total_bytes == 0
}

fn test_file_size_tracks_bytes() {
	dir := fresh_dir('vdb_wal_size')
	assert file_size(dir) == 0
	append(dir, 'one/') or { panic(err.msg()) }
	before := file_size(dir)
	assert before > 0
	append(dir, 'two/') or { panic(err.msg()) }
	assert file_size(dir) > before
	clear(dir) or { panic(err.msg()) }
	assert file_size(dir) == 0
}

fn test_wal_permissions() {
	dir := fresh_dir('vdb_wal_perms')
	append(dir, 'x/') or { panic(err.msg()) }
	dir_stat := os.stat(dir) or { panic(err.msg()) }
	assert (dir_stat.mode & 0o777) == 0o700
	file_stat := os.stat(os.join_path(dir, wal_filename)) or { panic(err.msg()) }
	assert (file_stat.mode & 0o777) == 0o600
}

fn test_appended_records_are_compressed() {
	dir := fresh_dir('vdb_wal_compressed')
	append(dir, 'TABLE.DESCRIBE users/') or { panic(err.msg()) }
	data := os.read_bytes(os.join_path(dir, wal_filename)) or { panic(err.msg()) }
	// The first record frame is a 12 byte header followed by the stored payload.
	assert data[12..16].bytestr() == 'VZC1'
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads[0] == 'TABLE.DESCRIBE users/'
	assert result.stored_lens[0] == data.len - 12
	assert result.offset_after(1) == data.len
}

fn test_legacy_uncompressed_record_still_reads() {
	dir := fresh_dir('vdb_wal_legacy')
	legacy_payload := 'TABLE.DESCRIBE users/'
	mut raw := []u8{}
	append_u32_le(mut raw, u32(legacy_payload.len))
	append_u64_le(mut raw, fnv1a64(legacy_payload.bytes()))
	raw << legacy_payload.bytes()
	append_raw(dir, raw)
	result := read_records(dir) or { panic(err.msg()) }
	assert result.payloads.len == 1
	assert result.payloads[0] == legacy_payload
}
