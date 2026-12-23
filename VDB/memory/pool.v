module memory

import os
import sync

// The default physical page size in bytes.
pub const default_page_size = 4096

pub const page_header_len = 16

// The usable chunk capacity of a default-sized page.
pub const page_capacity = default_page_size - page_header_len

// Access statistics for a page cache.
pub struct CacheStats {
pub:
	hits      int
	misses    int
	evictions int
	pages     int
}

// An LRU cache of fixed-size snapshot pages backed by one file.
// Dirty pages are written back on eviction and on flush.
// Every public operation holds the pool lock, so concurrent readers are safe.
pub struct BufferPool {
pub mut:
	mu             &sync.Mutex = unsafe { nil }
	path           string
	capacity       int
	page_size      int
	chunk_capacity int
	max_page       int
	pages          map[int][]u8
	order          []int
	dirty          map[int]bool
	hits           int
	misses         int
	evictions      int
}

// Creates an empty page cache over a backing file path.
pub fn new_pool(path string, capacity int, page_size int) &BufferPool {
	mut cap := capacity
	if path.len == 0 && cap <= 0 {
		cap = 1000000000
	} else if cap < 1 {
		cap = 1
	}
	mut psize := page_size
	if psize <= page_header_len {
		psize = default_page_size
	}
	return &BufferPool{
		mu:             sync.new_mutex()
		path:           path
		capacity:       cap
		page_size:      psize
		chunk_capacity: psize - page_header_len
		pages:          map[int][]u8{}
		order:          []int{}
		dirty:          map[int]bool{}
	}
}

fn append_u32_le(mut buf []u8, v u32) {
	for i := 0; i < 4; i++ {
		buf << u8((v >> u32(i * 8)) & u32(0xff))
	}
}

fn append_u64_le(mut buf []u8, v u64) {
	for i := 0; i < 8; i++ {
		buf << u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn read_u32_le(data []u8, offset int) u32 {
	mut v := u32(0)
	for i := 0; i < 4; i++ {
		v |= u32(data[offset + i]) << u32(i * 8)
	}
	return v
}

fn read_u64_le(data []u8, offset int) u64 {
	mut v := u64(0)
	for i := 0; i < 8; i++ {
		v |= u64(data[offset + i]) << u64(i * 8)
	}
	return v
}

fn fnv1a64(data []u8) u64 {
	mut h := u64(0xcbf29ce484222325)
	for b in data {
		h ^= u64(b)
		h *= u64(0x100000001b3)
	}
	return h
}

fn (mut c BufferPool) touch(idx int) {
	for i, existing in c.order {
		if existing == idx {
			c.order.delete(i)
			break
		}
	}
	c.order << idx
}

fn (mut c BufferPool) write_page(idx int, data []u8) ! {
	mut buf := []u8{}
	append_u32_le(mut buf, u32(data.len))
	append_u64_le(mut buf, fnv1a64(data))
	append_u32_le(mut buf, u32(0))
	buf << data
	for buf.len < c.page_size {
		buf << u8(0)
	}
	mode := if os.exists(c.path) { 'r+' } else { 'ws' }
	mut f := os.open_file(c.path, mode, 0o600)!
	f.write_to(u64(idx * c.page_size), buf)!
	f.flush()
	f.close()
}

fn (mut c BufferPool) flush_page(idx int) ! {
	data := c.pages[idx] or { return }
	c.write_page(idx, data)!
	c.dirty.delete(idx)
}

fn (mut c BufferPool) evict_if_needed() ! {
	for c.pages.len >= c.capacity {
		if c.order.len == 0 {
			return
		}
		victim := c.order[0]
		if victim in c.dirty {
			c.flush_page(victim)!
		}
		c.pages.delete(victim)
		c.dirty.delete(victim)
		c.order = c.order[1..].clone()
		c.evictions++
	}
}

fn (c BufferPool) read_page(idx int) ![]u8 {
	mut f := os.open_file(c.path, 'r')!
	raw := f.read_bytes_at(c.page_size, u64(idx * c.page_size))
	f.close()
	if raw.len < page_header_len {
		return error('corrupt snapshot: truncated page ${idx}')
	}
	data_len := read_u32_le(raw, 0)
	if int(data_len) > c.chunk_capacity {
		return error('corrupt snapshot: invalid page length on page ${idx}')
	}
	stored_checksum := read_u64_le(raw, 4)
	chunk := raw[page_header_len..page_header_len + int(data_len)].clone()
	if fnv1a64(chunk) != stored_checksum {
		return error('corrupt snapshot: page checksum mismatch on page ${idx}')
	}
	return chunk
}

// Returns a copy of a page, loading it from the backing file on a cache miss.
pub fn (mut c BufferPool) get(idx int) ![]u8 {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if idx in c.pages {
		c.hits++
		c.touch(idx)
		data := c.pages[idx] or { return []u8{} }
		return data.clone()
	}
	c.misses++
	data := c.read_page(idx)!
	c.evict_if_needed()!
	c.pages[idx] = data.clone()
	c.touch(idx)
	return data
}

// Returns the stored page slice without copying it, loading it from the backing file on a cache miss.
// The caller must not mutate the returned slice.
// Concurrent readers may share the slice while no writer stores to the pool.
pub fn (mut c BufferPool) get_shared(idx int) ![]u8 {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if idx in c.pages {
		c.hits++
		c.touch(idx)
		return c.pages[idx] or { return []u8{} }
	}
	c.misses++
	data := c.read_page(idx)!
	c.evict_if_needed()!
	c.pages[idx] = data.clone()
	c.touch(idx)
	return c.pages[idx] or { return data }
}

// Stores a page in the cache and marks it dirty.
pub fn (mut c BufferPool) put(idx int, data []u8) ! {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if data.len > c.chunk_capacity {
		return error('page cache: data exceeds page capacity on page ${idx}')
	}
	if idx !in c.pages {
		c.evict_if_needed()!
	}
	c.pages[idx] = data.clone()
	if idx + 1 > c.max_page {
		c.max_page = idx + 1
	}
	c.dirty[idx] = true
	c.touch(idx)
}

// Stores a page without copying its data.
// The caller must not mutate the stored slice afterwards unless it stores it again.
pub fn (mut c BufferPool) put_shared(idx int, data []u8) ! {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if data.len > c.chunk_capacity {
		return error('page cache: data exceeds page capacity on page ${idx}')
	}
	if idx !in c.pages {
		c.evict_if_needed()!
	}
	c.pages[idx] = data
	if idx + 1 > c.max_page {
		c.max_page = idx + 1
	}
	c.dirty[idx] = true
	c.touch(idx)
}

// Writes every dirty page to the backing file.
pub fn (mut c BufferPool) flush() ! {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if c.path.len == 0 {
		return
	}
	mut keys := c.dirty.keys()
	keys.sort()
	for idx in keys {
		c.flush_page(idx)!
	}
}

// Returns access statistics for this cache.
pub fn (c BufferPool) stats() CacheStats {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return CacheStats{
		hits:      c.hits
		misses:    c.misses
		evictions: c.evictions
		pages:     c.pages.len
	}
}

// Creates a pool with no backing file. Evicted pages are discarded.
pub fn new_memory_pool(capacity int, page_size int) &BufferPool {
	return new_pool('', capacity, page_size)
}

// Returns the number of pages in the backing file, or the high-water mark for memory-only pools.
pub fn (c BufferPool) page_count() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if c.path.len == 0 {
		return c.max_page
	}
	if !os.exists(c.path) {
		return 0
	}
	return int(os.file_size(c.path)) / c.page_size
}
