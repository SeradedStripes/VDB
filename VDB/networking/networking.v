module networking

import lifecycle
import logging
import maintenance
import net
import os
import planner
import protocol
import sync.stdatomic

// A TCP server driving one owned lifecycle session.
// Connections are handled in parallel goroutines.
// Session execution itself is serialized by the lifecycle session lock.
pub struct Server {
pub:
	addr      string
	password  string
	policy    maintenance.CheckpointPolicy
	stop_flag &stdatomic.AtomicVal[int] = unsafe { nil }
	listen_fd &stdatomic.AtomicVal[int] = unsafe { nil }
pub mut:
	session lifecycle.Session
	port    int
	logger  logging.Logger
}

// Creates a server bound to an address and a database directory.
// The database is opened immediately and owned by the server.
pub fn new_server(addr string, dir string, password string) !Server {
	return new_server_with_policy(addr, dir, password, maintenance.CheckpointPolicy{})
}

// Creates a server bound to an address and a database directory with a compaction policy.
pub fn new_server_with_policy(addr string, dir string, password string, policy maintenance.CheckpointPolicy) !Server {
	return new_server_full(addr, dir, password, policy, logging.new_null_logger('net'))
}

// Creates a server with explicit policy and logger.
pub fn new_server_full(addr string, dir string, password string, policy maintenance.CheckpointPolicy, logger logging.Logger) !Server {
	if password.len > 0 && (password.len < 16 || password.len > 64) {
		return error('password must be 16 to 64 characters')
	}
	session := lifecycle.open(dir)!
	return Server{
		addr:      addr
		password:  password
		policy:    policy
		session:   session
		port:      0
		stop_flag: stdatomic.new_atomic(0)
		listen_fd: stdatomic.new_atomic(-1)
		logger:    logger
	}
}

// Stops accepting new connections and unblocks serve_forever.
pub fn (s &Server) stop() {
	s.stop_flag.store(1)
	fd := s.listen_fd.load()
	if fd == -1 {
		return
	}
	if s.port > 0 {
		mut c := net.dial_tcp('127.0.0.1:${s.port}') or {
			old := s.listen_fd.swap(-1)
			if old != -1 {
				os.fd_close(old)
			}
			return
		}
		c.close() or {}
		return
	}
	old := s.listen_fd.swap(-1)
	if old != -1 {
		os.fd_close(old)
	}
}

// Closes the server session, checkpointing the database.
pub fn close(mut s Server) ! {
	lifecycle.close(mut s.session)!
}

fn (mut s Server) handle_request(text string) string {
	outcomes := lifecycle.execute_text(mut s.session, text) or {
		s.logger.warn('request failed', logging.str_field('error', err.msg()))
		return protocol.encode_error(err.msg())
	}
	compacted := lifecycle.compact_if_needed(mut s.session, s.policy) or {
		s.logger.warn('compaction failed', logging.str_field('error', err.msg()))
		false
	}
	if compacted {
		s.logger.info('wal compacted', logging.str_field('dir', s.session.dir))
	}
	return protocol.encode_success(outcomes)
}

fn password_matches(expected string, provided string) bool {
	if expected.len != provided.len {
		return false
	}
	mut diff := u8(0)
	for i := 0; i < expected.len; i++ {
		diff |= expected[i] ^ provided[i]
	}
	return diff == 0
}

fn (mut s Server) handle_connection(conn &net.TcpConn) ! {
	mut decoder := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut authed := s.password.len == 0
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf)!
		if n == 0 {
			return
		}
		payloads := decoder.feed(buf[..n])!
		for payload in payloads {
			mut response := ''
			if s.password.len > 0 && !authed {
				if payload.starts_with('AUTH ') {
					provided := payload[5..]
					if password_matches(s.password, provided) {
						authed = true
						s.logger.info('client authenticated')
						response = protocol.encode_success([]planner.QueryResult{})
					} else {
						s.logger.warn('authentication failed')
						response = protocol.encode_error('authentication failed')
					}
				} else {
					s.logger.warn('request rejected before authentication')
					response = protocol.encode_error('authentication required')
				}
			} else if s.password.len > 0 && payload.starts_with('AUTH ') {
				response = protocol.encode_error('already authenticated')
			} else if payload.trim_space() == 'PING' {
				s.logger.debug('health check')
				response = protocol.encode_success([]planner.QueryResult{})
			} else {
				response = s.handle_request(payload)
			}
			conn.write(protocol.encode_frame(response))!
		}
	}
}

fn connection_worker(s &Server, conn &net.TcpConn, done chan bool) {
	s.handle_connection(conn) or {}
	conn.close() or {}
	done <- true
}

fn connection_worker_detached(s &Server, conn &net.TcpConn) {
	s.handle_connection(conn) or {}
	conn.close() or {}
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
	s.listen_fd.store(listener.sock.handle)
	done := chan bool{cap: max_connections}
	for ci := 0; ci < max_connections; ci++ {
		if s.stop_flag.load() == 1 {
			break
		}
		mut conn := listener.accept() or { break }
		go connection_worker(&s, conn, done)
	}
	for ci := 0; ci < max_connections; ci++ {
		_ = <-done
	}
	stopped := s.stop_flag.load() == 1
	s.listen_fd.store(-1)
	if !stopped {
		listener.close() or {}
	}
}

// Serves connections until the listener is closed or an accept error occurs.
// The bound port is published in the port field once listening.
// Request parse and validation failures are answered with ERR payloads.
// Connection-level failures end only that connection.
pub fn (mut s Server) serve_forever() ! {
	mut listener := net.listen_tcp(.ip, s.addr)!
	addr := listener.addr()!
	port := addr.port()!
	s.port = int(port)
	s.listen_fd.store(listener.sock.handle)
	s.logger.info('listening', logging.str_field('addr', s.addr), logging.int_field('port', s.port))
	for {
		if s.stop_flag.load() == 1 {
			break
		}
		mut conn := listener.accept() or {
			if s.stop_flag.load() == 1 {
				break
			}
			break
		}
		go connection_worker_detached(&s, conn)
	}
	stopped := s.stop_flag.load() == 1
	s.listen_fd.store(-1)
	if !stopped {
		listener.close() or {}
	}
	s.logger.info('server stopped', logging.bool_field('stopped', stopped))
}
