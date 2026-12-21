// A minimal VDB protocol client used by the CI smoke scripts.
// It sends each command as one request frame and prints the response.
// A command starting with @ is replaced by the contents of that file.
// Exit codes: 0 all responses were OK, 2 a response was ERR, 1 connection failure.
module main

import net
import os
import protocol
import time

fn read_response(mut conn &net.TcpConn, mut decoder protocol.FrameDecoder, mut buf []u8) !string {
	for {
		n := conn.read(mut buf)!
		if n == 0 {
			return error('connection closed before a full response')
		}
		payloads := decoder.feed(buf[..n])!
		if payloads.len > 0 {
			return payloads[0]
		}
	}
}

fn main() {
	if os.args.len < 4 {
		eprintln('usage: vdb_client <host> <port> <command>...')
		exit(1)
	}
	host := os.args[1]
	port := os.args[2]
	commands := os.args[3..]
	mut conn := net.dial_tcp('${host}:${port}') or {
		eprintln('connect failed: ${err.msg()}')
		exit(1)
	}
	conn.set_read_timeout(5 * time.second)
	mut decoder := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut buf := []u8{len: 4096}
	mut saw_error := false
	for command in commands {
		mut payload := command
		if command.starts_with('@') {
			payload = os.read_file(command[1..]) or {
				eprintln('cannot read command file: ${err.msg()}')
				conn.close() or {}
				exit(1)
			}
		}
		conn.write(protocol.encode_frame(payload)) or {
			eprintln('write failed: ${err.msg()}')
			exit(1)
		}
		response := read_response(mut conn, mut decoder, mut buf) or {
			eprintln('read failed: ${err.msg()}')
			exit(1)
		}
		println(response.replace('\n', ' | '))
		if response.starts_with('ERR') {
			saw_error = true
		}
	}
	conn.close() or {}
	if saw_error {
		exit(2)
	}
}
