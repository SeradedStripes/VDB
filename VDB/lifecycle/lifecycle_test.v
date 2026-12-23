module lifecycle

import concurrency
import maintenance
import memory
import os
import planner
import recovery
import storage
import time
import transactions
import wal
import vql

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

fn exec_text(mut s Session, input string) []planner.QueryResult {
	return execute_text(mut s, input) or { panic(err.msg()) }
}

fn test_open_execute_close_reopen() {
	dir := fresh_dir('vdb_lifecycle_reopen')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	assert s.wal_records == 2
	close(mut s) or { panic(err.msg()) }
	assert s.opened == false
	mut s2 := open(dir) or { panic(err.msg()) }
	out := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s2) or { panic(err.msg()) }
}

fn test_close_checkpoints_snapshot() {
	dir := fresh_dir('vdb_lifecycle_checkpoint')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	close(mut s) or { panic(err.msg()) }
	info := storage.load_with_info(dir) or { panic(err.msg()) }
	assert info.wal_records_applied == 2
	assert info.db.tables.len == 1
}

fn test_wal_only_recovery_without_close() {
	dir := fresh_dir('vdb_lifecycle_wal_only')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	recovered := recovery.open(dir) or { panic(err.msg()) }
	mut db := recovered.db
	p := vql.parse('DATA.QUERY name FROM users/') or { panic(err.msg()) }
	out := planner.execute(mut db, p) or { panic(err.msg()) }
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_execute_on_closed_session_rejected() {
	dir := fresh_dir('vdb_lifecycle_closed')
	mut s := open(dir) or { panic(err.msg()) }
	close(mut s) or { panic(err.msg()) }
	execute_text(mut s, 'DATA.QUERY ALL FROM users/') or {
		assert err.msg().contains('not open')
	}
}

fn test_double_close_rejected() {
	dir := fresh_dir('vdb_lifecycle_double_close')
	mut s := open(dir) or { panic(err.msg()) }
	close(mut s) or { panic(err.msg()) }
	close(mut s) or {
		assert err.msg().contains('already closed')
	}
}

fn test_zero_value_session_rejected() {
	mut s := Session{}
	execute_text(mut s, 'DATA.QUERY ALL FROM users/') or {
		assert err.msg().contains('not open')
	}
}

fn test_failed_program_leaves_session_usable() {
	dir := fresh_dir('vdb_lifecycle_failed_program')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	assert s.wal_records == 2
	execute_text(mut s, 'DATA.QUERY nickname FROM users/') or {
		assert err.msg().contains('unknown column')
	}
	assert s.wal_records == 2
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_execute_parsed_program_api() {
	dir := fresh_dir('vdb_lifecycle_parsed')
	mut s := open(dir) or { panic(err.msg()) }
	p := vql.parse(create_and_insert()) or { panic(err.msg()) }
	out := execute(mut s, p) or { panic(err.msg()) }
	assert out.len == 0
	assert s.wal_records == 2
	close(mut s) or { panic(err.msg()) }
}

fn test_failed_open_then_retry_succeeds() {
	dir := fresh_dir('vdb_lifecycle_failed_open')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	close(mut s) or { panic(err.msg()) }
	path := os.join_path(dir, storage.snapshot_filename)
	mut data := os.read_bytes(path) or { panic(err.msg()) }
	payload_offset := memory.page_header_len + 40
	data[payload_offset] = data[payload_offset] ^ u8(0xff)
	os.write_bytes(path, data) or { panic(err.msg()) }
	open(dir) or {
		assert err.msg().contains('corrupt snapshot')
	}
	storage.save(planner.new_database(), dir, 0) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	close(mut s2) or { panic(err.msg()) }
}

fn test_empty_dir_rejected() {
	open('') or {
		assert err.msg().contains('must not be empty')
	}
}

fn test_shared_registry_double_open_rejected() {
	dir := fresh_dir('vdb_lifecycle_registry')
	mut registry := concurrency.new_registry()
	mut s1 := open_with_registry(dir, mut registry) or { panic(err.msg()) }
	open_with_registry(dir, mut registry) or {
		assert err.msg().contains('already open')
	}
	close(mut s1) or { panic(err.msg()) }
	mut s2 := open_with_registry(dir, mut registry) or { panic(err.msg()) }
	close(mut s2) or { panic(err.msg()) }
}

fn insert_worker(mut s &Session, id int, done chan bool) {
	input := prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = ${id}/',
		'DATA/',
	])
	execute_text(mut s, input) or { panic(err.msg()) }
	done <- true
}

