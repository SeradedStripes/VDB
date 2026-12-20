module storage

import os

// The fixed physical page size in bytes.
pub const page_size = 4096

const page_header_len = 16
const page_capacity = page_size - page_header_len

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
pub struct PageCache {
pub mut:
	path      string
	capacity  int
	pages     map[int][]u8
	order     []int
	dirty     map[int]bool
	hits      int
	misses    int
	evictions int
}

// Creates an empty page cache over a backing file path.
pub fn new_page_cache(path string, capacity int) &PageCache {
	mut cap := capacity
	if cap < 1 {
		cap = 1
	}
	return &PageCache{
		path:     path
		capacity: cap
		pages:    map[int][]u8{}
		order:    []int{}
		dirty:    map[int]bool{}
	}
}

fn (mut c PageCache) touch(idx int) {
	mut kept := []int{}
	for existing in c.order {
		if existing != idx {
			kept << existing
		}
	}
	kept << idx
	c.order = kept.clone()
}

fn (mut c PageCache) write_page(idx int, data []u8) ! {
	mut buf := []u8{}
	append_u32_le(mut buf, u32(data.len))
	append_u64_le(mut buf, fnv1a64(data))
	append_u32_le(mut buf, u32(0))
	buf << data
	for buf.len < page_size {
		buf << u8(0)
	}
	mode := if os.exists(c.path) { 'r+' } else { 'ws' }
	mut f := os.open_file(c.path, mode)!
	f.write_to(u64(idx * page_size), buf)!
	f.flush()
	f.close()
}

fn (mut c PageCache) flush_page(idx int) ! {
	data := c.pages[idx] or { return }
	c.write_page(idx, data)!
	c.dirty.delete(idx)
}

fn (mut c PageCache) evict_if_needed() ! {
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

fn (c PageCache) read_page(idx int) ![]u8 {
	mut f := os.open_file(c.path, 'r')!
	raw := f.read_bytes_at(page_size, u64(idx * page_size))
	f.close()
	if raw.len < page_header_len {
		return error('corrupt snapshot: truncated page ${idx}')
	}
	data_len := read_u32_le(raw, 0)
	if int(data_len) > page_capacity {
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
pub fn (mut c PageCache) get(idx int) ![]u8 {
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

// Stores a page in the cache and marks it dirty.
pub fn (mut c PageCache) put(idx int, data []u8) ! {
	if data.len > page_capacity {
		return error('page cache: data exceeds page capacity on page ${idx}')
	}
	if idx !in c.pages {
		c.evict_if_needed()!
	}
	c.pages[idx] = data.clone()
	c.dirty[idx] = true
	c.touch(idx)
}

// Writes every dirty page to the backing file.
pub fn (mut c PageCache) flush() ! {
	mut keys := c.dirty.keys()
	keys.sort()
	for idx in keys {
		c.flush_page(idx)!
	}
}

// Returns access statistics for this cache.
pub fn (c PageCache) stats() CacheStats {
	return CacheStats{
		hits:      c.hits
		misses:    c.misses
		evictions: c.evictions
		pages:     c.pages.len
	}
}
