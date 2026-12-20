module indexing

import types

fn test_build_add_lookup() {
	rows := [
		[types.from_int(1), types.from_string('Ada')],
		[types.from_int(2), types.from_string('Bo')],
		[types.from_int(1), types.from_string('Cy')],
	]
	mut index := build('users_id', 'users', 'id', 0, rows, [i64(10), i64(11), i64(12)])
	assert index.len() == 3
	assert index.lookup(types.from_int(1)) == [i64(10), i64(12)]
	assert index.lookup(types.from_int(2)) == [i64(11)]
	assert index.lookup(types.from_int(99)).len == 0
	index.add(i64(13), types.from_int(2))
	assert index.lookup(types.from_int(2)) == [i64(11), i64(13)]
}

fn test_remove() {
	mut index := new_hash_index('idx', 'users', 'id')
	index.add(i64(1), types.from_int(7))
	index.add(i64(2), types.from_int(7))
	index.remove(i64(1), types.from_int(7))
	assert index.lookup(types.from_int(7)) == [i64(2)]
	index.remove(i64(2), types.from_int(7))
	assert index.len() == 0
	index.remove(i64(99), types.from_int(7))
	assert index.len() == 0
}

fn test_typed_keys_are_distinct() {
	mut index := new_hash_index('idx', 't', 'c')
	index.add(i64(1), types.from_int(1))
	index.add(i64(2), types.from_string('1'))
	index.add(i64(3), types.from_float(1.0))
	index.add(i64(4), types.from_bool(true))
	assert index.lookup(types.from_int(1)) == [i64(1)]
	assert index.lookup(types.from_string('1')) == [i64(2)]
	assert index.lookup(types.from_float(1.0)) == [i64(3)]
	assert index.lookup(types.from_bool(true)) == [i64(4)]
}

fn test_clone_is_independent() {
	mut index := new_hash_index('idx', 't', 'c')
	index.add(i64(1), types.from_int(7))
	mut copy := index.clone()
	copy.add(i64(2), types.from_int(7))
	assert index.lookup(types.from_int(7)) == [i64(1)]
	assert copy.lookup(types.from_int(7)) == [i64(1), i64(2)]
}

fn test_btree_build_and_lookup() {
	rows := [
		[types.from_int(5)],
		[types.from_int(1)],
		[types.from_int(9)],
		[types.from_int(3)],
		[types.from_int(3)],
	]
	mut index := build_btree('idx', 't', 'c', 2, 0, rows, [i64(10), i64(11), i64(12), i64(13),
		i64(14)])
	assert index.len() == 5
	assert index.lookup(types.from_int(9)) == [i64(12)]
	assert index.lookup(types.from_int(3)) == [i64(13), i64(14)]
	assert index.lookup(types.from_int(4)).len == 0
}

fn test_btree_many_inserts() {
	mut index := new_btree_index('idx', 't', 'c', 8)
	for i := 0; i < 500; i++ {
		index.add(i64(i + 1), types.from_int(i))
	}
	assert index.len() == 500
	assert index.lookup(types.from_int(0)) == [i64(1)]
	assert index.lookup(types.from_int(250)) == [i64(251)]
	assert index.lookup(types.from_int(499)) == [i64(500)]
	mut reversed := new_btree_index('idx2', 't', 'c', 4)
	for i := 200; i >= 0; i-- {
		reversed.add(i64(i + 1), types.from_int(i))
	}
	assert reversed.lookup(types.from_int(0)) == [i64(1)]
	assert reversed.lookup(types.from_int(200)) == [i64(201)]
}

fn test_btree_range_bounds() {
	mut index := new_btree_index('idx', 't', 'c', 4)
	for i := 1; i <= 10; i++ {
		index.add(i64(i), types.from_int(i))
	}
	exclusive := index.lookup_range(true, types.from_int(3), false, true, types.from_int(7), false)
	assert exclusive == [i64(4), i64(5), i64(6)]
	inclusive := index.lookup_range(true, types.from_int(3), true, true, types.from_int(7), true)
	assert inclusive.len == 5
	assert inclusive[0] == i64(3)
	assert inclusive[4] == i64(7)
	upper_only := index.lookup_range(false, types.from_int(0), true, true, types.from_int(2), true)
	assert upper_only == [i64(1), i64(2)]
	lower_only := index.lookup_range(true, types.from_int(9), true, false, types.from_int(0), true)
	assert lower_only == [i64(9), i64(10)]
}

fn test_btree_remove_and_readd() {
	mut index := build_btree('idx', 't', 'c', 2, 0, [
		[types.from_int(7)],
		[types.from_int(7)],
		[types.from_int(8)],
	], [i64(1), i64(2), i64(3)])
	index.remove(i64(1), types.from_int(7))
	assert index.lookup(types.from_int(7)) == [i64(2)]
	index.remove(i64(2), types.from_int(7))
	assert index.lookup(types.from_int(7)).len == 0
	index.add(i64(9), types.from_int(7))
	assert index.lookup(types.from_int(7)) == [i64(9)]
	assert index.lookup(types.from_int(8)) == [i64(3)]
}

fn test_btree_string_keys() {
	rows := [
		[types.from_string('pear')],
		[types.from_string('apple')],
		[types.from_string('plum')],
	]
	index := build_btree('idx', 't', 'c', 2, 0, rows, [i64(1), i64(2), i64(3)])
	assert index.lookup(types.from_string('apple')) == [i64(2)]
	ranged := index.lookup_range(true, types.from_string('pea'), true, true, types.from_string('plum'), true)
	assert ranged == [i64(1), i64(3)]
}

fn test_btree_clone_independent() {
	mut index := new_btree_index('idx', 't', 'c', 4)
	for i := 0; i < 50; i++ {
		index.add(i64(i + 1), types.from_int(i))
	}
	mut copy := index.clone_btree()
	index.add(i64(999), types.from_int(25))
	assert copy.lookup(types.from_int(25)) == [i64(26)]
	assert index.lookup(types.from_int(25)) == [i64(26), i64(999)]
}