fn test_concurrent_inserts_same_session() {
	dir := fresh_dir('vdb_lifecycle_concurrent')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
	]))
	done := chan bool{cap: 8}
	for i := 0; i < 8; i++ {
		go insert_worker(mut &s, i, done)
	}
	for i := 0; i < 8; i++ {
		_ = <-done
	}
	out := exec_text(mut s, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 8
	mut sum := i64(0)
	for row in out[0].rows {
		sum += row[0].int_value
	}
	assert sum == 28
	close(mut s) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	out2 := exec_text(mut s2, 'DATA.QUERY ALL FROM users/')
	assert out2[0].rows.len == 8
	close(mut s2) or { panic(err.msg()) }
}

fn test_compact_resets_wal_and_preserves_data() {
	dir := fresh_dir('vdb_lifecycle_compact')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))
	assert s.wal_records == 3
	compact(mut s) or { panic(err.msg()) }
	assert s.wal_records == 0
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 2
	close(mut s) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	out2 := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out2[0].rows.len == 2
	close(mut s2) or { panic(err.msg()) }
}

fn test_compact_if_needed_by_record_count() {
	dir := fresh_dir('vdb_lifecycle_compact_policy')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, create_and_insert())
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))
	policy := maintenance.CheckpointPolicy{
		max_wal_records: 3
	}
	ran := compact_if_needed(mut s, policy) or { panic(err.msg()) }
	assert ran == true
	assert s.wal_records == 0
	ran2 := compact_if_needed(mut s, policy) or { panic(err.msg()) }
	assert ran2 == false
	close(mut s) or { panic(err.msg()) }
}

fn test_explicit_transaction_commit_persists() {
	dir := fresh_dir('vdb_lifecycle_tx_commit')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	]))
	begin_transaction(mut s) or { panic(err.msg()) }
	assert s.has_transaction()
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	]))
	inside := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert inside[0].rows.len == 1
	recovered := recovery.open(dir) or { panic(err.msg()) }
	mut recovered_db := recovered.db
	q := vql.parse('DATA.QUERY name FROM users/') or { panic(err.msg()) }
	outside := planner.execute(mut recovered_db, q) or { panic(err.msg()) }
	assert outside[0].rows.len == 0
	commit_transaction(mut s) or { panic(err.msg()) }
	assert !s.has_transaction()
	close(mut s) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	out2 := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out2[0].rows.len == 1
	assert out2[0].rows[0][0].string_value == 'Ada'
	close(mut s2) or { panic(err.msg()) }
}

fn test_explicit_transaction_rollback_discards() {
	dir := fresh_dir('vdb_lifecycle_tx_rollback')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
	]))
	begin_transaction(mut s) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	]))
	rollback_transaction(mut s) or { panic(err.msg()) }
	assert !s.has_transaction()
	out := exec_text(mut s, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 0
	close(mut s) or { panic(err.msg()) }
}

fn test_explicit_transaction_conflict_aborts() {
	dir := fresh_dir('vdb_lifecycle_tx_conflict')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	]))
	begin_transaction(mut s) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'DATA/',
	]))
	direct := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 3/',
		'DATA/',
	])) or { panic(err.msg()) }
	planner.execute(mut s.db, direct) or { panic(err.msg()) }
	mut msg := ''
	commit_transaction(mut s) or {
		msg = err.msg()
	}
	assert msg.contains('transaction conflict')
	assert !s.has_transaction()
	out := exec_text(mut s, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 2
	close(mut s) or { panic(err.msg()) }
}

