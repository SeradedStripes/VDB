module main

import concurrency
import config
import events
import lifecycle
import logging
import maintenance
import networking
import os
import replication
import sync.stdatomic
import time
import zero_downtime

__global (
	g_stop   = stdatomic.new_atomic(0)
	g_reload = stdatomic.new_atomic(0)
)

fn on_signal(_ os.Signal) {
	g_stop.store(1)
}

fn on_reload(_ os.Signal) {
	g_reload.store(1)
}

fn apply_reload(mut server networking.Server, mut cfg config.Config, mut logger logging.Logger) {
	reloaded := config.load() or {
		logger.error('reload failed', logging.str_field('error', err.msg()))
		return
	}
	zero_downtime.apply(mut server, cfg, reloaded, mut logger) or {
		logger.error('reload apply failed', logging.str_field('error', err.msg()))
		return
	}
	cfg = reloaded
}

// The healthcheck flag runs one probe and exits instead of starting the server.
pub const healthcheck_flag = '--healthcheck'

fn health_addr(listen_addr string) string {
	if listen_addr.starts_with('0.0.0.0:') {
		return '127.0.0.1:' + listen_addr[8..]
	}
	if listen_addr.starts_with(':') {
		return '127.0.0.1' + listen_addr
	}
	return listen_addr
}

fn run_healthcheck() int {
	cfg := config.load() or {
		eprintln('healthcheck config error: ${err.msg()}')
		return 1
	}
	networking.healthcheck(health_addr(cfg.listen_addr), cfg.password) or {
		eprintln('healthcheck failed: ${err.msg()}')
		return 1
	}
	return 0
}

// Opens a session in multi-writer mode when configured, otherwise single-writer.
fn open_session(cfg config.Config) !lifecycle.Session {
	if cfg.multi_writer {
		return lifecycle.open_shared(cfg.data_dir)
	}
	mut registry := concurrency.new_registry()
	return lifecycle.open_with_lock_timeout(cfg.data_dir, mut registry, cfg.lock_timeout_ms)
}

fn run_server(mut server networking.Server, done chan bool) {
	server.serve_forever() or {
		eprintln('server error: ${err.msg()}')
	}
	done <- true
}

fn main() {
	if os.args.len > 1 && os.args[1] == healthcheck_flag {
		exit(run_healthcheck())
	}
	mut boot_log := logging.new_logger(logging.LoggerConfig{
		component: 'main'
		min_level: .info
		fmt:       .pretty
		color:     true
		sink:      logging.new_console_sink(.pretty, true)
	})
	mut cfg := config.load() or {
		boot_log.error('config error', logging.str_field('error', err.msg()))
		exit(1)
	}
	policy := maintenance.CheckpointPolicy{
		max_wal_records: cfg.max_wal_records
		max_wal_bytes:   cfg.max_wal_bytes
	}
	session := open_session(cfg) or {
		boot_log.error('startup error', logging.str_field('error', err.msg()))
		exit(1)
	}
	mut net_log := boot_log.child('net')
	mut server := networking.new_server_from_session(cfg.listen_addr, session, policy, net_log) or {
		boot_log.error('startup error', logging.str_field('error', err.msg()))
		exit(1)
	}
	server.events.subscribe(events.Subscriber(events.new_log_subscriber(boot_log.child('events'))))
	server.password = cfg.password
	if cfg.password_hash.len > 0 {
		server.password_hash = cfg.password_hash
		server.password = ''
	}
	mut follower := replication.Follower{
		leader_addr: cfg.replica_upstream
		password:    cfg.password
		stop_flag:   stdatomic.new_atomic(0)
	}
	repl_done := chan bool{cap: 1}
	if cfg.replica_upstream.len > 0 {
		server.session.read_only = true
		go replication.run(mut &server, mut &follower, repl_done)
		boot_log.info('replica mode', logging.str_field('upstream', cfg.replica_upstream))
	}
	os.signal_opt(.int, on_signal) or {}
	os.signal_opt(.term, on_signal) or {}
	os.signal_opt(.hup, on_reload) or {}
	done := chan bool{cap: 1}
	go run_server(mut &server, done)
	boot_log.info('vdb ready', logging.str_field('addr', cfg.listen_addr), logging.str_field('dir', cfg.data_dir))
	for g_stop.load() == 0 {
		if cfg.multi_writer {
			if lifecycle.try_solo_compact(mut server.session) {
				boot_log.info('solo wal compaction complete')
			}
		}
		if g_reload.load() == 1 {
			g_reload.store(0)
			mut reload_log := boot_log.child('reload')
			apply_reload(mut server, mut cfg, mut reload_log)
		}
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
	if server.wait_drained(cfg.drain_timeout_ms) {
		boot_log.info('connections drained')
	} else {
		boot_log.warn('drain timeout', logging.int_field('active', server.active_count()))
	}
	_ = <-done
	if cfg.replica_upstream.len > 0 {
		follower.stop_flag.store(1)
		mut waited := 0
		for repl_done.len == 0 && waited < 110 {
			time.sleep(100 * time.millisecond)
			waited++
		}
	}
	networking.close(mut server) or {
		boot_log.error('shutdown error', logging.str_field('error', err.msg()))
		exit(1)
	}
	boot_log.info('shutdown complete')
}
