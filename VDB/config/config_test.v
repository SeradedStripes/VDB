module config

import os

fn test_load_defaults() {
	os.unsetenv('VDB_DATA_DIR')
	os.unsetenv('VDB_LISTEN_ADDR')
	os.unsetenv('VDB_MAX_WAL_RECORDS')
	os.unsetenv('VDB_MAX_WAL_BYTES')
	cfg := load() or { panic(err.msg()) }
	assert cfg.data_dir == './vdb_data'
	assert cfg.listen_addr == '127.0.0.1:7680'
	assert cfg.max_wal_records == 0
	assert cfg.max_wal_bytes == 0
}

fn test_load_from_env() {
	os.setenv('VDB_DATA_DIR', '/tmp/vdb', true)
	os.setenv('VDB_LISTEN_ADDR', '0.0.0.0:9000', true)
	os.setenv('VDB_MAX_WAL_RECORDS', '100', true)
	os.setenv('VDB_MAX_WAL_BYTES', '4096', true)
	cfg := load() or { panic(err.msg()) }
	assert cfg.data_dir == '/tmp/vdb'
	assert cfg.listen_addr == '0.0.0.0:9000'
	assert cfg.max_wal_records == 100
	assert cfg.max_wal_bytes == 4096
	os.unsetenv('VDB_DATA_DIR')
	os.unsetenv('VDB_LISTEN_ADDR')
	os.unsetenv('VDB_MAX_WAL_RECORDS')
	os.unsetenv('VDB_MAX_WAL_BYTES')
}

fn test_load_rejects_bad_number() {
	os.setenv('VDB_MAX_WAL_RECORDS', 'abc', true)
	load() or {
		os.unsetenv('VDB_MAX_WAL_RECORDS')
		assert err.msg().contains('VDB_MAX_WAL_RECORDS')
		return
	}
	os.unsetenv('VDB_MAX_WAL_RECORDS')
	assert false
}