fn test_transaction_state_errors() {
	dir := fresh_dir('vdb_lifecycle_tx_errors')
	mut s := open(dir) or { panic(err.msg()) }
	commit_transaction(mut s) or {
		assert err.msg().contains('no active transaction')
	}
	rollback_transaction(mut s) or {
		assert err.msg().contains('no active transaction')
	}
	begin_transaction(mut s) or { panic(err.msg()) }
	begin_transaction(mut s) or {
		assert err.msg().contains('already active')
	}
	rollback_transaction(mut s) or { panic(err.msg()) }
	close(mut s) or { panic(err.msg()) }
}

fn test_apply_external_transaction_persists() {
	dir := fresh_dir('vdb_lifecycle_apply_tx')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
	]))
	snap := snapshot_database(mut s) or { panic(err.msg()) }
	mut txn := transactions.begin_owned(snap)
	p := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	])) or { panic(err.msg()) }
	transactions.execute(mut txn, p) or { panic(err.msg()) }
	before := exec_text(mut s, 'DATA.QUERY ALL FROM users/')
	assert before[0].rows.len == 0
	apply_transaction(mut s, mut txn) or { panic(err.msg()) }
	after := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert after[0].rows.len == 1
	close(mut s) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	out := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s2) or { panic(err.msg()) }
}

fn test_apply_external_transaction_conflict() {
	dir := fresh_dir('vdb_lifecycle_apply_conflict')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
	]))
	snap := snapshot_database(mut s) or { panic(err.msg()) }
	mut txn := transactions.begin_owned(snap)
	p := vql.parse(prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	])) or { panic(err.msg()) }
	transactions.execute(mut txn, p) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'DATA/',
	]))
	apply_transaction(mut s, mut txn) or {
		assert err.msg().contains('transaction conflict')
		out := exec_text(mut s, 'DATA.QUERY ALL FROM users/')
		assert out[0].rows.len == 1
		assert out[0].rows[0][0].int_value == 2
		close(mut s) or { panic(err.msg()) }
		return
	}
	assert false
}

fn test_session_backup_and_restore() {
	dir := fresh_dir('vdb_lifecycle_backup_restore')
	backup_path := os.join_path(os.temp_dir(), 'vdb_lifecycle_backup.vdbbak')
	os.rm(backup_path) or {}
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))
	info := create_backup(mut s, backup_path) or { panic(err.msg()) }
	assert info.wal_records_applied == 3
	_ = exec_text(mut s, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 3/',
		'\tname /str/ = "Cy"/',
		'DATA/',
	]))
	restored := restore(mut s, backup_path) or { panic(err.msg()) }
	assert restored.wal_records_applied == 3
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 2
	close(mut s) or { panic(err.msg()) }
	mut s2 := open(dir) or { panic(err.msg()) }
	out2 := exec_text(mut s2, 'DATA.QUERY name FROM users/')
	assert out2[0].rows.len == 2
	close(mut s2) or { panic(err.msg()) }
}

fn test_restore_during_transaction_rejected() {
	dir := fresh_dir('vdb_lifecycle_restore_tx')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'TABLE/',
	]))
	begin_transaction(mut s) or { panic(err.msg()) }
	restore(mut s, '/tmp/does-not-matter.vdbbak') or {
		assert err.msg().contains('active transaction')
		rollback_transaction(mut s) or { panic(err.msg()) }
		close(mut s) or { panic(err.msg()) }
		return
	}
	assert false
}

fn test_cross_registry_double_open_rejected_by_file_lock() {
	dir := fresh_dir('vdb_lifecycle_file_lock')
	mut s1 := open(dir) or { panic(err.msg()) }
	open(dir) or {
		assert err.msg().contains('already open')
		close(mut s1) or { panic(err.msg()) }
		mut s2 := open(dir) or { panic(err.msg()) }
		close(mut s2) or { panic(err.msg()) }
		return
	}
	assert false
}

