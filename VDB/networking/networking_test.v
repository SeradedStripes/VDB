module networking

import lifecycle
import net
import os
import protocol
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
	mut s := new_server('127.0.0.1:0', dir) or { panic(err.msg()) }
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
	mut s := new_server('127.0.0.1:0', dir) or { panic(err.msg()) }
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
	mut server := new_server('127.0.0.1:0', dir) or { panic(err.msg()) }
	done := chan bool{}
	go run_server(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut client := net.dial_tcp('127.0.0.1:${server.port}') or { panic(err.msg()) }
	client.set_read_timeout(5 * time.second)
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
