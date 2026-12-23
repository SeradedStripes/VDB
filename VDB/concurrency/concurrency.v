module concurrency

import sync
import time

// Creates a mutex for guarding shared mutable state.
// Callers hold the returned pointer and share it between goroutines.
pub fn new_mutex() &sync.Mutex {
	return sync.new_mutex()
}

// Creates a reader-writer mutex for guarding shared mutable state.
// Readers hold the returned pointer and share it between goroutines.
pub fn new_rw_mutex() &sync.RwMutex {
	return sync.new_rwmutex()
}

// A thread-safe registry of directories owned by open sessions.
// One registry should be shared by every session in a process.
@[heap]
pub struct DirRegistry {
pub mut:
	mutex &sync.Mutex
	dirs  map[string]bool
}

// Creates an empty directory registry.
pub fn new_registry() &DirRegistry {
	return &DirRegistry{
		mutex: sync.new_mutex()
		dirs:  map[string]bool{}
	}
}

// Acquires a directory if it is not already registered.
// Returns false without registering when the directory is already taken.
pub fn (mut r DirRegistry) try_acquire(dir string) bool {
	r.mutex.lock()
	defer {
		r.mutex.unlock()
	}
	if dir in r.dirs {
		return false
	}
	r.dirs[dir] = true
	return true
}

// Releases a previously acquired directory.
pub fn (mut r DirRegistry) release(dir string) {
	r.mutex.lock()
	defer {
		r.mutex.unlock()
	}
	r.dirs.delete(dir)
}

// Reports whether a directory is currently registered.
pub fn (mut r DirRegistry) is_open(dir string) bool {
	r.mutex.lock()
	defer {
		r.mutex.unlock()
	}
	return dir in r.dirs
}

#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

fn C.open(path &char, flags int, ...int) int
fn C.flock(fd int, operation int) int
fn C.close(fd int) int

// A heap-allocated advisory file lock.
// Shared guards may coexist; an exclusive guard excludes every other guard.
// Locks are released when the guard is released or the process exits.
// This uses flock and is available on Unix targets only.
@[heap]
pub struct FileGuard {
pub mut:
	fd int = -1
}

// Acquires a shared or exclusive advisory lock on a file.
// The lock file is created when missing.
// A positive wait_ms retries until the lock is acquired or the wait expires.
// A zero wait_ms fails immediately when the lock is held elsewhere.
pub fn acquire_file_lock(path string, exclusive bool, wait_ms int) !&FileGuard {
	mut guard := &FileGuard{}
	guard.fd = C.open(&char(path.str), C.O_CREAT | C.O_RDWR, 0o600)
	if guard.fd < 0 {
		return error('cannot open lock file ${path}')
	}
	mut operation := C.LOCK_SH
	if exclusive {
		operation = C.LOCK_EX
	}
	operation |= C.LOCK_NB
	deadline := time.now().add(time.millisecond * wait_ms)
	for {
		if C.flock(guard.fd, operation) == 0 {
			return guard
		}
		if wait_ms <= 0 {
			C.close(guard.fd)
			return error('lock ${path} is held by another instance')
		}
		if time.now() > deadline {
			C.close(guard.fd)
			return error('timed out waiting for lock ${path}')
		}
		time.sleep(10 * time.millisecond)
	}
}

// Releases the lock and closes the underlying file descriptor.
pub fn release_file_lock(mut g &FileGuard) {
	if g.fd != -1 {
		C.close(g.fd)
		g.fd = -1
	}
}