fn test_lock_wait_times_out() {
	dir := fresh_dir('vdb_lifecycle_lock_wait')
	mut s1 := open(dir) or { panic(err.msg()) }
	mut registry := concurrency.new_registry()
	open_with_lock_timeout(dir, mut registry, 150) or {
		assert err.msg().contains('already open')
		close(mut s1) or { panic(err.msg()) }
		return
	}
	assert false
}

fn handoff_worker(dir string, mut reg &concurrency.DirRegistry, ch chan bool) {
	mut session := open_with_lock_timeout(dir, mut reg, 5000) or {
		ch <- false
		return
	}
	ch <- true
	close(mut session) or {}
}

fn test_lock_wait_succeeds_after_release() {
	dir := fresh_dir('vdb_lifecycle_lock_handoff')
	mut s1 := open(dir) or { panic(err.msg()) }
	mut registry := concurrency.new_registry()
	waited := chan bool{cap: 1}
	go handoff_worker(dir, mut registry, waited)
	time.sleep(300 * time.millisecond)
	close(mut s1) or { panic(err.msg()) }
	got := <-waited
	assert got == true
}

fn test_shared_sessions_see_each_other() {
	dir := fresh_dir('vdb_lifecycle_shared_visibility')
	mut a := open_shared(dir) or { panic(err.msg()) }
	mut b := open_shared(dir) or { panic(err.msg()) }
	_ = exec_text(mut a, prog([
		'TABLE.CREATE users/',
		'\tid /i64//',
		'\tname /str//',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'\tname /str/ = "Ada"/',
		'DATA/',
	]))
	out_b := exec_text(mut b, 'DATA.QUERY name FROM users/')
	assert out_b[0].rows.len == 1
	assert out_b[0].rows[0][0].string_value == 'Ada'
	_ = exec_text(mut b, 'DATA.UPDATE users SET name /str/ = "Bo" WHERE id /i64/ == 1/')
	out_a := exec_text(mut a, 'DATA.QUERY name FROM users/')
	assert out_a[0].rows[0][0].string_value == 'Bo'
	close(mut a) or { panic(err.msg()) }
	close(mut b) or { panic(err.msg()) }
}

fn test_shared_writer_unique_conflict_leaves_wal_clean() {
	dir := fresh_dir('vdb_lifecycle_shared_conflict')
	mut a := open_shared(dir) or { panic(err.msg()) }
	mut b := open_shared(dir) or { panic(err.msg()) }
	_ = exec_text(mut a, prog([
		'TABLE.CREATE users/',
		'\tid /i64/ PRIMARY KEY NOT NULL/',
		'TABLE/',
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	]))
	before := wal.read_records(dir) or { panic(err.msg()) }
	execute_text(mut b, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 1/',
		'DATA/',
	])) or {
		assert err.msg().contains('unique constraint')
	}
	after := wal.read_records(dir) or { panic(err.msg()) }
	assert after.payloads.len == before.payloads.len
	out := exec_text(mut b, 'DATA.QUERY ALL FROM users/')
	assert out[0].rows.len == 1
	close(mut a) or { panic(err.msg()) }
	close(mut b) or { panic(err.msg()) }
}

fn test_shared_mode_rejects_exclusive_and_restricted_ops() {
	dir := fresh_dir('vdb_lifecycle_shared_reject')
	mut shared := open_shared(dir) or { panic(err.msg()) }
	open(dir) or {
		assert err.msg().contains('already open') || err.msg().contains('single-writer')
	}
	checkpoint(mut shared) or {
		assert err.msg().contains('multi-writer')
	}
	compact(mut shared) or {
		assert err.msg().contains('multi-writer')
	}
	create_backup(mut shared, '/tmp/vdb_unused_backup.vdbbak') or {
		assert err.msg().contains('multi-writer')
	}
	restore(mut shared, '/tmp/vdb_unused_backup.vdbbak') or {
		assert err.msg().contains('multi-writer')
	}
	assert should_compact(shared, maintenance.CheckpointPolicy{ max_wal_records: 1 }) == false
	close(mut shared) or { panic(err.msg()) }
}

