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
