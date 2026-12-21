module wal

import compression
import concurrency
import os
import vdb

// The file name of the write-ahead log inside a database directory.
pub const wal_filename = vdb.wal_filename

// The file name of the lock serializing multi-writer WAL access.
pub const wal_lock_filename = 'data.wal.lock'

const record_header_len = 12

// The valid record prefix of a WAL file and its total size.
pub struct ReadResult {
pub:
	payloads    []string
	stored_lens []int
	valid_bytes int
	total_bytes int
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

// Appends one framed record to the WAL in a directory.
// Each record is a little-endian length, an FNV-1a checksum, and the payload bytes.
// The file is opened in append mode with synchronous writes before returning.
pub fn append(dir string, payload string) ! {
	os.mkdir_all(dir, mode: 0o700)!
	payload_bytes := compression.compress(payload.bytes())!
	mut buf := []u8{}
	append_u32_le(mut buf, u32(payload_bytes.len))
	append_u64_le(mut buf, fnv1a64(payload_bytes))
	buf << payload_bytes
	mut f := os.open_file(os.join_path(dir, wal_filename), 'as', 0o600)!
	f.write(buf)!
	f.flush()
	f.close()
}

// Reads the valid record prefix of the WAL in a directory.
// Reading stops at the first incomplete or checksum-mismatching record.
// A missing WAL file yields zero records.
pub fn read_records(dir string) !ReadResult {
	tail := read_tail(dir, 0)!
	return ReadResult{
		payloads:    tail.payloads
		stored_lens: tail.stored_lens
		valid_bytes: tail.valid_end
		total_bytes: tail.total
	}
}

// The records read from a WAL offset to the end of the valid prefix.
pub struct TailResult {
pub:
	payloads    []string
	stored_lens []int
	valid_end   int
	total       int
}

// Reads WAL records starting at a byte offset.
// Reading stops at the first incomplete or checksum-mismatching record.
// An offset beyond the file length is an error.
pub fn read_tail(dir string, offset int) !TailResult {
	path := os.join_path(dir, wal_filename)
	if !os.exists(path) {
		if offset > 0 {
			return error('wal cursor ${offset} is beyond the end of the wal')
		}
		return TailResult{
			payloads:    []string{}
			stored_lens: []int{}
			valid_end:   0
			total:       0
		}
	}
	data := os.read_bytes(path)!
	if offset > data.len {
		return error('wal cursor ${offset} is beyond the end of the wal')
	}
	mut payloads := []string{}
	mut stored_lens := []int{}
	mut pos := offset
	for pos < data.len {
		if data.len - pos < record_header_len {
			break
		}
		payload_len := read_u32_le(data, pos)
		if u64(payload_len) > u64(data.len - pos - record_header_len) {
			break
		}
		stored_checksum := read_u64_le(data, pos + 4)
		start := pos + record_header_len
		payload_bytes := data[start..start + int(payload_len)]
		if fnv1a64(payload_bytes) != stored_checksum {
			break
		}
		payloads << compression.decompress_if_compressed(payload_bytes)!.bytestr()
		stored_lens << int(payload_len)
		pos = start + int(payload_len)
	}
	return TailResult{
		payloads:    payloads
		stored_lens: stored_lens
		valid_end:   pos
		total:       data.len
	}
}

// Returns the byte offset just after the first n records.
pub fn (r ReadResult) offset_after(n int) int {
	mut offset := 0
	for i := 0; i < n && i < r.stored_lens.len; i++ {
		offset += record_header_len + r.stored_lens[i]
	}
	return offset
}

// A batch of WAL records read from an offset.
pub struct BatchResult {
pub:
	payloads []string
	start    int
	end      int
}

// Reads at most max_records records and max_bytes payload bytes starting at offset.
// The end offset covers exactly the returned records.
pub fn read_batch(dir string, offset int, max_records int, max_bytes int) !BatchResult {
	tail := read_tail(dir, offset)!
	mut payloads := []string{}
	mut end := offset
	mut total_bytes := 0
	for idx, payload in tail.payloads {
		if payloads.len >= max_records || total_bytes + payload.len > max_bytes {
			break
		}
		total_bytes += payload.len
		end += record_header_len + tail.stored_lens[idx]
		payloads << payload
	}
	return BatchResult{
		payloads: payloads
		start:    offset
		end:      end
	}
}

// Acquires the exclusive multi-writer lock over the shared WAL.
// The lock waits up to one minute.
pub fn lock(dir string) !&concurrency.FileGuard {
	os.mkdir_all(dir, mode: 0o700)!
	return concurrency.acquire_file_lock(os.join_path(dir, wal_lock_filename), true, 60000)
}

// Releases a lock obtained from lock.
pub fn unlock(mut guard &concurrency.FileGuard) {
	concurrency.release_file_lock(mut guard)
}

// Truncates the WAL in a directory to the given valid byte length.
// The valid prefix is rewritten because os.truncate zeroes content while resizing.
// A missing WAL file is left missing.
pub fn truncate(dir string, valid_bytes int) ! {
	path := os.join_path(dir, wal_filename)
	if !os.exists(path) {
		return
	}
	data := os.read_bytes(path)!
	if valid_bytes >= data.len {
		return
	}
	os.write_bytes(path, data[..valid_bytes])!
}

// Clears the WAL in a directory by rewriting it as an empty file.
// A missing WAL file is left missing.
pub fn clear(dir string) ! {
	path := os.join_path(dir, wal_filename)
	if !os.exists(path) {
		return
	}
	os.write_bytes(path, []u8{})!
}

// Returns the WAL file size in bytes, or 0 when the file does not exist.
pub fn file_size(dir string) u64 {
	path := os.join_path(dir, wal_filename)
	if !os.exists(path) {
		return 0
	}
	return os.file_size(path)
}
