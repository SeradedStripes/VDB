module storage

import memory

// The fixed physical page size used by snapshot files.
pub const page_size = memory.default_page_size

const page_capacity = memory.page_capacity

// Backwards-compatible alias for the shared buffer pool.
pub type PageCache = memory.BufferPool

// Backwards-compatible alias for buffer pool statistics.
pub type CacheStats = memory.CacheStats

// Creates a snapshot page cache backed by a file.
pub fn new_page_cache(path string, capacity int) &PageCache {
	return memory.new_pool(path, capacity, memory.default_page_size)
}
