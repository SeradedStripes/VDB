module main

import config
import logging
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
	mut boot_log := logging.new_logger(logging.LoggerConfig{
		component: 'main'
		min_level: .info
		fmt:       .pretty
		color:     true
		sink:      logging.new_console_sink(.pretty, true)
	})
	cfg := config.load() or {
		boot_log.error('config error', logging.str_field('error', err.msg()))
		exit(1)
	}
	policy := maintenance.CheckpointPolicy{
		max_wal_records: cfg.max_wal_records
		max_wal_bytes:   cfg.max_wal_bytes
	}
	mut server := networking.new_server_full(cfg.listen_addr, cfg.data_dir, cfg.password,
		policy, boot_log.child('net')) or {
		boot_log.error('startup error', logging.str_field('error', err.msg()))
		exit(1)
	}
	if cfg.password_hash.len > 0 {
		server.password_hash = cfg.password_hash
		server.password = ''
	}
	os.signal_opt(.int, on_signal) or {}
	os.signal_opt(.term, on_signal) or {}
	done := chan bool{cap: 1}
	go run_server(mut &server, done)
	boot_log.info('vdb ready', logging.str_field('addr', cfg.listen_addr), logging.str_field('dir', cfg.data_dir))
	for g_stop.load() == 0 {
		if done.len > 0 {
			_ = <-done
			networking.close(mut server) or {
				boot_log.error('shutdown error', logging.str_field('error', err.msg()))
				exit(1)
			}
			return
		}
		time.sleep(200 * time.millisecond)
	}
	boot_log.info('shutdown signal received')
	server.stop()
	_ = <-done
	networking.close(mut server) or {
		boot_log.error('shutdown error', logging.str_field('error', err.msg()))
		exit(1)
	}
	boot_log.info('shutdown complete')
}
