module networking

import diagnostics
import events
import lifecycle
import logging
import maintenance
import metrics
import net
import os
import planner
import protocol
import security
import storage
import sync.stdatomic
import time
import transactions
import types
import vdb
import vql
import wal

// A TCP server driving one owned lifecycle session.
// Connections are handled in parallel goroutines.
// Read-only session execution runs in parallel under the shared side of the session lock.
// Mutating session execution is serialized by the lifecycle session lock.
pub struct Server {
pub mut:
	addr               string
	restart_flag       &stdatomic.AtomicVal[int] = unsafe { nil }
	pending_listener   &net.TcpListener          = unsafe { nil }
	pending_addr       string
	pending_port       int
	active_connections &stdatomic.AtomicVal[int] = unsafe { nil }
	events             &events.Dispatcher        = unsafe { nil }
	password           string
	password_hash      string
	policy             maintenance.CheckpointPolicy
	metrics            &metrics.Registry
	stop_flag          &stdatomic.AtomicVal[int] = unsafe { nil }
	listen_fd          &stdatomic.AtomicVal[int] = unsafe { nil }
	session            lifecycle.Session
	port               int
	logger             logging.Logger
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

// Creates a server authenticating against a stored password hash.
pub fn new_server_hashed(addr string, dir string, password_hash string) !Server {
	mut server := new_server_full(addr, dir, '', maintenance.CheckpointPolicy{}, logging.new_null_logger('net'))!
	server.password_hash = password_hash
	return server
}

// Creates a server from an already opened session.
// The server takes ownership of the session and closes it through close.
pub fn new_server_from_session(addr string, session lifecycle.Session, policy maintenance.CheckpointPolicy, logger logging.Logger) !Server {
	return Server{
		addr:               addr
		password:           ''
		password_hash:      ''
		policy:             policy
		session:            session
		port:               0
		metrics:            metrics.new_registry()
		stop_flag:          stdatomic.new_atomic(0)
		listen_fd:          stdatomic.new_atomic(-1)
		restart_flag:       stdatomic.new_atomic(0)
		active_connections: stdatomic.new_atomic(0)
		events:             events.new_dispatcher(1000)
		logger:             logger
	}
}

// Creates a server with explicit policy and logger.
pub fn new_server_full(addr string, dir string, password string, policy maintenance.CheckpointPolicy, logger logging.Logger) !Server {
	if password.len > 0 && (password.len < vdb.password_min_len || password.len > vdb.password_max_len) {
		return error('password must be ${vdb.password_min_len} to ${vdb.password_max_len} characters')
	}
	session := lifecycle.open(dir)!
	return Server{
		addr:               addr
		password:           password
		password_hash:      ''
		policy:             policy
		session:            session
		port:               0
		metrics:            metrics.new_registry()
		stop_flag:          stdatomic.new_atomic(0)
		listen_fd:          stdatomic.new_atomic(-1)
		restart_flag:       stdatomic.new_atomic(0)
		active_connections: stdatomic.new_atomic(0)
		events:             events.new_dispatcher(1000)
		logger:             logger
	}
}

// Rebinds the listener to a new address while serve_forever keeps running.
// The new listener is bound before the old one is released, so a failed bind leaves the old listener serving.
// Existing connections are never dropped because only the listener is swapped.
// The server must already be listening.
pub fn (mut s Server) restart_listener(new_addr string) ! {
	if s.port == 0 {
		return error('server is not listening')
	}
	if new_addr == s.addr {
		return
	}
	mut new_listener := net.listen_tcp(.ip, new_addr)!
	new_port := new_listener.addr()!.port()!
	s.pending_listener = new_listener
	s.pending_addr = new_addr
	s.pending_port = int(new_port)
	s.restart_flag.store(1)
	mut wake := net.dial_tcp('127.0.0.1:${s.port}') or { return }
	wake.close() or {}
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

// Returns the number of connection handlers currently running.
pub fn (s &Server) active_count() int {
	return s.active_connections.load()
}

// Waits until every connection handler has finished or the timeout expires.
// A zero or negative timeout waits indefinitely.
// Returns true when no handlers remain.
pub fn (s &Server) wait_drained(timeout_ms int) bool {
	if timeout_ms <= 0 {
		for s.active_connections.load() > 0 {
			time.sleep(10 * time.millisecond)
		}
		return true
	}
	deadline := time.now().add(time.millisecond * timeout_ms)
	for s.active_connections.load() > 0 {
		if time.now() > deadline {
			return false
		}
		time.sleep(10 * time.millisecond)
	}
	return true
}

// Closes the server session, checkpointing the database.
pub fn close(mut s Server) ! {
	lifecycle.close(mut s.session)!
}

const request_latency_boundaries = [50.0, 100.0, 250.0, 500.0, 1000.0, 2500.0, 5000.0, 10000.0]

const operation_kind_labels = ['TABLE', 'DATA', 'TX', 'AUTH', 'PING', 'OTHER']

fn operation_kind(text string) int {
	t := text.trim_space()
	if t.starts_with('TABLE.') {
		return 0
	}
	if t.starts_with('DATA.') {
		return 1
	}
	if t.starts_with('TX.') {
		return 2
	}
	if t.starts_with('AUTH ') || t == 'AUTH' {
		return 3
	}
	if t == 'PING' {
		return 4
	}
	return 5
}

fn elapsed_us(start time.Time) f64 {
	return f64(time.now().unix_micro() - start.unix_micro())
}

fn (mut s Server) record_request(text string, failed bool, duration_us f64) {
	s.metrics.inc_counter('requests_total', 1)
	if failed {
		s.metrics.inc_counter('request_errors_total', 1)
	}
	s.metrics.observe_histogram('request_duration_us', request_latency_boundaries, duration_us)
	s.metrics.record_heatmap('ops_by_latency', operation_kind_labels, operation_kind(text), request_latency_boundaries, duration_us) or {}
}

pub fn (s &Server) metrics_snapshot() metrics.RegistrySnapshot {
	return s.metrics.snapshot()
}

pub fn (s &Server) diagnostics_text() string {
	return diagnostics.report_text(s.metrics)
}

fn (mut s Server) record_outcomes(outcomes []planner.QueryResult) {
	for outcome in outcomes {
		if outcome.used_index {
			s.metrics.inc_counter('index_lookups_total', 1)
		} else {
			s.metrics.inc_counter('scans_total', 1)
		}
		if outcome.index_skipped {
			s.metrics.inc_counter('index_skipped_total', 1)
		}
	}
}

fn (mut s Server) handle_txn_request(text string, mut txn &transactions.Transaction) string {
	start := time.now()
	program := vql.parse(text) or {
		s.record_request(text, true, elapsed_us(start))
		s.logger.warn('transaction request failed', logging.str_field('error', err.msg()))
		return protocol.encode_error(err.msg())
	}
	outcomes := transactions.execute(mut txn, program) or {
		s.record_request(text, true, elapsed_us(start))
		s.logger.warn('transaction request failed', logging.str_field('error', err.msg()))
		return protocol.encode_error(err.msg())
	}
	s.record_request(text, false, elapsed_us(start))
	s.record_outcomes(outcomes)
	return protocol.encode_success(outcomes)
}

fn (mut s Server) handle_repl_info() string {
	applied := storage.applied_records(s.session.dir) or {
		return protocol.encode_error(err.msg())
	}
	records := wal.read_records(s.session.dir) or {
		return protocol.encode_error(err.msg())
	}
	return protocol.encode_success([
		planner.QueryResult{
			columns: ['wal_end', 'snapshot_applied', 'resume_offset']
			rows:    [
				[
					types.from_int(i64(records.valid_bytes)),
					types.from_int(i64(applied)),
					types.from_int(i64(records.offset_after(applied))),
				],
			]
		},
	])
}

fn (mut s Server) handle_repl_snapshot(chunk_idx int) string {
	if chunk_idx == 0 {
		lifecycle.checkpoint(mut s.session) or {
			return protocol.encode_error(err.msg())
		}
	}
	path := os.join_path(s.session.dir, vdb.snapshot_filename)
	if !os.exists(path) {
		return protocol.encode_error('no snapshot available')
	}
	data := os.read_bytes(path) or {
		return protocol.encode_error(err.msg())
	}
	chunk := vdb.repl_snapshot_chunk
	total := (data.len + chunk - 1) / chunk
	if chunk_idx < 0 || chunk_idx >= total {
		return protocol.encode_error('snapshot chunk out of range')
	}
	start := chunk_idx * chunk
	mut end := start + chunk
	if end > data.len {
		end = data.len
	}
	return protocol.encode_success([
		planner.QueryResult{
			columns: ['chunk', 'total', 'data']
			rows:    [
				[
					types.from_int(i64(chunk_idx)),
					types.from_int(i64(total)),
					types.from_string(data[start..end].bytestr()),
				],
			]
		},
	])
}

fn (mut s Server) handle_repl_records(from int, max_records int) string {
	batch := wal.read_batch(s.session.dir, from, max_records, 262144) or {
		return protocol.encode_error(err.msg())
	}
	mut record_rows := [][]types.Value{}
	for payload in batch.payloads {
		record_rows << [types.from_string(payload)]
	}
	return protocol.encode_success([
		planner.QueryResult{
			columns: ['from', 'end', 'count']
			rows:    [[types.from_int(i64(batch.start)), types.from_int(i64(batch.end)),
				types.from_int(i64(batch.payloads.len))]]
		},
		planner.QueryResult{
			columns: ['statement']
			rows:    record_rows
		},
	])
}

fn (mut s Server) handle_request(text string) string {
	trimmed := text.trim_space()
	if trimmed == vdb.repl_info_cmd {
		return s.handle_repl_info()
	}
	if trimmed.starts_with(vdb.repl_snapshot_cmd + ' ') {
		chunk_idx := trimmed[vdb.repl_snapshot_cmd.len + 1..].int()
		return s.handle_repl_snapshot(chunk_idx)
	}
	if trimmed.starts_with(vdb.repl_records_cmd + ' ') {
		parts := trimmed[vdb.repl_records_cmd.len + 1..].split(' ')
		if parts.len != 2 {
			return protocol.encode_error('usage: ${vdb.repl_records_cmd} <from_offset> <max_records>')
		}
		return s.handle_repl_records(parts[0].int(), parts[1].int())
	}
	start := time.now()
	outcomes := lifecycle.execute_text(mut s.session, text) or {
		s.events.emit(.request_failed, err.msg(), 0)
		s.record_request(text, true, elapsed_us(start))
		s.logger.warn('request failed', logging.str_field('error', err.msg()))
		return protocol.encode_error(err.msg())
	}
	s.record_request(text, false, elapsed_us(start))
	s.record_outcomes(outcomes)
	compacted := lifecycle.compact_if_needed(mut s.session, s.policy) or {
		s.logger.warn('compaction failed', logging.str_field('error', err.msg()))
		false
	}
	if compacted {
		s.events.emit(.wal_compacted, s.session.dir, 0)
		s.metrics.inc_counter('compactions_total', 1)
		s.logger.info('wal compacted', logging.str_field('dir', s.session.dir))
	}
	return protocol.encode_success(outcomes)
}

const max_auth_attempts = 5

fn (s &Server) auth_required() bool {
	return s.password.len > 0 || s.password_hash.len > 0
}

fn (s &Server) password_matches(provided string) bool {
	if s.password_hash.len > 0 {
		return security.verify_password(s.password_hash, provided)
	}
	return security.constant_time_equal_string(s.password, provided)
}

fn C.setsockopt(sockfd int, level int, optname int, optval voidptr, optlen u32) int

// Disables Nagle on a connection so small responses are sent immediately.
// Accepted sockets do not inherit the listener NODELAY setting on Linux.
fn disable_nagling(conn &net.TcpConn) {
	$if linux || macos {
		mut v := 1
		mut opt := 1
		$if macos {
			opt = 4
		}
		C.setsockopt(int(conn.sock.handle), 6, opt, &v, u32(sizeof(int)))
	}
}

fn (mut s Server) handle_connection(conn &net.TcpConn) ! {
	disable_nagling(conn)
	mut decoder := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut authed := !s.auth_required()
	mut failed_attempts := 0
	mut txn := transactions.begin(planner.new_database())
	transactions.rollback(mut txn)
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf)!
		if n == 0 {
			return
		}
		payloads := decoder.feed(buf[..n])!
		for payload in payloads {
			mut response := ''
			trimmed := payload.trim_space()
			if trimmed.starts_with('HELLO') {
				version_text := trimmed[5..].trim_space()
				if version_text != '${vdb.protocol_version}' {
					s.events.emit(.protocol_mismatch, 'client version ${version_text}', vdb.protocol_version)
					s.metrics.inc_counter('protocol_mismatch_total', 1)
					response = protocol.encode_error('unsupported protocol version ${version_text}, server speaks ${vdb.protocol_version}')
				} else {
					s.metrics.inc_counter('hello_total', 1)
					response = protocol.encode_success([
						planner.QueryResult{
							columns: ['protocol_version']
							rows:    [[types.from_int(vdb.protocol_version)]]
						},
					])
				}
			} else if s.auth_required() && !authed {
				if payload.starts_with('AUTH ') {
					provided := payload[5..]
					if s.password_matches(provided) {
						authed = true
						s.events.emit(.auth_succeeded, '', 0)
						s.metrics.inc_counter('auth_success_total', 1)
						s.logger.info('client authenticated')
						response = protocol.encode_success([]planner.QueryResult{})
					} else {
						failed_attempts++
						s.events.emit(.auth_failed, 'authentication failed', failed_attempts)
						s.metrics.inc_counter('auth_failures_total', 1)
						s.logger.warn('authentication failed')
						if failed_attempts >= max_auth_attempts {
							s.logger.warn('closing connection after repeated authentication failures')
							response = protocol.encode_error('too many authentication failures')
							conn.write(protocol.encode_frame(response))!
							return
						}
						response = protocol.encode_error('authentication failed')
					}
				} else {
					s.events.emit(.auth_required, '', 0)
					s.metrics.inc_counter('auth_required_total', 1)
					s.logger.warn('request rejected before authentication')
					response = protocol.encode_error('authentication required')
				}
			} else if s.auth_required() && payload.starts_with('AUTH ') {
				response = protocol.encode_error('already authenticated')
			} else if payload.trim_space() == 'PING' {
				s.record_request('PING', false, 0)
				s.logger.debug('health check')
				response = protocol.encode_success([]planner.QueryResult{})
			} else if payload.trim_space() == 'TX.BEGIN' {
				if txn.is_active() {
					response = protocol.encode_error('transaction already active')
				} else {
					mut snap := planner.new_database()
					mut snap_err := ''
					snap = lifecycle.snapshot_database(mut s.session) or {
						snap_err = err.msg()
						planner.new_database()
					}
					if snap_err.len > 0 {
						response = protocol.encode_error(snap_err)
					} else {
						txn = transactions.begin_owned(snap)
						s.events.emit(.transaction_begun, '', 0)
						s.metrics.inc_counter('tx_begins_total', 1)
						s.logger.info('transaction begun')
						response = protocol.encode_success([]planner.QueryResult{})
					}
				}
			} else if payload.trim_space() == 'TX.COMMIT' {
				if !txn.is_active() {
					response = protocol.encode_error('no active transaction')
				} else {
					mut apply_err := ''
					lifecycle.apply_transaction(mut s.session, mut txn) or {
						apply_err = err.msg()
					}
					if apply_err.len > 0 {
						if apply_err.contains('transaction conflict') {
							s.events.emit(.transaction_conflicted, apply_err, 0)
							s.metrics.inc_counter('tx_conflicts_total', 1)
						}
						s.logger.warn('transaction commit failed', logging.str_field('error', apply_err))
						response = protocol.encode_error(apply_err)
					} else {
						s.events.emit(.transaction_committed, '', 0)
						s.metrics.inc_counter('tx_commits_total', 1)
						s.logger.info('transaction committed')
						response = protocol.encode_success([]planner.QueryResult{})
					}
				}
			} else if payload.trim_space() == 'TX.ROLLBACK' {
				if !txn.is_active() {
					response = protocol.encode_error('no active transaction')
				} else {
					transactions.rollback(mut txn)
					s.events.emit(.transaction_rolled_back, '', 0)
					s.metrics.inc_counter('tx_rollbacks_total', 1)
					s.logger.info('transaction rolled back')
					response = protocol.encode_success([]planner.QueryResult{})
				}
			} else if txn.is_active() {
				response = s.handle_txn_request(payload, mut txn)
			} else {
				response = s.handle_request(payload)
			}
			conn.write(protocol.encode_frame(response))!
		}
	}
}

