module planner

import memory
import os
import types

const rowstore_magic = 'VDBR'
const rowstore_version = u32(1)
const rowstore_header_len = 16
const rowstore_live = u8(1)
const rowstore_deleted = u8(2)

// One row located in a row store.
pub struct LocatedRow {
pub:
	row_id i64
	values []types.Value
}

struct RowLocation {
pub mut:
	row_id   i64
	page_idx int
	offset   int
	len      int
	live     bool
}

// Paged record storage for one table.
// Records are length-prefixed typed values packed into buffer pool pages.
// Deletes leave tombstone records that scans skip.
pub struct RowStore {
pub mut:
	path          string
	pool          &memory.BufferPool
	table         string
	locations     []RowLocation
	location_map  map[i64]int
	live_count    int
	deleted_count int
	next_row_id   i64
	last_page_idx int
	last_chunk    []u8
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

fn write_u64_le_at(mut data []u8, offset int, v u64) {
	for i := 0; i < 8; i++ {
		data[offset + i] = u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn parse_row_id(text string) !i64 {
	if text.len == 0 {
		return error('corrupt row store: empty row id')
	}
	mut acc := i64(0)
	for i := 0; i < text.len; i++ {
		b := text[i]
		if b < `0` || b > `9` {
			return error('corrupt row store: invalid row id ${text}')
		}
		d := i64(b - `0`)
		if acc > (9223372036854775807 - d) / 10 {
			return error('corrupt row store: row id out of range')
		}
		acc = acc * 10 + d
	}
	return acc
}

fn header_bytes(next_row_id i64) []u8 {
	mut buf := []u8{}
	for b in rowstore_magic.bytes() {
		buf << b
	}
	append_u32_le(mut buf, rowstore_version)
	append_u64_le(mut buf, u64(next_row_id))
	return buf
}

fn encode_row(row_id i64, values []types.Value) string {
	mut out := '${row_id}'
	for value in values {
		out += ' ${types.encode(value)}'
	}
	return out
}

fn decode_row(text string) !LocatedRow {
	parts := types.split_values(text)
	if parts.len == 0 {
		return error('corrupt row store: empty record')
	}
	row_id := parse_row_id(parts[0])!
	mut values := []types.Value{}
	for idx := 1; idx < parts.len; idx++ {
		values << types.decode(parts[idx])!
	}
	return LocatedRow{
		row_id: row_id
		values: values
	}
}

fn new_store_shell(dir string, table string) &RowStore {
	path := if dir.len > 0 { os.join_path(dir, '${table}.rows') } else { '' }
	pool := if path.len > 0 {
		memory.new_pool(path, 16, memory.default_page_size)
	} else {
		memory.new_memory_pool(0, memory.default_page_size)
	}
	return &RowStore{
		path:          path
		pool:          pool
		table:         table
		locations:     []RowLocation{}
		location_map:  map[i64]int{}
		next_row_id:   i64(1)
		last_page_idx: 0
		last_chunk:    []u8{}
	}
}

// Creates a fresh row store, truncating any existing file for the table.
pub fn new_row_store(dir string, table string) !&RowStore {
	mut store := new_store_shell(dir, table)
	if store.path.len > 0 {
		os.mkdir_all(dir, mode: 0o700)!
		mut trunc := os.open_file(store.path, 'w', 0o600)!
		trunc.close()
	}
	store.last_chunk = header_bytes(1).clone()
	store.pool.put(0, store.last_chunk)!
	store.pool.flush()!
	return store
}

// Opens an existing row store file and rebuilds its in-memory index.
pub fn open_row_store(dir string, table string) !&RowStore {
	mut store := new_store_shell(dir, table)
	if store.path.len == 0 || !os.exists(store.path) || store.pool.page_count() == 0 {
		store.last_chunk = header_bytes(1).clone()
		store.pool.put(0, store.last_chunk)!
		return store
	}
	store.load_existing()!
	return store
}

fn (mut s RowStore) load_existing() ! {
	page_count := s.pool.page_count()
	mut header_next := i64(1)
	for idx := 0; idx < page_count; idx++ {
		chunk := s.pool.get(idx)!
		mut offset := 0
		if idx == 0 {
			if chunk.len < rowstore_header_len {
				return error('corrupt row store: truncated header')
			}
			for i := 0; i < 4; i++ {
				if chunk[i] != rowstore_magic.bytes()[i] {
					return error('corrupt row store: bad magic')
				}
			}
			if read_u32_le(chunk, 4) != rowstore_version {
				return error('corrupt row store: unsupported version')
			}
			header_next = i64(read_u64_le(chunk, 8))
			offset = rowstore_header_len
		}
		for offset < chunk.len {
			if offset + 5 > chunk.len {
				return error('corrupt row store: truncated record')
			}
			kind := chunk[offset]
			rec_len := int(read_u32_le(chunk, offset + 1))
			if rec_len < 0 || offset + 5 + rec_len > chunk.len {
				return error('corrupt row store: truncated record payload')
			}
			if kind == rowstore_live {
				payload := chunk[offset + 5..offset + 5 + rec_len].bytestr()
				located := decode_row(payload)!
				s.location_map[located.row_id] = s.locations.len
				s.locations << RowLocation{
					row_id:   located.row_id
					page_idx: idx
					offset:   offset
					len:      5 + rec_len
					live:     true
				}
				s.live_count++
				if located.row_id + 1 > s.next_row_id {
					s.next_row_id = located.row_id + 1
				}
			} else if kind != rowstore_deleted {
				return error('corrupt row store: unknown record kind ${kind}')
			}
			offset += 5 + rec_len
		}
		if idx == page_count - 1 {
			s.last_page_idx = idx
			s.last_chunk = chunk.clone()
		}
	}
	if header_next > s.next_row_id {
		s.next_row_id = header_next
	}
	if s.next_row_id < 1 {
		s.next_row_id = i64(1)
	}
}

fn (mut s RowStore) update_header() ! {
	if s.last_page_idx == 0 {
		write_u64_le_at(mut s.last_chunk, 8, u64(s.next_row_id))
		s.pool.put(0, s.last_chunk)!
		return
	}
	mut header := s.pool.get(0)!
	write_u64_le_at(mut header, 8, u64(s.next_row_id))
	s.pool.put(0, header)!
}

fn (mut s RowStore) append_record(row_id i64, values []types.Value) !RowLocation {
	return s.append_record_inner(row_id, values, true)!
}

fn (mut s RowStore) append_record_inner(row_id i64, values []types.Value, update_header bool) !RowLocation {
	payload := encode_row(row_id, values).bytes()
	total_len := 5 + payload.len
	if total_len > s.pool.chunk_capacity {
		return error('row too large for page in table ${s.table}')
	}
	if s.last_chunk.len + total_len > s.pool.chunk_capacity {
		s.last_page_idx++
		s.last_chunk = []u8{}
	}
	location := RowLocation{
		row_id:   row_id
		page_idx: s.last_page_idx
		offset:   s.last_chunk.len
		len:      total_len
		live:     true
	}
	s.last_chunk << rowstore_live
	append_u32_le(mut s.last_chunk, u32(payload.len))
	s.last_chunk << payload
	s.location_map[row_id] = s.locations.len
	s.locations << location
	s.live_count++
	if update_header {
		s.update_header()!
	}
	s.pool.put_shared(s.last_page_idx, s.last_chunk)!
	return location
}

fn (mut s RowStore) find_location(row_id i64) int {
	return s.location_map[row_id] or { return -1 }
}

// Appends a row and returns its newly assigned row id.
pub fn (mut s RowStore) append(values []types.Value) !i64 {
	row_id := s.next_row_id
	s.next_row_id++
	s.append_record(row_id, values)!
	return row_id
}

// Appends a row with a caller-assigned row id without rewriting the header or flushing per row.
// Bulk callers update the header and flush once after the last append.
pub fn (mut s RowStore) append_bulk(row_id i64, values []types.Value) ! {
	s.append_record_inner(row_id, values, false)!
	if row_id + 1 > s.next_row_id {
		s.next_row_id = row_id + 1
	}
}

// Returns one row by id.
pub fn (mut s RowStore) get(row_id i64) ![]types.Value {
	idx := s.find_location(row_id)
	if idx < 0 {
		return error('unknown row id ${row_id} in table ${s.table}')
	}
	loc := s.locations[idx]
	chunk := s.pool.get_shared(loc.page_idx)!
	payload := chunk[loc.offset + 5..loc.offset + loc.len].bytestr()
	located := decode_row(payload)!
	return located.values.clone()
}

// Returns every live row in insertion order.
pub fn (mut s RowStore) scan_all() ![]LocatedRow {
	mut rows := []LocatedRow{}
	mut cursor := s.cursor()
	for {
		has_more, row := cursor.next()!
		if !has_more {
			break
		}
		rows << row
	}
	return rows
}

// Updates one row, overwriting in place when the encoded size is unchanged.
pub fn (mut s RowStore) update(row_id i64, values []types.Value) ! {
	idx := s.find_location(row_id)
	if idx < 0 {
		return error('unknown row id ${row_id} in table ${s.table}')
	}
	loc := s.locations[idx]
	payload := encode_row(row_id, values).bytes()
	new_len := 5 + payload.len
	if new_len == loc.len {
		mut chunk := s.pool.get(loc.page_idx)!
		for j, b in payload {
			chunk[loc.offset + 5 + j] = b
		}
		s.pool.put(loc.page_idx, chunk)!
		if loc.page_idx == s.last_page_idx {
			s.last_chunk = chunk.clone()
		}
		return
	}
	mut old_chunk := s.pool.get(loc.page_idx)!
	old_chunk[loc.offset] = rowstore_deleted
	s.pool.put(loc.page_idx, old_chunk)!
	if loc.page_idx == s.last_page_idx {
		s.last_chunk = old_chunk.clone()
	}
	new_loc := s.append_record(row_id, values)!
	s.locations[idx] = new_loc
	s.locations = s.locations[..s.locations.len - 1].clone()
	s.live_count--
	s.location_map[row_id] = idx
}

// Rebuilds the location index without tombstone slots once they dominate it.
fn (mut s RowStore) maybe_compact_locations() {
	if s.locations.len < 1024 || s.deleted_count * 2 <= s.locations.len {
		return
	}
	mut kept := []RowLocation{}
	for existing in s.locations {
		if existing.live {
			kept << existing
		}
	}
	s.locations = kept.clone()
	mut rebuilt := map[i64]int{}
	for i, existing in s.locations {
		rebuilt[existing.row_id] = i
	}
	s.location_map = rebuilt
	s.deleted_count = 0
}

// Deletes one row by tombstoning its record and its location slot.
pub fn (mut s RowStore) delete(row_id i64) ! {
	idx := s.find_location(row_id)
	if idx < 0 {
		return error('unknown row id ${row_id} in table ${s.table}')
	}
	loc := s.locations[idx]
	mut chunk := s.pool.get(loc.page_idx)!
	chunk[loc.offset] = rowstore_deleted
	s.pool.put(loc.page_idx, chunk)!
	if loc.page_idx == s.last_page_idx {
		s.last_chunk = chunk.clone()
	}
	mut slot := s.locations[idx]
	slot.live = false
	s.locations[idx] = slot
	s.location_map.delete(row_id)
	s.live_count--
	s.deleted_count++
	s.maybe_compact_locations()
}

// Flushes all dirty pages to the backing file when one exists.
pub fn (mut s RowStore) sync() ! {
	s.pool.flush()!
}

// Deep-copies this store into a new memory-only store with identical rows and ids.
pub fn (s RowStore) clone_store() !&RowStore {
	mut cloned := new_store_shell('', s.table)
	cloned.last_chunk = header_bytes(1).clone()
	cloned.pool.put(0, cloned.last_chunk)!
	mut source := s
	mut cursor := source.cursor()
	for {
		has_more, row := cursor.next()!
		if !has_more {
			break
		}
		cloned.append_bulk(row.row_id, row.values)!
	}
	cloned.next_row_id = s.next_row_id
	cloned.update_header()!
	cloned.pool.flush()!
	return cloned
}

// A forward cursor over the live rows of a row store.
// Only the current page chunk is held, so scans stream page by page.
pub struct RowCursor {
mut:
	store         &RowStore
	pos           int
	last_page_idx int = -1
	last_chunk    []u8
}

// Creates a cursor positioned at the first live row.
pub fn (mut s RowStore) cursor() &RowCursor {
	return &RowCursor{
		store:         s
		pos:           0
		last_page_idx: -1
	}
}

// Advances the cursor.
// Returns false once every live row has been yielded.
pub fn (mut c RowCursor) next() !(bool, LocatedRow) {
	for c.pos < c.store.locations.len && !c.store.locations[c.pos].live {
		c.pos++
	}
	if c.pos >= c.store.locations.len {
		return false, LocatedRow{
			row_id: i64(0)
			values: []types.Value{}
		}
	}
	loc := c.store.locations[c.pos]
	c.pos++
	if loc.page_idx != c.last_page_idx {
		c.last_chunk = c.store.pool.get_shared(loc.page_idx)!
		c.last_page_idx = loc.page_idx
	}
	payload := c.last_chunk[loc.offset + 5..loc.offset + loc.len].bytestr()
	decoded := decode_row(payload)!
	return true, decoded
}

// Returns only the rows whose ids appear in the given list.
// The id list is sorted and matched in one pass over the location index.
pub fn (mut s RowStore) scan_ids(ids []i64) ![]LocatedRow {
	mut wanted := ids.clone()
	wanted.sort()
	mut found := []LocatedRow{}
	mut last_page_idx := -1
	mut last_chunk := []u8{}
	for id in wanted {
		loc_idx := s.location_map[id] or { continue }
		loc := s.locations[loc_idx]
		if loc.page_idx != last_page_idx {
			last_chunk = s.pool.get_shared(loc.page_idx)!
			last_page_idx = loc.page_idx
		}
		payload := last_chunk[loc.offset + 5..loc.offset + loc.len].bytestr()
		found << decode_row(payload)!
	}
	return found
}

// Returns the number of live rows without loading row data.
pub fn (s RowStore) row_count() int {
	return s.live_count
}
