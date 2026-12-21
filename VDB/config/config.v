module config

import os
import security
import vdb

// The environment variable naming an optional config file.
pub const config_file_env = 'VDB_CONFIG'

// Runtime settings for the VDB server process.
pub struct Config {
pub:
	data_dir         string = vdb.default_data_dir
	listen_addr      string = vdb.default_listen_addr
	password         string
	password_hash    string
	max_wal_records  int
	max_wal_bytes    u64
	lock_timeout_ms  int
	drain_timeout_ms int = vdb.default_drain_timeout_ms
	multi_writer     bool
	replica_upstream string
}

// Raw unvalidated settings gathered from env and file sources.
// Empty text means the setting was not provided by a source.
struct RawSettings {
mut:
	data_dir         string
	listen_addr      string
	password         string
	password_hash    string
	max_wal_records  string
	max_wal_bytes    string
	lock_timeout_ms  string
	drain_timeout_ms string
	multi_writer     string
	replica_upstream string
}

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

fn raw_from_env() RawSettings {
	return RawSettings{
		data_dir:         os.getenv('VDB_DATA_DIR')
		listen_addr:      os.getenv('VDB_LISTEN_ADDR')
		password:         os.getenv('VDB_PASSWORD')
		password_hash:    os.getenv('VDB_PASSWORD_HASH')
		max_wal_records:  os.getenv('VDB_MAX_WAL_RECORDS')
		max_wal_bytes:    os.getenv('VDB_MAX_WAL_BYTES')
		lock_timeout_ms:  os.getenv('VDB_LOCK_TIMEOUT_MS')
		drain_timeout_ms: os.getenv('VDB_DRAIN_TIMEOUT_MS')
		multi_writer:     os.getenv('VDB_MULTI_WRITER')
		replica_upstream: os.getenv('VDB_REPLICA_UPSTREAM')
	}
}

// Parses key = value config file text.
// Blank lines and lines starting with # are ignored.
// Unknown keys are rejected.
pub fn parse_config_text(text string) !RawSettings {
	mut raw := RawSettings{}
	lines := text.split('\n')
	for idx, line in lines {
		line_no := idx + 1
		trimmed := line.trim_space()
		if trimmed.len == 0 || trimmed.starts_with('#') {
			continue
		}
		if !trimmed.contains('=') {
			return error('line ${line_no}: expected key = value')
		}
		eq := trimmed.index('=') or { 0 }
		key := trimmed[..eq].trim_space()
		value := trimmed[eq + 1..].trim_space()
		if key.len == 0 || value.len == 0 {
			return error('line ${line_no}: empty key or value')
		}
		match key {
			'data_dir' { raw.data_dir = value }
			'listen_addr' { raw.listen_addr = value }
			'password' { raw.password = value }
			'password_hash' { raw.password_hash = value }
			'max_wal_records' { raw.max_wal_records = value }
			'max_wal_bytes' { raw.max_wal_bytes = value }
			'lock_timeout_ms' { raw.lock_timeout_ms = value }
			'drain_timeout_ms' { raw.drain_timeout_ms = value }
			'multi_writer' { raw.multi_writer = value }
			'replica_upstream' { raw.replica_upstream = value }
			else { return error('line ${line_no}: unknown config key ${key}') }
		}
	}
	return raw
}

// Returns a settings set where every non-empty field of `over` replaces `base`.
fn merge_settings(base RawSettings, over RawSettings) RawSettings {
	mut merged := base
	if over.data_dir.len > 0 {
		merged.data_dir = over.data_dir
	}
	if over.listen_addr.len > 0 {
		merged.listen_addr = over.listen_addr
	}
	if over.password.len > 0 {
		merged.password = over.password
	}
	if over.password_hash.len > 0 {
		merged.password_hash = over.password_hash
	}
	if over.max_wal_records.len > 0 {
		merged.max_wal_records = over.max_wal_records
	}
	if over.max_wal_bytes.len > 0 {
		merged.max_wal_bytes = over.max_wal_bytes
	}
	if over.lock_timeout_ms.len > 0 {
		merged.lock_timeout_ms = over.lock_timeout_ms
	}
	if over.drain_timeout_ms.len > 0 {
		merged.drain_timeout_ms = over.drain_timeout_ms
	}
	if over.multi_writer.len > 0 {
		merged.multi_writer = over.multi_writer
	}
	if over.replica_upstream.len > 0 {
		merged.replica_upstream = over.replica_upstream
	}
	return merged
}

