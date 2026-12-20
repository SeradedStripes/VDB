module config

import os
import security

fn clear_env() {
	os.unsetenv('VDB_DATA_DIR')
	os.unsetenv('VDB_LISTEN_ADDR')
	os.unsetenv('VDB_PASSWORD')
	os.unsetenv('VDB_MAX_WAL_RECORDS')
	os.unsetenv('VDB_MAX_WAL_BYTES')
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
		assert err.msg().contains('VDB_MAX_WAL_RECORDS')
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
		assert err.msg().contains('VDB_PASSWORD_HASH')
		return
	}
	clear_env()
	assert false
}
