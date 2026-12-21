module config

import os
import security

fn clear_env() {
	os.unsetenv('VDB_DATA_DIR')
	os.unsetenv('VDB_LISTEN_ADDR')
	os.unsetenv('VDB_PASSWORD')
	os.unsetenv('VDB_PASSWORD_HASH')
	os.unsetenv('VDB_MAX_WAL_RECORDS')
	os.unsetenv('VDB_MAX_WAL_BYTES')
	os.unsetenv('VDB_CONFIG')
	os.unsetenv('VDB_LOCK_TIMEOUT_MS')
	os.unsetenv('VDB_DRAIN_TIMEOUT_MS')
	os.unsetenv('VDB_MULTI_WRITER')
}

fn test_load_defaults() {
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.data_dir == './vdb_data'
	assert cfg.listen_addr == '127.0.0.1:7680'
	assert cfg.password == '1234567890123456'
	assert cfg.max_wal_records == 0
	assert cfg.max_wal_bytes == 0
	clear_env()
}

fn test_load_from_env() {
	clear_env()
	os.setenv('VDB_DATA_DIR', '/tmp/vdb', true)
	os.setenv('VDB_LISTEN_ADDR', '0.0.0.0:9000', true)
	os.setenv('VDB_PASSWORD', 'abcdefghijklmnop', true)
	os.setenv('VDB_MAX_WAL_RECORDS', '100', true)
	os.setenv('VDB_MAX_WAL_BYTES', '4096', true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.data_dir == '/tmp/vdb'
	assert cfg.listen_addr == '0.0.0.0:9000'
	assert cfg.password == 'abcdefghijklmnop'
	assert cfg.max_wal_records == 100
	assert cfg.max_wal_bytes == 4096
	clear_env()
}

fn test_load_rejects_bad_number() {
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	os.setenv('VDB_MAX_WAL_RECORDS', 'abc', true)
	load() or {
		clear_env()
		assert err.msg().contains('max_wal_records')
		return
	}
	clear_env()
	assert false
}

fn test_load_requires_password() {
	clear_env()
	load() or {
		assert err.msg().contains('VDB_PASSWORD')
		return
	}
	assert false
}

fn test_load_rejects_short_password() {
	clear_env()
	os.setenv('VDB_PASSWORD', 'short', true)
	load() or {
		clear_env()
		assert err.msg().contains('16 to 64')
		return
	}
	clear_env()
	assert false
}

fn test_load_rejects_long_password() {
	clear_env()
	os.setenv('VDB_PASSWORD', 'a'.repeat(65), true)
	load() or {
		clear_env()
		assert err.msg().contains('16 to 64')
		return
	}
	clear_env()
	assert false
}

fn test_load_accepts_password_hash() {
	clear_env()
	hashed := security.hash_password('a-long-enough-secret', 1000) or { panic(err.msg()) }
	os.setenv('VDB_PASSWORD_HASH', hashed, true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.password_hash == hashed
	assert cfg.password == ''
	clear_env()
}

fn test_load_rejects_both_password_sources() {
	clear_env()
	hashed := security.hash_password('a-long-enough-secret', 1000) or { panic(err.msg()) }
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	os.setenv('VDB_PASSWORD_HASH', hashed, true)
	load() or {
		clear_env()
		assert err.msg().contains('not both')
		return
	}
	clear_env()
	assert false
}

fn test_load_rejects_invalid_password_hash() {
	clear_env()
	os.setenv('VDB_PASSWORD_HASH', 'not-a-hash', true)
	load() or {
		clear_env()
		assert err.msg().contains('password_hash')
		return
	}
	clear_env()
	assert false
}

fn test_parse_config_text() {
	raw := parse_config_text('# comment\nlisten_addr = 0.0.0.0:9000\n\nmax_wal_records = 25\n') or {
		panic(err.msg())
	}
	assert raw.listen_addr == '0.0.0.0:9000'
	assert raw.max_wal_records == '25'
	assert raw.data_dir == ''
}

fn test_parse_config_text_rejects_bad_input() {
	parse_config_text('unknown_key = 1\n') or {
		assert err.msg().contains('unknown config key')
	}
	parse_config_text('no equals sign\n') or {
		assert err.msg().contains('key = value')
	}
	parse_config_text('listen_addr =\n') or {
		assert err.msg().contains('empty key or value')
	}
}

fn test_load_file_overrides_env() {
	dir := os.join_path(os.temp_dir(), 'vdb_config_file_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, mode: 0o700) or { panic(err.msg()) }
	path := os.join_path(dir, 'vdb.conf')
	os.write_file(path, 'listen_addr = 127.0.0.1:7777\nmax_wal_bytes = 2048\n') or {
		panic(err.msg())
	}
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	os.setenv('VDB_LISTEN_ADDR', '127.0.0.1:1111', true)
	os.setenv('VDB_CONFIG', path, true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.listen_addr == '127.0.0.1:7777'
	assert cfg.max_wal_bytes == 2048
	assert cfg.password == '1234567890123456'
	os.unsetenv('VDB_CONFIG')
	clear_env()
}

fn test_load_missing_config_file_rejected() {
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	os.setenv('VDB_CONFIG', '/nonexistent/vdb.conf', true)
	load() or {
		os.unsetenv('VDB_CONFIG')
		clear_env()
		assert err.msg().contains('cannot read config file')
		return
	}
	os.unsetenv('VDB_CONFIG')
	clear_env()
	assert false
}

fn test_load_reads_lock_timeout() {
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	os.setenv('VDB_LOCK_TIMEOUT_MS', '2500', true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.lock_timeout_ms == 2500
	os.setenv('VDB_LOCK_TIMEOUT_MS', 'nope', true)
	load() or {
		clear_env()
		assert err.msg().contains('lock_timeout_ms')
		return
	}
	clear_env()
	assert false
}

fn test_load_drain_timeout() {
	clear_env()
	os.setenv('VDB_PASSWORD', '1234567890123456', true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.drain_timeout_ms == 30000
	os.setenv('VDB_DRAIN_TIMEOUT_MS', '0', true)
	cfg2 := load() or { panic(err.msg()) }
	assert cfg2.drain_timeout_ms == 0
	os.setenv('VDB_DRAIN_TIMEOUT_MS', 'bad', true)
	load() or {
		clear_env()
		assert err.msg().contains('drain_timeout_ms')
		return
	}
	clear_env()
	assert false
}
