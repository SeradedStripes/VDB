module zero_downtime

import config
import logging
import net
import networking
import os
import protocol
import time

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn base_config(dir string) config.Config {
	return config_with(dir, '127.0.0.1:0', 'test-password-16', 0, 0)
}

fn config_with(dir string, listen_addr string, password string, max_wal_records int, max_wal_bytes u64) config.Config {
	return config.Config{
		data_dir:        dir
		listen_addr:     listen_addr
		password:        password
		max_wal_records: max_wal_records
		max_wal_bytes:   max_wal_bytes
	}
}

fn test_plan_detects_changes() {
	dir := fresh_dir('vdb_zd_plan')
	old_cfg := base_config(dir)
	unchanged := plan(old_cfg, old_cfg)
	assert unchanged.listen_changed == false
	assert unchanged.credential_changed == false
	assert unchanged.policy_changed == false
	assert unchanged.data_dir_changed == false
	changed := config_with('/elsewhere', '127.0.0.1:9999', 'another-password-16', 10, 0)
	reload := plan(old_cfg, changed)
	assert reload.listen_changed
	assert reload.credential_changed
	assert reload.policy_changed
	assert reload.data_dir_changed
}

fn test_apply_without_listen_change() {
	dir := fresh_dir('vdb_zd_apply_plain')
	mut server := networking.new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	old_cfg := base_config(dir)
	new_cfg := config_with(dir, '127.0.0.1:0', 'rotated-password-16', 0, 4096)
	mut logger := logging.new_logger(logging.LoggerConfig{
		component: 'zd'
		min_level: .info
		fmt:       .compact
		sink:      logging.new_null_sink()
	})
	summary := apply(mut server, old_cfg, new_cfg, mut logger) or { panic(err.msg()) }
	assert summary.listen_changed == false
	assert summary.credential_changed == true
	assert summary.policy_changed == true
	assert server.password == 'rotated-password-16'
	assert server.policy.max_wal_bytes == 4096
	networking.close(mut server) or { panic(err.msg()) }
}

fn test_apply_rejects_data_dir_change() {
	dir := fresh_dir('vdb_zd_apply_dir')
	mut server := networking.new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	old_cfg := base_config(dir)
	new_cfg := config_with('/elsewhere', '127.0.0.1:0', 'test-password-16', 0, 0)
	mut logger := logging.new_logger(logging.LoggerConfig{
		component: 'zd'
		min_level: .info
		fmt:       .compact
		sink:      logging.new_null_sink()
	})
	apply(mut server, old_cfg, new_cfg, mut logger) or {
		assert err.msg().contains('data_dir')
		networking.close(mut server) or { panic(err.msg()) }
		return
	}
	assert false
}

fn run_forever(mut server networking.Server, done chan bool) {
	server.serve_forever() or { panic(err.msg()) }
	done <- true
}

fn read_one_frame(mut conn &net.TcpConn) string {
	mut dec := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { panic(err.msg()) }
		if n == 0 {
			panic('connection closed before a complete frame arrived')
		}
		payloads := dec.feed(buf[..n]) or { panic(err.msg()) }
		if payloads.len > 0 {
			return payloads[0]
		}
	}
}

fn auth(mut conn &net.TcpConn, password string) bool {
	conn.write(protocol.encode_frame('AUTH ${password}')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut conn)) or { panic(err.msg()) }
	return resp.ok
}

fn test_apply_restarts_listener_without_dropping_connections() {
	dir := fresh_dir('vdb_zd_listen')
	mut server := networking.new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_forever(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	old_port := server.port
	mut old_client := net.dial_tcp('127.0.0.1:${old_port}') or { panic(err.msg()) }
	old_client.set_read_timeout(5 * time.second)
	assert auth(mut old_client, 'test-password-16')
	old_cfg := base_config(dir)
	new_cfg := config_with(dir, '0.0.0.0:0', 'rotated-password-16', 0, 0)
	mut logger := logging.new_logger(logging.LoggerConfig{
		component: 'zd'
		min_level: .info
		fmt:       .compact
		sink:      logging.new_null_sink()
	})
	summary := apply(mut server, old_cfg, new_cfg, mut logger) or { panic(err.msg()) }
	assert summary.listen_changed
	assert summary.old_addr == '127.0.0.1:0'
	assert summary.new_addr == '0.0.0.0:0'
	mut waited := 0
	for server.port == old_port && waited < 500 {
		time.sleep(10 * time.millisecond)
		waited++
	}
	new_port := server.port
	assert new_port != old_port
	mut new_client := net.dial_tcp('127.0.0.1:${new_port}') or { panic(err.msg()) }
	new_client.set_read_timeout(5 * time.second)
	assert auth(mut new_client, 'rotated-password-16')
	old_client.write(protocol.encode_frame('PING')) or { panic(err.msg()) }
	old_ping := protocol.decode_response(read_one_frame(mut old_client)) or { panic(err.msg()) }
	assert old_ping.ok
	new_client.write(protocol.encode_frame('PING')) or { panic(err.msg()) }
	new_ping := protocol.decode_response(read_one_frame(mut new_client)) or { panic(err.msg()) }
	assert new_ping.ok
	old_client.close() or { panic(err.msg()) }
	new_client.close() or { panic(err.msg()) }
	server.stop()
	got := <-done
	assert got == true
	networking.close(mut server) or { panic(err.msg()) }
}
