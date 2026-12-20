module storage

import memory
import os

fn test_page_cache_put_get_flush_roundtrip() {
	path := os.join_path(os.temp_dir(), 'vdb_page_cache_roundtrip.dat')
	os.rm(path) or {}
	mut cache := new_page_cache(path, 4)
	cache.put(0, 'hello'.bytes()) or { panic(err.msg()) }
	cache.put(1, 'world'.bytes()) or { panic(err.msg()) }
	assert cache.get(0) or { panic(err.msg()) }.bytestr() == 'hello'
	cache.flush() or { panic(err.msg()) }
	mut reader := new_page_cache(path, 4)
	assert reader.get(1) or { panic(err.msg()) }.bytestr() == 'world'
	assert reader.get(0) or { panic(err.msg()) }.bytestr() == 'hello'
	stats := reader.stats()
	assert stats.misses == 2
	assert stats.hits == 0
}

fn test_page_cache_eviction_flushes_dirty() {
	path := os.join_path(os.temp_dir(), 'vdb_page_cache_evict.dat')
	os.rm(path) or {}
	mut cache := new_page_cache(path, 2)
	cache.put(0, 'aa'.bytes()) or { panic(err.msg()) }
	cache.put(1, 'bb'.bytes()) or { panic(err.msg()) }
	cache.put(2, 'cc'.bytes()) or { panic(err.msg()) }
	assert cache.stats().evictions == 1
	assert cache.get(0) or { panic(err.msg()) }.bytestr() == 'aa'
	assert cache.get(2) or { panic(err.msg()) }.bytestr() == 'cc'
	stats := cache.stats()
	assert stats.hits == 1
	assert stats.misses == 1
	cache.flush() or { panic(err.msg()) }
	mut reader := new_page_cache(path, 4)
	assert reader.get(1) or { panic(err.msg()) }.bytestr() == 'bb'
}

fn test_page_cache_rejects_oversize() {
	path := os.join_path(os.temp_dir(), 'vdb_page_cache_oversize.dat')
	mut cache := new_page_cache(path, 2)
	big := 'x'.repeat(page_capacity + 1).bytes()
	cache.put(0, big) or {
		assert err.msg().contains('exceeds page capacity')
		return
	}
	assert false
}

fn test_page_cache_detects_corruption() {
	path := os.join_path(os.temp_dir(), 'vdb_page_cache_corrupt.dat')
	os.rm(path) or {}
	mut cache := new_page_cache(path, 2)
	cache.put(0, 'hello'.bytes()) or { panic(err.msg()) }
	cache.flush() or { panic(err.msg()) }
	mut data := os.read_bytes(path) or { panic(err.msg()) }
	data[memory.page_header_len] = data[memory.page_header_len] ^ u8(0xff)
	os.write_bytes(path, data) or { panic(err.msg()) }
	mut reader := new_page_cache(path, 2)
	reader.get(0) or {
		assert err.msg().contains('checksum mismatch')
		return
	}
	assert false
}
