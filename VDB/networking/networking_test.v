module networking

import lifecycle
import net
import os
import protocol
import security
import time

fn fresh_dir(name string) string {
	dir := os.join_path(os.temp_dir(), name)
	os.rmdir_all(dir) or {}
	return dir
}

fn prog(lines []string) string {
	return lines.join('\n')
}

fn create_and_insert() string {
	return prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	])
}

fn test_handle_request_roundtrip() {
	dir := fresh_dir('vdb_networking_handle')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	resp := protocol.decode_response(s.handle_request(create_and_insert())) or { panic(err.msg()) }
	assert resp.ok
	assert resp.queries.len == 0
	resp2 := protocol.decode_response(s.handle_request('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	assert resp2.ok
	assert resp2.queries.len == 1
	assert resp2.queries[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_handle_request_errors() {
	dir := fresh_dir('vdb_networking_errors')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	resp := protocol.decode_response(s.handle_request('DATA.FROB users/')) or { panic(err.msg()) }
	assert resp.ok == false
	assert resp.error_message.contains('unknown DATA opcode')
	resp2 := protocol.decode_response(s.handle_request('DATA.QUERY ALL FROM ghosts/')) or { panic(err.msg()) }
	assert resp2.ok == false
	assert resp2.error_message.contains('unknown table')
	close(mut s) or { panic(err.msg()) }
}

fn run_server(mut s &Server, done chan bool) {
	s.serve(1) or { panic(err.msg()) }
	done <- true
}

fn auth_frame(password string) []u8 {
	return protocol.encode_frame('AUTH ${password}')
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

fn test_socket_roundtrip() {
	dir := fresh_dir('vdb_networking_socket')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	auth_resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert auth_resp.ok
	client.write(protocol.encode_frame(create_and_insert())) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok
	client.write(protocol.encode_frame('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	resp2 := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp2.ok
	assert resp2.queries.len == 1
	assert resp2.queries[0].rows[0][0].string_value == 'Ada'
	client.write(protocol.encode_frame('DATA.FROB users/')) or { panic(err.msg()) }
	resp3 := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp3.ok == false
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
	mut session := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut session, 'DATA.QUERY name FROM users/') or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	lifecycle.close(mut session) or { panic(err.msg()) }
}

fn run_server_n(mut s &Server, max_connections int, done chan bool) {
	s.serve(max_connections) or { panic(err.msg()) }
	done <- true
}

fn test_socket_parallel_connections() {
	dir := fresh_dir('vdb_networking_parallel')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_n(mut &server, 2, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client1 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	mut client2 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client1.set_read_timeout(5 * time.second)
	client2.set_read_timeout(5 * time.second)
	client1.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	auth1 := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert auth1.ok
	client2.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	auth2 := protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }
	assert auth2.ok
	client1.write(protocol.encode_frame(create_and_insert())) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert resp.ok
	client2.write(protocol.encode_frame('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	resp2 := protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }
	assert resp2.ok
	assert resp2.queries[0].rows.len == 1
	client2.write(protocol.encode_frame(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))) or { panic(err.msg()) }
	resp3 := protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }
	assert resp3.ok
	client1.write(protocol.encode_frame('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	resp4 := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert resp4.ok
	assert resp4.queries[0].rows.len == 2
	client1.close() or { panic(err.msg()) }
	client2.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_requires_auth() {
	dir := fresh_dir('vdb_networking_auth_required')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(protocol.encode_frame('DATA.QUERY ALL FROM users/')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok == false
	assert resp.error_message.contains('authentication required')
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_rejects_wrong_password() {
	dir := fresh_dir('vdb_networking_auth_wrong')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('wrong-password-16')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok == false
	assert resp.error_message.contains('authentication failed')
	assert server.metrics.counter('auth_failures_total') == 1
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_rejects_double_auth() {
	dir := fresh_dir('vdb_networking_auth_double')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	resp2 := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp2.ok == false
	assert resp2.error_message.contains('already authenticated')
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_new_server_rejects_short_password() {
	dir := fresh_dir('vdb_networking_short_pw')
	new_server('127.0.0.1:0', dir, 'short') or {
		assert err.msg().contains('16 to 64')
		return
	}
	assert false
}

fn run_server_forever(mut s &Server, done chan bool) {
	s.serve_forever() or { panic(err.msg()) }
	done <- true
}

fn test_stop_unblocks_serve_forever() {
	dir := fresh_dir('vdb_networking_stop')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_forever(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	auth_resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert auth_resp.ok
	client.write(protocol.encode_frame(create_and_insert())) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok
	client.close() or { panic(err.msg()) }
	server.stop()
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
	mut session := lifecycle.open(dir) or { panic(err.msg()) }
	out := lifecycle.execute_text(mut session, 'DATA.QUERY name FROM users/') or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	lifecycle.close(mut session) or { panic(err.msg()) }
}

fn test_socket_ping_requires_auth() {
	dir := fresh_dir('vdb_networking_ping')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(protocol.encode_frame('PING')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok == false
	assert resp.error_message.contains('authentication required')
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	auth_resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert auth_resp.ok
	client.write(protocol.encode_frame('PING')) or { panic(err.msg()) }
	ping_resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert ping_resp.ok
	assert ping_resp.queries.len == 0
	assert server.metrics.counter('auth_required_total') == 1
	assert server.metrics.counter('auth_success_total') == 1
	assert server.metrics.counter('requests_total') == 1
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_metrics_recorded_for_requests() {
	dir := fresh_dir('vdb_networking_metrics')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	_ = s.handle_request(create_and_insert())
	_ = s.handle_request('DATA.QUERY name FROM users/')
	_ = s.handle_request('DATA.FROB users/')
	assert s.metrics.counter('requests_total') == 3
	assert s.metrics.counter('request_errors_total') == 1
	snap := s.metrics_snapshot()
	assert snap.histograms.len == 1
	assert snap.histograms[0].name == 'request_duration_us'
	assert snap.histograms[0].count == 3
	assert snap.heatmaps.len == 1
	assert snap.heatmaps[0].name == 'ops_by_latency'
	assert snap.heatmaps[0].total == 3
	assert s.diagnostics_text().contains('requests_total=3')
	close(mut s) or { panic(err.msg()) }
}

fn test_metrics_index_vs_scan() {
	dir := fresh_dir('vdb_networking_index_metrics')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	_ = s.handle_request(create_and_insert())
	_ = s.handle_request('INDEX.CREATE users_id ON users (id)/')
	_ = s.handle_request('DATA.QUERY name FROM users WHERE id /i64/ == 1/')
	_ = s.handle_request('DATA.QUERY name FROM users WHERE id /i64/ > 0/')
	assert s.metrics.counter('index_lookups_total') == 1
	assert s.metrics.counter('scans_total') == 1
	close(mut s) or { panic(err.msg()) }
}

fn test_metrics_btree_range_counts_as_lookup() {
	dir := fresh_dir('vdb_networking_btree_metrics')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	_ = s.handle_request(create_and_insert())
	_ = s.handle_request('INDEX.CREATE users_id_btree ON users (id) BTREE/')
	_ = s.handle_request('DATA.QUERY name FROM users WHERE id /i64/ >= 1/')
	assert s.metrics.counter('index_lookups_total') == 1
	assert s.metrics.counter('scans_total') == 0
	close(mut s) or { panic(err.msg()) }
}

fn test_socket_connection_transaction_isolation() {
	dir := fresh_dir('vdb_networking_conn_tx')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_n(mut &server, 2, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client1 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	mut client2 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client1.set_read_timeout(5 * time.second)
	client2.set_read_timeout(5 * time.second)
	client1.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client2.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame(prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame('TX.BEGIN')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client2.write(protocol.encode_frame('DATA.QUERY ALL FROM users/')) or { panic(err.msg()) }
	before_commit := protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }
	assert before_commit.ok
	assert before_commit.queries[0].rows.len == 0
	client1.write(protocol.encode_frame('TX.COMMIT')) or { panic(err.msg()) }
	commit_resp := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert commit_resp.ok
	client2.write(protocol.encode_frame('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	after_commit := protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }
	assert after_commit.ok
	assert after_commit.queries[0].rows.len == 1
	assert after_commit.queries[0].rows[0][0].string_value == 'Ada'
	client1.close() or { panic(err.msg()) }
	client2.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	assert server.metrics.counter('tx_begins_total') == 1
	assert server.metrics.counter('tx_commits_total') == 1
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_connection_transaction_rollback_and_errors() {
	dir := fresh_dir('vdb_networking_conn_tx_rollback')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }).ok
	client.write(protocol.encode_frame('TX.COMMIT')) or { panic(err.msg()) }
	no_txn := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert no_txn.ok == false
	assert no_txn.error_message.contains('no active transaction')
	client.write(protocol.encode_frame(prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }).ok
	client.write(protocol.encode_frame('TX.BEGIN')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }).ok
	client.write(protocol.encode_frame('TX.BEGIN')) or { panic(err.msg()) }
	double_begin := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert double_begin.ok == false
	assert double_begin.error_message.contains('already active')
	client.write(protocol.encode_frame(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }).ok
	client.write(protocol.encode_frame('TX.ROLLBACK')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }).ok
	client.write(protocol.encode_frame('DATA.QUERY ALL FROM users/')) or { panic(err.msg()) }
	after := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert after.ok
	assert after.queries[0].rows.len == 0
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	assert server.metrics.counter('tx_rollbacks_total') == 1
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_connection_transaction_conflict() {
	dir := fresh_dir('vdb_networking_conn_tx_conflict')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_n(mut &server, 2, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client1 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	mut client2 := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client1.set_read_timeout(5 * time.second)
	client2.set_read_timeout(5 * time.second)
	client1.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client2.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame(prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame('TX.BEGIN')) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }).ok
	client2.write(protocol.encode_frame(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))) or { panic(err.msg()) }
	assert (protocol.decode_response(read_one_frame(mut client2)) or { panic(err.msg()) }).ok
	client1.write(protocol.encode_frame('TX.COMMIT')) or { panic(err.msg()) }
	commit_resp := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert commit_resp.ok == false
	assert commit_resp.error_message.contains('transaction conflict')
	client1.write(protocol.encode_frame('DATA.QUERY name FROM users/')) or { panic(err.msg()) }
	after := protocol.decode_response(read_one_frame(mut client1)) or { panic(err.msg()) }
	assert after.ok
	assert after.queries[0].rows.len == 1
	assert after.queries[0].rows[0][0].string_value == 'Bo'
	client1.close() or { panic(err.msg()) }
	client2.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	assert server.metrics.counter('tx_conflicts_total') == 1
	close(mut server) or { panic(err.msg()) }
}

fn seed_many_users() string {
	mut lines := [
		'TABLE.CREATE big/',
		'\tid /i64//',
		'\tflag /bool//',
		'TABLE/',
	]
	for i := 1; i <= 100; i++ {
		flag_word := if i <= 90 { 'true' } else { 'false' }
		lines << [
			'DATA.INSERT INTO big/',
			'\tid /i64/ = ${i}/',
			'\tflag /bool/ = ${flag_word}/',
			'DATA/',
		]
	}
	return lines.join('\n')
}

fn test_metrics_index_skipped_counter() {
	dir := fresh_dir('vdb_networking_stats_metrics')
	mut s := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	_ = s.handle_request(seed_many_users())
	_ = s.handle_request('INDEX.CREATE big_flag ON big (flag)/')
	resp := protocol.decode_response(s.handle_request('DATA.QUERY ALL FROM big WHERE flag /bool/ == true/')) or {
		panic(err.msg())
	}
	assert resp.ok
	assert resp.queries[0].rows.len == 90
	assert s.metrics.counter('index_skipped_total') == 1
	assert s.metrics.counter('scans_total') == 1
	assert s.metrics.counter('index_lookups_total') == 0
	close(mut s) or { panic(err.msg()) }
}

fn test_socket_hello_handshake() {
	dir := fresh_dir('vdb_networking_hello')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(protocol.encode_frame('HELLO 1')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok
	assert resp.queries[0].columns[0] == 'protocol_version'
	assert resp.queries[0].rows[0][0].int_value == 1
	client.write(protocol.encode_frame('HELLO 99')) or { panic(err.msg()) }
	resp2 := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp2.ok == false
	assert resp2.error_message.contains('unsupported protocol version')
	assert server.metrics.counter('hello_total') == 1
	assert server.metrics.counter('protocol_mismatch_total') == 1
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_socket_hashed_auth() {
	dir := fresh_dir('vdb_networking_hashed_auth')
	hashed := security.hash_password('hashed-secret-password', 1000) or { panic(err.msg()) }
	mut server := new_server_hashed('127.0.0.1:0', dir, hashed) or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('hashed-secret-password')) or { panic(err.msg()) }
	resp := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert resp.ok
	client.write(protocol.encode_frame('PING')) or { panic(err.msg()) }
	ping := protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	assert ping.ok
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn read_frame_or_empty(mut conn &net.TcpConn) string {
	mut dec := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { return '' }
		if n == 0 {
			return ''
		}
		payloads := dec.feed(buf[..n]) or { return '' }
		if payloads.len > 0 {
			return payloads[0]
		}
	}
	return ''
}

fn test_socket_auth_attempt_limit() {
	dir := fresh_dir('vdb_networking_auth_limit')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	mut last := ''
	for i := 0; i < max_auth_attempts; i++ {
		client.write(auth_frame('wrong-password-16')) or { panic(err.msg()) }
		last = read_frame_or_empty(mut client)
	}
	assert last.len > 0
	final := protocol.decode_response(last) or { panic(err.msg()) }
	assert final.ok == false
	assert final.error_message.contains('too many authentication failures')
	closed := read_frame_or_empty(mut client)
	assert closed == ''
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	assert server.metrics.counter('auth_failures_total') == max_auth_attempts
	close(mut server) or { panic(err.msg()) }
}

fn test_drain_waits_for_active_connections() {
	dir := fresh_dir('vdb_networking_drain')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_forever(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	mut waited := 0
	for server.active_count() == 0 && waited < 500 {
		time.sleep(10 * time.millisecond)
		waited++
	}
	assert server.active_count() == 1
	assert server.wait_drained(100) == false
	client.close() or { panic(err.msg()) }
	assert server.wait_drained(5000) == true
	assert server.active_count() == 0
	server.stop()
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_healthcheck_against_server() {
	dir := fresh_dir('vdb_networking_healthcheck')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server_n(mut &server, 3, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	healthcheck('127.0.0.1:${server.port}', 'test-password-16') or { panic(err.msg()) }
	healthcheck('127.0.0.1:${server.port}', '') or { panic(err.msg()) }
	healthcheck('127.0.0.1:${server.port}', 'wrong-password-16') or {
		assert err.msg().contains('authentication failed')
	}
	got := <-done
	assert got == true
	close(mut server) or { panic(err.msg()) }
}

fn test_events_emitted_for_activity() {
	dir := fresh_dir('vdb_networking_events')
	mut server := new_server('127.0.0.1:0', dir, 'test-password-16') or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
	client.write(auth_frame('wrong-password-16')) or { panic(err.msg()) }
	_ = protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	client.write(auth_frame('test-password-16')) or { panic(err.msg()) }
	_ = protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	client.write(protocol.encode_frame('TX.BEGIN')) or { panic(err.msg()) }
	_ = protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	client.write(protocol.encode_frame('TX.ROLLBACK')) or { panic(err.msg()) }
	_ = protocol.decode_response(read_one_frame(mut client)) or { panic(err.msg()) }
	client.close() or { panic(err.msg()) }
	got := <-done
	assert got == true
	assert server.events.count(.connection_opened) == 1
	assert server.events.count(.connection_closed) == 1
	assert server.events.count(.auth_failed) == 1
	assert server.events.count(.auth_succeeded) == 1
	assert server.events.count(.transaction_begun) == 1
	assert server.events.count(.transaction_rolled_back) == 1
	assert server.events.count(.server_started) == 1
	recent := server.events.recent(100)
	assert recent.len >= 7
	close(mut server) or { panic(err.msg()) }
}