fn finalize(raw RawSettings) !Config {
	mut cfg := Config{}
	if raw.data_dir.len > 0 {
		cfg = Config{
			...cfg
			data_dir: raw.data_dir
		}
	}
	if raw.listen_addr.len > 0 {
		cfg = Config{
			...cfg
			listen_addr: raw.listen_addr
		}
	}
	if raw.max_wal_records.len > 0 {
		if !is_decimal(raw.max_wal_records) {
			return error('max_wal_records must be a non-negative integer')
		}
		cfg = Config{
			...cfg
			max_wal_records: raw.max_wal_records.int()
		}
	}
	if raw.max_wal_bytes.len > 0 {
		if !is_decimal(raw.max_wal_bytes) {
			return error('max_wal_bytes must be a non-negative integer')
		}
		cfg = Config{
			...cfg
			max_wal_bytes: raw.max_wal_bytes.u64()
		}
	}
	if raw.lock_timeout_ms.len > 0 {
		if !is_decimal(raw.lock_timeout_ms) {
			return error('lock_timeout_ms must be a non-negative integer')
		}
		cfg = Config{
			...cfg
			lock_timeout_ms: raw.lock_timeout_ms.int()
		}
	}
	if raw.drain_timeout_ms.len > 0 {
		if !is_decimal(raw.drain_timeout_ms) {
			return error('drain_timeout_ms must be a non-negative integer')
		}
		cfg = Config{
			...cfg
			drain_timeout_ms: raw.drain_timeout_ms.int()
		}
	}
	if raw.multi_writer.len > 0 {
		lowered := raw.multi_writer.to_lower()
		if lowered == 'true' || lowered == '1' {
			cfg = Config{
				...cfg
				multi_writer: true
			}
		} else if lowered != 'false' && lowered != '0' {
			return error('multi_writer must be true or false')
		}
	}
	if cfg.data_dir.len == 0 {
		return error('data_dir must not be empty')
	}
	if raw.password.len > 0 && raw.password_hash.len > 0 {
		return error('set either password or password_hash, not both')
	}
	if raw.password.len > 0 {
		cfg = Config{
			...cfg
			password: raw.password
		}
	}
	if raw.password_hash.len > 0 {
		if !security.is_valid_password_hash(raw.password_hash) {
			return error('password_hash must be a pbkdf2-sha256 hash')
		}
		cfg = Config{
			...cfg
			password_hash: raw.password_hash
		}
	}
	if cfg.listen_addr.len == 0 {
		return error('listen_addr must not be empty')
	}
	if cfg.password.len == 0 && cfg.password_hash.len == 0 {
		return error('VDB_PASSWORD or VDB_PASSWORD_HASH is required')
	}
	if cfg.password.len > 0 && (cfg.password.len < vdb.password_min_len || cfg.password.len > vdb.password_max_len) {
		return error('VDB_PASSWORD must be ${vdb.password_min_len} to ${vdb.password_max_len} characters')
	}
	if raw.replica_upstream.len > 0 {
		if !raw.replica_upstream.contains(':') {
			return error('replica_upstream must be host:port')
		}
		if cfg.password.len == 0 {
			return error('replica_upstream requires VDB_PASSWORD for leader authentication')
		}
		cfg = Config{
			...cfg
			replica_upstream: raw.replica_upstream
		}
	}
	return cfg
}

// Loads runtime settings from environment variables and an optional config file.
// VDB_DATA_DIR sets the database directory.
// VDB_LISTEN_ADDR sets the TCP listen address.
// VDB_PASSWORD or VDB_PASSWORD_HASH sets the required connection credential.
// VDB_MAX_WAL_RECORDS and VDB_MAX_WAL_BYTES configure compaction thresholds.
// VDB_CONFIG names a key = value file whose entries override the environment.
pub fn load() !Config {
	mut raw := raw_from_env()
	config_path := os.getenv(config_file_env)
	if config_path.len > 0 {
		text := os.read_file(config_path) or {
			return error('cannot read config file ${config_path}: ${err.msg()}')
		}
		file_raw := parse_config_text(text)!
		raw = merge_settings(raw, file_raw)
	}
	return finalize(raw)
}
