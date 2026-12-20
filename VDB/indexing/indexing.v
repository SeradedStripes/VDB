module indexing

import types

// A hash index mapping encoded column values to stable row ids.
pub struct HashIndex {
pub:
	name   string
	table  string
	column string
pub mut:
	entries map[string][]i64
}

// Creates an empty hash index.
pub fn new_hash_index(name string, table string, column string) HashIndex {
	return HashIndex{
		name:    name
		table:   table
		column:  column
		entries: map[string][]i64{}
	}
}

fn encode_key(value types.Value) string {
	return types.encode(value)
}

// Builds a hash index over existing rows in row order.
pub fn build(name string, table string, column string, column_idx int, rows [][]types.Value, row_ids []i64) HashIndex {
	mut index := new_hash_index(name, table, column)
	for ri, row in rows {
		if column_idx < 0 || column_idx >= row.len {
			continue
		}
		if ri >= row_ids.len {
			continue
		}
		index.add(row_ids[ri], row[column_idx])
	}
	return index
}

// Adds one row id to the bucket for a value.
pub fn (mut h HashIndex) add(row_id i64, value types.Value) {
	key := encode_key(value)
	mut bucket := h.entries[key] or { []i64{} }
	bucket << row_id
	h.entries[key] = bucket.clone()
}

// Removes one row id from the bucket for a value.
pub fn (mut h HashIndex) remove(row_id i64, value types.Value) {
	key := encode_key(value)
	existing := h.entries[key] or { return }
	mut kept := []i64{}
	for id in existing {
		if id != row_id {
			kept << id
		}
	}
	if kept.len == 0 {
		h.entries.delete(key)
	} else {
		h.entries[key] = kept.clone()
	}
}

// Returns the row ids indexed for a value in insertion order.
pub fn (h HashIndex) lookup(value types.Value) []i64 {
	bucket := h.entries[encode_key(value)] or { return []i64{} }
	return bucket.clone()
}

// Returns the total number of indexed row references.
pub fn (h HashIndex) len() int {
	mut total := 0
	for bucket in h.entries.values() {
		total += bucket.len
	}
	return total
}

// Deep-copies the index so later mutations do not share buckets.
pub fn (h HashIndex) clone() HashIndex {
	mut entries := map[string][]i64{}
	for key, bucket in h.entries {
		entries[key] = bucket.clone()
	}
	return HashIndex{
		name:    h.name
		table:   h.table
		column:  h.column
		entries: entries
	}
}