fn test_shared_data_survives_reopen() {
	dir := fresh_dir('vdb_lifecycle_shared_reopen')
	mut a := open_shared(dir) or { panic(err.msg()) }
	_ = exec_text(mut a, create_and_insert())
	close(mut a) or { panic(err.msg()) }
	mut s := open(dir) or { panic(err.msg()) }
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	close(mut s) or { panic(err.msg()) }
}

fn test_solo_compact_requires_being_alone() {
	dir := fresh_dir('vdb_lifecycle_solo_compact')
	mut a := open_shared(dir) or { panic(err.msg()) }
	mut b := open_shared(dir) or { panic(err.msg()) }
	_ = exec_text(mut a, create_and_insert())
	assert try_solo_compact(mut a) == false
	before := wal.read_records(dir) or { panic(err.msg()) }
	assert before.payloads.len > 0
	close(mut b) or { panic(err.msg()) }
	assert try_solo_compact(mut a) == true
	after := wal.read_records(dir) or { panic(err.msg()) }
	assert after.payloads.len == 0
	out := exec_text(mut a, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'Ada'
	_ = exec_text(mut a, prog([
		'DATA.INSERT INTO users/',
		'\tid /i64/ = 2/',
		'\tname /str/ = "Bo"/',
		'DATA/',
	]))
	close(mut a) or { panic(err.msg()) }
	mut s := open(dir) or { panic(err.msg()) }
	out2 := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out2[0].rows.len == 2
	close(mut s) or { panic(err.msg()) }
}

fn test_solo_compact_removes_stale_presence() {
	dir := fresh_dir('vdb_lifecycle_stale_presence')
	mut a := open_shared(dir) or { panic(err.msg()) }
	_ = exec_text(mut a, create_and_insert())
	stale := os.join_path(dir, 'data.presence.999-dead')
	os.write_file(stale, '') or { panic(err.msg()) }
	assert try_solo_compact(mut a) == true
	assert os.exists(stale) == false
	close(mut a) or { panic(err.msg()) }
}

fn concurrent_query_worker(s &Session, queries int, done chan bool) {
	mut sess := unsafe { *s }
	for q := 0; q < queries; q++ {
		id := (q % 100) + 1
		out := execute_text(mut sess, 'DATA.QUERY name FROM users WHERE id /i64/ == ${id}/') or {
			done <- false
			return
		}
		if out[0].rows.len != 1 || out[0].rows[0][0].string_value != 'user-${id}' {
			done <- false
			return
		}
	}
	done <- true
}

fn concurrent_insert_worker(s &Session, done chan bool) {
	mut sess := unsafe { *s }
	for id := 101; id <= 150; id++ {
		execute_text(mut sess, 'DATA.INSERT INTO users/\n\tid /i64/ = ${id}/\n\tname /str/ = "user-${id}"/\nDATA/') or {
			done <- false
			return
		}
	}
	done <- true
}

fn test_concurrent_reads_and_writes() {
	dir := fresh_dir('vdb_lifecycle_concurrent')
	mut s := open(dir) or { panic(err.msg()) }
	_ = exec_text(mut s, 'TABLE.CREATE users/\n\tid /i64//\n\tname /str//\nTABLE/')
	for id := 1; id <= 100; id++ {
		_ = exec_text(mut s, 'DATA.INSERT INTO users/\n\tid /i64/ = ${id}/\n\tname /str/ = "user-${id}"/\nDATA/')
	}
	_ = exec_text(mut s, 'INDEX.CREATE users_id ON users (id)/')
	done := chan bool{cap: 16}
	for w := 0; w < 8; w++ {
		go concurrent_query_worker(&s, 200, done)
	}
	go concurrent_insert_worker(&s, done)
	for r := 0; r < 9; r++ {
		ok := <-done
		assert ok
	}
	out := exec_text(mut s, 'DATA.QUERY name FROM users/')
	assert out[0].rows.len == 150
	close(mut s) or { panic(err.msg()) }
}
