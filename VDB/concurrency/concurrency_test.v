module concurrency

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