fn connection_worker(s &Server, conn &net.TcpConn, done chan bool) {
	s.events.emit(.connection_opened, '', 0)
	s.handle_connection(conn) or {}
	conn.close() or {}
	s.events.emit(.connection_closed, '', 0)
	s.active_connections.sub(1)
	done <- true
}

fn connection_worker_detached(s &Server, conn &net.TcpConn) {
	s.events.emit(.connection_opened, '', 0)
	s.handle_connection(conn) or {}
	conn.close() or {}
	s.events.emit(.connection_closed, '', 0)
	s.active_connections.sub(1)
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
	s.events.emit(.server_started, s.addr, i64(s.port))
	done := chan bool{cap: max_connections}
	for ci := 0; ci < max_connections; ci++ {
		if s.stop_flag.load() == 1 {
			break
		}
		mut conn := listener.accept() or { break }
		s.active_connections.add(1)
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
	s.events.emit(.server_stopped, '', 0)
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
	s.events.emit(.server_started, s.addr, i64(s.port))
	for {
		if s.restart_flag.load() == 1 {
			pending := s.pending_listener
			if pending != unsafe { nil } {
				old := listener
				listener = pending
				s.pending_listener = unsafe { nil }
				s.addr = s.pending_addr
				s.port = s.pending_port
				s.listen_fd.store(listener.sock.handle)
				s.logger.info('listener restarted', logging.str_field('addr', s.addr), logging.int_field('port', s.port))
				old.close() or {}
			}
			s.restart_flag.store(0)
			continue
		}
		if s.stop_flag.load() == 1 {
			break
		}
		mut conn := listener.accept() or {
			continue
		}
		s.active_connections.add(1)
		go connection_worker_detached(&s, conn)
	}
	stopped := s.stop_flag.load() == 1
	s.listen_fd.store(-1)
	if !stopped {
		listener.close() or {}
	}
	s.events.emit(.server_stopped, '', 0)
	s.logger.info('server stopped', logging.bool_field('stopped', stopped))
}

fn read_response_frame(mut conn &net.TcpConn, mut decoder protocol.FrameDecoder, mut buf []u8) !protocol.DecodedResponse {
	for {
		n := conn.read(mut buf)!
		if n == 0 {
			return error('connection closed during healthcheck')
		}
		payloads := decoder.feed(buf[..n])!
		if payloads.len > 0 {
			return protocol.decode_response(payloads[0])!
		}
	}
}

// Probes a running VDB server for health.
// Always performs a HELLO version handshake.
// When a password is given, it also authenticates and sends PING.
// Returns an error on connection failure, timeout, version mismatch, auth failure, or ping failure.
pub fn healthcheck(addr string, password string) ! {
	mut client := net.dial_tcp(addr)!
	defer {
		client.close() or {}
	}
	client.set_read_timeout(3 * time.second)
	mut decoder := protocol.FrameDecoder{
		buf: []u8{}
	}
	mut buf := []u8{len: 4096}
	client.write(protocol.encode_frame('HELLO ${vdb.protocol_version}'))!
	hello := read_response_frame(mut client, mut decoder, mut buf)!
	if !hello.ok {
		return error('healthcheck hello failed: ${hello.error_message}')
	}
	if password.len == 0 {
		return
	}
	client.write(protocol.encode_frame('AUTH ${password}'))!
	auth := read_response_frame(mut client, mut decoder, mut buf)!
	if !auth.ok {
		return error('healthcheck authentication failed: ${auth.error_message}')
	}
	client.write(protocol.encode_frame('PING'))!
	ping := read_response_frame(mut client, mut decoder, mut buf)!
	if !ping.ok {
		return error('healthcheck ping failed: ${ping.error_message}')
	}
}
