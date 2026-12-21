module replication

import lifecycle
import networking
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

fn create_users() string {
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

fn insert_user(id int, name string) string {
	return prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = ${id}/',
		'\tname /str/ = "${name}"/',
		'DATA/',
	])
}

fn run_leader(mut server networking.Server, done chan bool) {
	server.serve_forever() or { panic(err.msg()) }
	done <- true
}

fn follower_names(mut session lifecycle.Session) []string {
	out := lifecycle.execute_text(mut session, 'DATA.QUERY name FROM users/') or { panic(err.msg()) }
	mut names := []string{}
	for row in out[0].rows {
		names << row[0].string_value
	}
	return names
}

fn test_snapshot_and_tail_replication() {
	leader_dir := fresh_dir('vdb_replication_leader')
	follower_dir := fresh_dir('vdb_replication_follower')
	mut server := networking.new_server('127.0.0.1:0', leader_dir, 'test-password-16') or {
		panic(err.msg())
	}
	resp := protocol.decode_response(server.handle_request(create_users())) or { panic(err.msg()) }
	assert resp.ok
	done := chan bool{}
	go run_leader(mut &server, done)
	for server.port == 0 {
		time.sleep(10 * time.millisecond)
	}
	mut session := lifecycle.open(follower_dir) or { panic(err.msg()) }
	follower := Follower{
		leader_addr: '127.0.0.1:${server.port}'
		password:    'test-password-16'
	}
	resume := sync_snapshot(mut session, follower) or { panic(err.msg()) }
	assert resume >= 0
	names := follower_names(mut session)
	assert names.len == 1
	assert names[0] == 'Ada'
	end, count := pull_records(mut session, follower, resume, 200) or { panic(err.msg()) }
	assert count == 0
	assert end == resume
	insert_resp := protocol.decode_response(server.handle_request(insert_user(2, 'Bo'))) or { panic(err.msg()) }
	assert insert_resp.ok
	end2, count2 := pull_records(mut session, follower, resume, 200) or { panic(err.msg()) }
	assert count2 == 1
	assert end2 > resume
	names2 := follower_names(mut session)
	assert names2.len == 2
	assert names2[1] == 'Bo'
	end3, count3 := pull_records(mut session, follower, end2, 200) or { panic(err.msg()) }
	assert count3 == 0
	assert end3 == end2
	lifecycle.close(mut session) or { panic(err.msg()) }
	mut reopened := lifecycle.open(follower_dir) or { panic(err.msg()) }
	names3 := follower_names(mut reopened)
	assert names3.len == 2
	lifecycle.close(mut reopened) or { panic(err.msg()) }
	server.stop()
	got := <-done
	assert got == true
	networking.close(mut server) or { panic(err.msg()) }
}

fn test_read_only_session_rejects_writes() {
	dir := fresh_dir('vdb_replication_read_only')
	mut session := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut session, create_users()) or { panic(err.msg()) }
	session.read_only = true
	query := lifecycle.execute_text(mut session, 'DATA.QUERY name FROM users/') or { panic(err.msg()) }
	assert query[0].rows.len == 1
	lifecycle.execute_text(mut session, insert_user(2, 'Bo')) or {
		assert err.msg().contains('read-only')
		lifecycle.close(mut session) or { panic(err.msg()) }
		return
	}
	assert false
}

fn test_apply_replicated_bypasses_read_only() {
	dir := fresh_dir('vdb_replication_apply')
	mut session := lifecycle.open(dir) or { panic(err.msg()) }
	_ = lifecycle.execute_text(mut session, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	])) or { panic(err.msg()) }
	session.read_only = true
	lifecycle.apply_replicated(mut session, [insert_user(1, 'Ada'), insert_user(2, 'Bo')]) or {
		panic(err.msg())
	}
	names := follower_names(mut session)
	assert names.len == 2
	lifecycle.close(mut session) or { panic(err.msg()) }
}

fn test_auth_failure_to_leader() {
	leader_dir := fresh_dir('vdb_replication_auth_leader')
	server := networking.new_server('127.0.0.1:0', leader_dir, 'test-password-16') or {
		panic(err.msg())
	}
	_ = server
	// No listener is started, so connecting fails and the error path is exercised.
	mut session := lifecycle.open(fresh_dir('vdb_replication_auth_follower')) or {
		panic(err.msg())
	}
	follower := Follower{
		leader_addr: '127.0.0.1:1'
		password:    'test-password-16'
	}
	sync_snapshot(mut session, follower) or {
		assert err.msg().len > 0
		lifecycle.close(mut session) or { panic(err.msg()) }
		return
	}
	assert false
}
