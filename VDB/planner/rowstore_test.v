module planner

import os
import types

fn test_row_store_memory_append_get_scan() {
	mut store := new_row_store('', 'users') or { panic(err.msg()) }
	id1 := store.append([types.from_int(1), types.from_string('Ada')]) or { panic(err.msg()) }
	id2 := store.append([types.from_int(2), types.from_string('Bo')]) or { panic(err.msg()) }
	assert id1 == 1
	assert id2 == 2
	assert store.get(id1) or { panic(err.msg()) }[1].string_value == 'Ada'
	rows := store.scan_all() or { panic(err.msg()) }
	assert rows.len == 2
	assert rows[1].row_id == 2
}

fn test_row_store_update_in_place_and_relocate() {
	mut store := new_row_store('', 'users') or { panic(err.msg()) }
	id := store.append([types.from_int(1), types.from_string('Ada')]) or { panic(err.msg()) }
	store.update(id, [types.from_int(1), types.from_string('Bob')]) or { panic(err.msg()) }
	assert store.get(id) or { panic(err.msg()) }[1].string_value == 'Bob'
	store.update(id, [types.from_int(1), types.from_string('LongerName')]) or { panic(err.msg()) }
	assert store.get(id) or { panic(err.msg()) }[1].string_value == 'LongerName'
	assert store.scan_all() or { panic(err.msg()) }.len == 1
}

fn test_row_store_delete_and_clone() {
	mut store := new_row_store('', 'users') or { panic(err.msg()) }
	id1 := store.append([types.from_int(1), types.from_string('Ada')]) or { panic(err.msg()) }
	id2 := store.append([types.from_int(2), types.from_string('Bo')]) or { panic(err.msg()) }
	store.delete(id1) or { panic(err.msg()) }
	rows := store.scan_all() or { panic(err.msg()) }
	assert rows.len == 1
	assert rows[0].row_id == id2
	mut copy := store.clone_store() or { panic(err.msg()) }
	copy.append([types.from_int(3), types.from_string('Cy')]) or { panic(err.msg()) }
	assert store.scan_all() or { panic(err.msg()) }.len == 1
	assert copy.scan_all() or { panic(err.msg()) }.len == 2
}

fn test_row_store_file_reopen() {
	dir := os.join_path(os.temp_dir(), 'vdb_rowstore_file_test')
	os.rmdir_all(dir) or {}
	mut store := new_row_store(dir, 'users') or { panic(err.msg()) }
	id1 := store.append([types.from_int(1), types.from_string('Ada')]) or { panic(err.msg()) }
	id2 := store.append([types.from_int(2), types.from_string('Bo')]) or { panic(err.msg()) }
	store.update(id1, [types.from_int(1), types.from_string('Adaline')]) or { panic(err.msg()) }
	store.delete(id2) or { panic(err.msg()) }
	store.sync() or { panic(err.msg()) }
	mut reopened := open_row_store(dir, 'users') or { panic(err.msg()) }
	rows := reopened.scan_all() or { panic(err.msg()) }
	assert rows.len == 1
	assert rows[0].row_id == id1
	assert rows[0].values[1].string_value == 'Adaline'
	next_id := reopened.append([types.from_int(3), types.from_string('Cy')]) or { panic(err.msg()) }
	assert next_id == 3
}

fn test_row_store_inplace_update_survives_next_append() {
	mut store := new_row_store('', 'users') or { panic(err.msg()) }
	id1 := store.append([types.from_int(1), types.from_string('Ada')]) or { panic(err.msg()) }
	store.update(id1, [types.from_int(9), types.from_string('Bob')]) or { panic(err.msg()) }
	_ = store.append([types.from_int(2), types.from_string('Cy')]) or { panic(err.msg()) }
	updated := store.get(id1) or { panic(err.msg()) }
	assert updated[0].int_value == 9
	assert updated[1].string_value == 'Bob'
}
