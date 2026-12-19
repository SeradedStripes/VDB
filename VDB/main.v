module main

import config
import maintenance
import networking

fn main() {
	cfg := config.load() or {
		eprintln('config error: ${err.msg()}')
		exit(1)
	}
	policy := maintenance.CheckpointPolicy{
		max_wal_records: cfg.max_wal_records
		max_wal_bytes:   cfg.max_wal_bytes
	}
	mut server := networking.new_server_with_policy(cfg.listen_addr, cfg.data_dir, cfg.password, policy) or {
		eprintln('startup error: ${err.msg()}')
		exit(1)
	}
	println('VDB listening on ${cfg.listen_addr}')
	server.serve_forever() or {
		eprintln('server error: ${err.msg()}')
		networking.close(mut server) or {}
		exit(1)
	}
	networking.close(mut server) or {
		eprintln('shutdown error: ${err.msg()}')
		exit(1)
	}
}
