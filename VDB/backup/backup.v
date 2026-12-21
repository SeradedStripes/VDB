module backup

import os
import planner
import recovery
import storage
import time
import vdb
import wal

const backup_magic = 'VDBB'
const backup_version = u32(1)
const backup_header_len = 40
const restore_staging_dirname = '.restore-staging'

// Information about a verified backup artifact.
pub struct BackupInfo {
pub:
	path                string
	size_bytes          int
	wal_records_applied int
	checksum            u64
	created_unix_micro  i64
}

// Information about a completed restore.
pub struct RestoreInfo {
pub:
	path                string
	wal_records_applied int
	snapshot_bytes      int
}

fn append_u32_le(mut buf []u8, v u32) {
	for i := 0; i < 4; i++ {
		buf << u8((v >> u32(i * 8)) & u32(0xff))
	}
}

fn append_u64_le(mut buf []u8, v u64) {
	for i := 0; i < 8; i++ {
		buf << u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn append_i64_le(mut buf []u8, v i64) {
	append_u64_le(mut buf, u64(v))
}

fn read_u32_le(data []u8, offset int) u32 {
	mut v := u32(0)
	for i := 0; i < 4; i++ {
		v |= u32(data[offset + i]) << u32(i * 8)
	}
	return v
}

fn read_u64_le(data []u8, offset int) u64 {
	mut v := u64(0)
	for i := 0; i < 8; i++ {
		v |= u64(data[offset + i]) << u64(i * 8)
	}
	return v
}

fn fnv1a64(data []u8) u64 {
	mut h := u64(0xcbf29ce484222325)
	for b in data {
		h ^= u64(b)
		h *= u64(0x100000001b3)
	}
	return h
}

fn parse_backup_bytes(data []u8, path string) !BackupInfo {
	if data.len < backup_header_len {
		return error('corrupt backup: truncated header')
	}
	for i := 0; i < 4; i++ {
		if data[i] != backup_magic.bytes()[i] {
			return error('corrupt backup: bad magic')
		}
	}
	version := read_u32_le(data, 4)
	if version != backup_version {
		return error('corrupt backup: unsupported version ${version}')
	}
	created := i64(read_u64_le(data, 8))
	applied := read_u64_le(data, 16)
	if applied > u64(1000000000) {
		return error('corrupt backup: invalid WAL record count')
	}
	payload_len := read_u64_le(data, 24)
	if payload_len != u64(data.len - backup_header_len) {
		return error('corrupt backup: payload length mismatch')
	}
	stored_checksum := read_u64_le(data, 32)
	payload := data[backup_header_len..]
	if fnv1a64(payload) != stored_checksum {
		return error('corrupt backup: checksum mismatch')
	}
	if payload.len < 32 {
		return error('corrupt backup: embedded snapshot truncated')
	}
	return BackupInfo{
		path:                path
		size_bytes:          data.len
		wal_records_applied: int(applied)
		checksum:            stored_checksum
		created_unix_micro:  created
	}
}

// Creates a verified backup artifact from a checkpoint snapshot of the database.
// The database is checkpointed into its directory first.
// The backup file is written to a temporary path and renamed into place.
pub fn create(db planner.Database, dir string, wal_records int, backup_path string) !BackupInfo {
	recovery.checkpoint(db, dir, wal_records)!
	snapshot_bytes := os.read_bytes(os.join_path(dir, vdb.snapshot_filename))!
	mut buf := []u8{}
	for b in backup_magic.bytes() {
		buf << b
	}
	append_u32_le(mut buf, backup_version)
	created := time.now().unix_micro()
	append_i64_le(mut buf, created)
	append_u64_le(mut buf, u64(wal_records))
	append_u64_le(mut buf, u64(snapshot_bytes.len))
	append_u64_le(mut buf, fnv1a64(snapshot_bytes))
	buf << snapshot_bytes
	tmp_path := backup_path + '.tmp'
	mut f := os.open_file(tmp_path, 'ws', 0o600)!
	f.write(buf)!
	f.flush()
	f.close()
	os.rename(tmp_path, backup_path)!
	return BackupInfo{
		path:                backup_path
		size_bytes:          buf.len
		wal_records_applied: wal_records
		checksum:            fnv1a64(snapshot_bytes)
		created_unix_micro:  created
	}
}

// Writes a backup artifact around snapshot bytes that were received from elsewhere.
// The artifact is verifiable and restorable exactly like a local backup.
pub fn create_from_snapshot(snapshot_bytes []u8, wal_records_applied int, backup_path string) !BackupInfo {
	mut buf := []u8{}
	for b in backup_magic.bytes() {
		buf << b
	}
	append_u32_le(mut buf, backup_version)
	created := time.now().unix_micro()
	append_i64_le(mut buf, created)
	append_u64_le(mut buf, u64(wal_records_applied))
	append_u64_le(mut buf, u64(snapshot_bytes.len))
	checksum := fnv1a64(snapshot_bytes)
	append_u64_le(mut buf, checksum)
	buf << snapshot_bytes
	tmp_path := backup_path + '.tmp'
	mut f := os.open_file(tmp_path, 'ws', 0o600)!
	f.write(buf)!
	f.flush()
	f.close()
	os.rename(tmp_path, backup_path)!
	return BackupInfo{
		path:                backup_path
		size_bytes:          buf.len
		wal_records_applied: wal_records_applied
		checksum:            checksum
		created_unix_micro:  created
	}
}

// Verifies a backup artifact header, length, and checksum without restoring it.
pub fn verify(backup_path string) !BackupInfo {
	if !os.exists(backup_path) {
		return error('backup not found: ${backup_path}')
	}
	data := os.read_bytes(backup_path)!
	return parse_backup_bytes(data, backup_path)!
}

fn embedded_snapshot(data []u8) []u8 {
	return data[backup_header_len..].clone()
}

// Restores a verified backup into a database directory.
// The live database is recovered and checkpointed first so clearing the WAL cannot lose acknowledged writes.
// The embedded snapshot is validated in a staging directory before it replaces the live snapshot.
pub fn restore(backup_path string, dir string) !RestoreInfo {
	if !os.exists(backup_path) {
		return error('backup not found: ${backup_path}')
	}
	data := os.read_bytes(backup_path)!
	info := parse_backup_bytes(data, backup_path)!
	snapshot_bytes := embedded_snapshot(data)
	os.mkdir_all(dir, mode: 0o700)!
	staging := os.join_path(dir, restore_staging_dirname)
	os.mkdir_all(staging, mode: 0o700)!
	mut staged := os.open_file(os.join_path(staging, vdb.snapshot_filename), 'w', 0o600)!
	staged.write(snapshot_bytes)!
	staged.flush()
	staged.close()
	storage.load_with_info(staging) or {
		os.rmdir_all(staging) or {}
		return error(err.msg())
	}
	live := recovery.open(dir)!
	recovery.checkpoint(live.db, dir, live.wal_records)!
	wal.clear(dir)!
	tmp_path := os.join_path(dir, vdb.snapshot_tmp_filename)
	mut f := os.open_file(tmp_path, 'ws', 0o600)!
	f.write(snapshot_bytes)!
	f.flush()
	f.close()
	os.rename(tmp_path, os.join_path(dir, vdb.snapshot_filename))!
	os.rmdir_all(staging) or {}
	return RestoreInfo{
		path:                backup_path
		wal_records_applied: info.wal_records_applied
		snapshot_bytes:      snapshot_bytes.len
	}
}
