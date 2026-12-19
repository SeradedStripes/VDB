module main

import config
import maintenance
import networking
import os
import sync.stdatomic
import time

__global (
	g_stop = stdatomic.new_atomic(0)
)

fn on_signal(_ os.Signal) {
	g_stop.store(1)
}

fn run_server(mut server networking.Server, done chan bool) {
	server.serve_forever() or {
		eprintln('server error: ${err.msg()}')
	}
	done <- true
}

fn main() {
	cfg := config.load() or {
		eprintln('config error: ${err.msg()}')
		exit(1)
	}
	policy := maintenance.CheckpointPolicy{
		max_wal_records: cfg.max_wal_records
		max_wal_bytes:   cfg.max_wal_bytes
	}
	mut server := networking.new_server_with_policy(cfg.listen_addr, cfg.data_dir, cfg.password,
		policy) or {
		eprintln('startup error: ${err.msg()}')
		exit(1)
	}
	os.signal_opt(.int, on_signal) or {}
	os.signal_opt(.term, on_signal) or {}
	done := chan bool{cap: 1}
	go run_server(mut &server, done)
	println('VDB listening on ${cfg.listen_addr}')
	for g_stop.load() == 0 {
		if done.len > 0 {
			_ = <-done
			networking.close(mut server) or {
				eprintln('shutdown error: ${err.msg()}')
				exit(1)
			}
			return
		}
		time.sleep(200 * time.millisecond)
	}
	server.stop()
	_ = <-done
	networking.close(mut server) or {
		eprintln('shutdown error: ${err.msg()}')
		exit(1)
	}
}
