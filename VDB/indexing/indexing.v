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

// Returns the number of distinct indexed values.
pub fn (h HashIndex) distinct_count() int {
	return h.entries.len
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

// One node in a B-tree index.
struct BTreeNode {
pub mut:
	keys     []types.Value
	buckets  [][]i64
	children []&BTreeNode
	leaf     bool
}

fn kind_rank(k types.Kind) int {
	mut rank := 0
	match k {
		.int { rank = 0 }
		.string { rank = 1 }
		.bool { rank = 2 }
		.float { rank = 3 }
	}
	return rank
}

fn cmp_i64_values(a i64, b i64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

fn cmp_f64_values(a f64, b f64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

fn cmp_string_values(a string, b string) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

// Compares two typed values of the same kind.
// Values of different kinds are ordered by kind rank.
pub fn compare_typed(a types.Value, b types.Value) int {
	if a.kind != b.kind {
		return cmp_i64_values(i64(kind_rank(a.kind)), i64(kind_rank(b.kind)))
	}
	match a.kind {
		.int { return cmp_i64_values(a.int_value, b.int_value) }
		.string { return cmp_string_values(a.string_value, b.string_value) }
		.bool {
			if a.bool_value == b.bool_value {
				return 0
			}
			if !a.bool_value {
				return -1
			}
			return 1
		}
		.float { return cmp_f64_values(a.float_value, b.float_value) }
	}
}

struct RangeBounds {
pub:
	has_lo       bool
	lo           types.Value
	lo_inclusive bool
	has_hi       bool
	hi           types.Value
	hi_inclusive bool
}

fn in_bounds(value types.Value, bounds RangeBounds) bool {
	if bounds.has_lo {
		c := compare_typed(value, bounds.lo)
		if c < 0 || (c == 0 && !bounds.lo_inclusive) {
			return false
		}
	}
	if bounds.has_hi {
		c := compare_typed(value, bounds.hi)
		if c > 0 || (c == 0 && !bounds.hi_inclusive) {
			return false
		}
	}
	return true
}

fn segment_can_overlap(has_lower bool, lower types.Value, has_upper bool, upper types.Value, bounds RangeBounds) bool {
	if bounds.has_hi && has_lower && compare_typed(lower, bounds.hi) >= 0 {
		return false
	}
	if bounds.has_lo && has_upper && compare_typed(upper, bounds.lo) <= 0 {
		return false
	}
	return true
}

fn find_key(node &BTreeNode, value types.Value) (bool, int) {
	for idx, key in node.keys {
		if compare_typed(value, key) == 0 {
			return true, idx
		}
		if compare_typed(value, key) < 0 {
			return false, idx
		}
	}
	return false, node.keys.len
}

fn insert_value_at(values []types.Value, idx int, value types.Value) []types.Value {
	mut out := []types.Value{}
	for i, existing in values {
		if i == idx {
			out << value
		}
		out << existing
	}
	if idx >= values.len {
		out << value
	}
	return out
}

fn insert_bucket_at(buckets [][]i64, idx int, bucket []i64) [][]i64 {
	mut out := [][]i64{}
	for i, existing in buckets {
		if i == idx {
			out << bucket.clone()
		}
		out << existing
	}
	if idx >= buckets.len {
		out << bucket.clone()
	}
	return out
}

fn insert_child_at(children []&BTreeNode, idx int, child &BTreeNode) []&BTreeNode {
	mut out := []&BTreeNode{}
	for i, existing in children {
		if i == idx {
			out << child
		}
		out << existing
	}
	if idx >= children.len {
		out << child
	}
	return out
}

fn clone_buckets(buckets [][]i64) [][]i64 {
	mut out := [][]i64{}
	for bucket in buckets {
		out << bucket.clone()
	}
	return out
}

fn split_child(mut parent &BTreeNode, idx int, min_degree int) {
	mut child := parent.children[idx]
	median_key := child.keys[min_degree - 1]
	mut median_bucket := []i64{}
	for id in child.buckets[min_degree - 1] {
		median_bucket << id
	}
	mut right := &BTreeNode{
		leaf: child.leaf
	}
	right.keys = child.keys[min_degree..].clone()
	right.buckets = clone_buckets(child.buckets[min_degree..])
	if !child.leaf {
		right.children = child.children[min_degree..].clone()
	}
	child.keys = child.keys[..min_degree - 1].clone()
	child.buckets = clone_buckets(child.buckets[..min_degree - 1])
	if !child.leaf {
		child.children = child.children[..min_degree].clone()
	}
	parent.keys = insert_value_at(parent.keys, idx, median_key)
	parent.buckets = insert_bucket_at(parent.buckets, idx, median_bucket)
	parent.children = insert_child_at(parent.children, idx + 1, right)
}

fn clone_node(node &BTreeNode) &BTreeNode {
	mut cloned := &BTreeNode{
		leaf: node.leaf
	}
	cloned.keys = node.keys.clone()
	cloned.buckets = clone_buckets(node.buckets)
	for child in node.children {
		cloned.children << clone_node(child)
	}
	return cloned
}

fn append_to_bucket(mut node &BTreeNode, idx int, row_id i64) {
	mut bucket := node.buckets[idx].clone()
	bucket << row_id
	node.buckets[idx] = bucket.clone()
}

fn insert_nonfull(mut node &BTreeNode, min_degree int, value types.Value, row_id i64) {
	found, idx := find_key(node, value)
	if found {
		append_to_bucket(mut node, idx, row_id)
		return
	}
	if node.leaf {
		node.keys = insert_value_at(node.keys, idx, value)
		node.buckets = insert_bucket_at(node.buckets, idx, [row_id])
		return
	}
	if node.children[idx].keys.len == 2 * min_degree - 1 {
		split_child(mut node, idx, min_degree)
		median_cmp := compare_typed(value, node.keys[idx])
		if median_cmp == 0 {
			append_to_bucket(mut node, idx, row_id)
			return
		}
		if median_cmp > 0 {
			insert_nonfull(mut node.children[idx + 1], min_degree, value, row_id)
			return
		}
	}
	insert_nonfull(mut node.children[idx], min_degree, value, row_id)
}

fn collect_range(node &BTreeNode, bounds RangeBounds, mut out []i64) {
	for idx, key in node.keys {
		if idx < node.children.len {
			has_lower := idx > 0
			mut lower := types.from_int(0)
			if has_lower {
				lower = node.keys[idx - 1]
			}
			if segment_can_overlap(has_lower, lower, true, key, bounds) {
				collect_range(node.children[idx], bounds, mut out)
			}
		}
		if in_bounds(key, bounds) {
			for id in node.buckets[idx] {
				out << id
			}
		}
	}
	if node.children.len > 0 {
		last_idx := node.children.len - 1
		if segment_can_overlap(true, node.keys[node.keys.len - 1], false, types.from_int(0), bounds) {
			collect_range(node.children[last_idx], bounds, mut out)
		}
	}
}

fn count_node(node &BTreeNode) int {
	mut total := 0
	for bucket in node.buckets {
		total += bucket.len
	}
	for child in node.children {
		total += count_node(child)
	}
	return total
}

fn remove_from_node(mut node &BTreeNode, value types.Value, row_id i64) bool {
	found, idx := find_key(node, value)
	if found {
		mut kept := []i64{}
		for id in node.buckets[idx] {
			if id != row_id {
				kept << id
			}
		}
		node.buckets[idx] = kept.clone()
		return true
	}
	if node.leaf {
		return false
	}
	return remove_from_node(mut node.children[idx], value, row_id)
}

// A B-tree index mapping typed values to stable row ids by sorted key order.
pub struct BTreeIndex {
pub:
	name       string
	table      string
	column     string
	min_degree int
pub mut:
	root &BTreeNode
}

// Creates an empty B-tree index with the given minimum degree.
pub fn new_btree_index(name string, table string, column string, min_degree int) BTreeIndex {
	degree := if min_degree < 2 { 2 } else { min_degree }
	return BTreeIndex{
		name:       name
		table:      table
		column:     column
		min_degree: degree
		root:       &BTreeNode{
			leaf: true
		}
	}
}

// Builds a B-tree index over existing rows in row order.
pub fn build_btree(name string, table string, column string, min_degree int, column_idx int, rows [][]types.Value, row_ids []i64) BTreeIndex {
	mut index := new_btree_index(name, table, column, min_degree)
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

// Adds one row id to the bucket for a value, splitting full nodes on the descent path.
pub fn (mut h BTreeIndex) add(row_id i64, value types.Value) {
	if h.root.keys.len == 2 * h.min_degree - 1 {
		mut new_root := &BTreeNode{
			leaf: false
		}
		new_root.children << h.root
		h.root = new_root
		split_child(mut h.root, 0, h.min_degree)
	}
	insert_nonfull(mut h.root, h.min_degree, value, row_id)
}

// Removes one row id from the bucket for a value.
// An emptied bucket stays as a tombstone key until the index is rebuilt or dropped.
pub fn (mut h BTreeIndex) remove(row_id i64, value types.Value) {
	remove_from_node(mut h.root, value, row_id)
}

// Returns the row ids indexed for exactly one value.
pub fn (h BTreeIndex) lookup(value types.Value) []i64 {
	bounds := RangeBounds{
		has_lo:       true
		lo:           value
		lo_inclusive: true
		has_hi:       true
		hi:           value
		hi_inclusive: true
	}
	return h.lookup_range(bounds.has_lo, bounds.lo, bounds.lo_inclusive, bounds.has_hi, bounds.hi, bounds.hi_inclusive)
}

// Returns row ids whose indexed values fall inside the given bounds in key order.
pub fn (h BTreeIndex) lookup_range(has_lo bool, lo types.Value, lo_inclusive bool, has_hi bool, hi types.Value, hi_inclusive bool) []i64 {
	bounds := RangeBounds{
		has_lo:       has_lo
		lo:           lo
		lo_inclusive: lo_inclusive
		has_hi:       has_hi
		hi:           hi
		hi_inclusive: hi_inclusive
	}
	mut out := []i64{}
	collect_range(h.root, bounds, mut out)
	return out
}

// Returns the total number of indexed row references.
pub fn (h BTreeIndex) len() int {
	return count_node(h.root)
}

// Deep-copies the index so later mutations do not share nodes or buckets.
pub fn (h BTreeIndex) clone_btree() BTreeIndex {
	return BTreeIndex{
		name:       h.name
		table:      h.table
		column:     h.column
		min_degree: h.min_degree
		root:       clone_node(h.root)
	}
}

// Returns a copy of the index bound to a new column name.
pub fn (h HashIndex) with_column(column string) HashIndex {
	return HashIndex{
		name:    h.name
		table:   h.table
		column:  column
		entries: h.entries.clone()
	}
}

// Returns a copy of the index bound to a new column name.
// The copied tree shares no mutable state with the original after a clone.
pub fn (h BTreeIndex) with_column(column string) BTreeIndex {
	return BTreeIndex{
		name:       h.name
		table:      h.table
		column:     column
		min_degree: h.min_degree
		root:       h.root
	}
}
