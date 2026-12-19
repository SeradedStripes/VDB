module concurrency

import sync

// Creates a mutex for guarding shared mutable state.
// Callers hold the returned pointer and share it between goroutines.
pub fn new_mutex() &sync.Mutex {
	return sync.new_mutex()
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
