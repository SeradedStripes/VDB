module networking

import lifecycle
import net
import protocol

// A TCP server driving one owned lifecycle session.
// Connections are handled in parallel goroutines.
// Session execution itself is serialized by the lifecycle session lock.
pub struct Server {
pub:
	addr string
pub mut:
	session lifecycle.Session
	port    int
}

// Creates a server bound to an address and a database directory.
// The database is opened immediately and owned by the server.
pub fn new_server(addr string, dir string) !Server {
	session := lifecycle.open(dir)!
	return Server{
		addr:    addr
		session: session
		port:    0
	}
}

// Closes the server session, checkpointing the database.
pub fn close(mut s Server) ! {
	lifecycle.close(mut s.session)!
}

fn (mut s Server) handle_request(text string) string {
	outcomes := lifecycle.execute_text(mut s.session, text) or {
		return protocol.encode_error(err.msg())
	}
	return protocol.encode_success(outcomes)
}

fn (mut s Server) handle_connection(conn &net.TcpConn) ! {
	mut decoder := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf)!
		if n == 0 {
			return
		}
		payloads := decoder.feed(buf[..n])!
		for payload in payloads {
			response := s.handle_request(payload)
			conn.write(protocol.encode_frame(response))!
		}
	}
}

fn connection_worker(s &Server, conn &net.TcpConn, done chan bool) {
	s.handle_connection(conn) or {}
	conn.close() or {}
	done <- true
}

// Serves the given number of connections in parallel and then returns.
// The bound port is published in the port field once listening.
// A connection-level protocol or IO failure ends only that connection.
// Request parse and validation failures are answered with ERR payloads.
// Returns only after every spawned connection handler has finished.
pub fn (mut s Server) serve(max_connections int) ! {
	if max_connections < 1 {
		return error('max_connections must be at least 1')
	}
	mut listener := net.listen_tcp(.ip, s.addr)!
	addr := listener.addr()!
	port := addr.port()!
	s.port = int(port)
	done := chan bool{cap: max_connections}
	for ci := 0; ci < max_connections; ci++ {
		mut conn := listener.accept()!
		go connection_worker(&s, conn, done)
	}
	for ci := 0; ci < max_connections; ci++ {
		_ = <-done
	}
	listener.close()!
}
