module config

import os
import security
import vdb

fn is_decimal(text string) bool {
	if text.len == 0 {
		return false
	}
	for b in text.bytes() {
		if b < `0` || b > `9` {
			return false
		}
	}
	return true
}

// Runtime settings for the VDB server process.
pub struct Config {
pub:
	data_dir        string = vdb.default_data_dir
	listen_addr     string = vdb.default_listen_addr
	password        string
	password_hash   string
	max_wal_records int
	max_wal_bytes   u64
}

// Loads runtime settings from environment variables.
// VDB_DATA_DIR sets the database directory.
// VDB_LISTEN_ADDR sets the TCP listen address.
// VDB_PASSWORD sets the required connection password.
// VDB_MAX_WAL_RECORDS and VDB_MAX_WAL_BYTES configure compaction thresholds.
pub fn load() !Config {
	mut cfg := Config{}
	data_dir := os.getenv('VDB_DATA_DIR')
	if data_dir.len > 0 {
		cfg = Config{
			...cfg
			data_dir: data_dir
		}
	}
	listen_addr := os.getenv('VDB_LISTEN_ADDR')
	if listen_addr.len > 0 {
		cfg = Config{
			...cfg
			listen_addr: listen_addr
		}
	}
	max_records_text := os.getenv('VDB_MAX_WAL_RECORDS')
	if max_records_text.len > 0 {
		if !is_decimal(max_records_text) {
			return error('VDB_MAX_WAL_RECORDS must be a non-negative integer')
		}
		max_records := max_records_text.int()
		cfg = Config{
			...cfg
			max_wal_records: max_records
		}
	}
	max_bytes_text := os.getenv('VDB_MAX_WAL_BYTES')
	if max_bytes_text.len > 0 {
		if !is_decimal(max_bytes_text) {
			return error('VDB_MAX_WAL_BYTES must be a non-negative integer')
		}
		max_bytes := max_bytes_text.u64()
		cfg = Config{
			...cfg
			max_wal_bytes: max_bytes
		}
	}
	if cfg.data_dir.len == 0 {
		return error('VDB_DATA_DIR must not be empty')
	}
	password := os.getenv('VDB_PASSWORD')
	password_hash := os.getenv('VDB_PASSWORD_HASH')
	if password.len > 0 && password_hash.len > 0 {
		return error('set either VDB_PASSWORD or VDB_PASSWORD_HASH, not both')
	}
	if password.len > 0 {
		cfg = Config{
			...cfg
			password: password
		}
	}
	if password_hash.len > 0 {
		if !security.is_valid_password_hash(password_hash) {
			return error('VDB_PASSWORD_HASH must be a pbkdf2-sha256 hash')
		}
		cfg = Config{
			...cfg
			password_hash: password_hash
		}
	}
	if cfg.listen_addr.len == 0 {
		return error('VDB_LISTEN_ADDR must not be empty')
	}
	if cfg.password.len == 0 && cfg.password_hash.len == 0 {
		return error('VDB_PASSWORD or VDB_PASSWORD_HASH is required')
	}
	if cfg.password.len > 0 && (cfg.password.len < vdb.password_min_len || cfg.password.len > vdb.password_max_len) {
		return error('VDB_PASSWORD must be ${vdb.password_min_len} to ${vdb.password_max_len} characters')
	}
	return cfg
}
