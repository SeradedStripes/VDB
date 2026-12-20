module concurrency

import os
import sync

fn test_registry_acquire_release() {
	mut registry := new_registry()
	assert registry.try_acquire('db1') == true
	assert registry.try_acquire('db1') == false
	assert registry.is_open('db1') == true
	assert registry.try_acquire('db2') == true
	registry.release('db1')
	assert registry.is_open('db1') == false
	assert registry.try_acquire('db1') == true
}

fn acquire_worker(reg &DirRegistry, dir string, results chan bool) {
	results <- reg.try_acquire(dir)
}

fn test_concurrent_acquire_only_one_wins() {
	mut registry := new_registry()
	results := chan bool{cap: 16}
	for i := 0; i < 16; i++ {
		go acquire_worker(registry, 'db1', results)
	}
	mut wins := 0
	for i := 0; i < 16; i++ {
		got := <-results
		if got {
			wins++
		}
	}
	assert wins == 1
}

pub struct Counter {
pub mut:
	n  int
	mu &sync.Mutex
}

fn count_worker(mut c &Counter, done chan bool) {
	for i := 0; i < 250; i++ {
		c.mu.lock()
		c.n++
		c.mu.unlock()
	}
	done <- true
}

fn test_mutex_serializes_counter() {
	mut counter := Counter{
		n:  0
		mu: sync.new_mutex()
	}
	done := chan bool{cap: 8}
	for i := 0; i < 8; i++ {
		go count_worker(mut &counter, done)
	}
	for i := 0; i < 8; i++ {
		_ = <-done
	}
	assert counter.n == 2000
}

fn test_file_guard_exclusive_conflicts() {
	dir := os.join_path(os.temp_dir(), 'vdb_fileguard_excl')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, mode: 0o700) or { panic(err.msg()) }
	path := os.join_path(dir, 'x.lock')
	mut first := acquire_file_lock(path, true, 0) or { panic(err.msg()) }
	acquire_file_lock(path, true, 0) or {
		assert err.msg().contains('held')
		release_file_lock(mut first)
		mut again := acquire_file_lock(path, true, 0) or { panic(err.msg()) }
		release_file_lock(mut again)
		return
	}
	assert false
}

fn test_file_guard_shared_coexists_and_blocks_exclusive() {
	dir := os.join_path(os.temp_dir(), 'vdb_fileguard_shared')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, mode: 0o700) or { panic(err.msg()) }
	path := os.join_path(dir, 'x.lock')
	mut a := acquire_file_lock(path, false, 0) or { panic(err.msg()) }
	mut b := acquire_file_lock(path, false, 0) or { panic(err.msg()) }
	acquire_file_lock(path, true, 0) or {
		assert err.msg().contains('held')
		release_file_lock(mut a)
		release_file_lock(mut b)
		return
	}
	assert false
}

fn test_file_guard_wait_timeout() {
	dir := os.join_path(os.temp_dir(), 'vdb_fileguard_wait')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, mode: 0o700) or { panic(err.msg()) }
	path := os.join_path(dir, 'x.lock')
	mut held := acquire_file_lock(path, true, 0) or { panic(err.msg()) }
	acquire_file_lock(path, true, 150) or {
		assert err.msg().contains('timed out')
		release_file_lock(mut held)
		return
	}
	assert false
}
