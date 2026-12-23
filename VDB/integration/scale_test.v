module integration

import indexing
import lifecycle
import os
import planner
import time
import types
import vql

fn seed_scale_session(dir_name string, rows int) lifecycle.Session {
	dir := fresh_dir(dir_name)
	mut s := lifecycle.open(dir) or { panic(err.msg()) }
	cols := [
		vql.ColumnDef{
			name:        'id'
			typ:         vql.ValType.int
			primary_key: true
		},
		vql.ColumnDef{
			name: 'name'
			typ:  vql.ValType.string
		},
		vql.ColumnDef{
			name:     'score'
			typ:      vql.ValType.float
			nullable: true
		},
	]
	mut all_rows := [][]types.Value{}
	mut ids := []i64{}
	for i := 1; i <= rows; i++ {
		all_rows << [types.from_int(i), types.from_string('user-${i}'), types.from_float(f64(i) + 0.5)]
		ids << i64(i)
	}
	idx := indexing.build('bench_id', 'bench', 'id', 0, all_rows, ids)
	table := planner.make_table('', 'bench', cols, all_rows, ids, i64(rows + 1), {
		'bench_id': idx
	}, {}) or { panic(err.msg()) }
	mut db := planner.new_database()
	db.dir = dir
	db.tables['bench'] = table
	s.db = db
	return s
}

fn scale_row_count(s lifecycle.Session) int {
	table := s.db.tables['bench'] or { panic('missing bench table') }
	return table.row_store.row_count()
}

fn elapsed_ms(start i64) i64 {
	return (time.now().unix_micro() - start) / 1000
}

fn point_row(mut s lifecycle.Session, id int) planner.QueryResult {
	out := lifecycle.execute_text(mut s, 'DATA.QUERY name, score FROM bench WHERE id /i64/ == ${id}/') or {
		panic(err.msg())
	}
	return out[0]
}

fn test_scale_first_point_query_avoids_stats_scan() {
	mut s := seed_scale_session('vdb_scale_first_query', 300000)
	start := time.now().unix_micro()
	out := lifecycle.execute_text(mut s, 'DATA.QUERY name FROM bench WHERE id /i64/ == 150000/') or {
		panic(err.msg())
	}
	ms := elapsed_ms(start)
	assert out[0].used_index
	assert out[0].rows.len == 1
	assert out[0].rows[0][0].string_value == 'user-150000'
	assert ms < 1000, 'first point query at 300k rows took ${ms}ms'
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_scale_point_queries_correct_at_edges() {
	mut s := seed_scale_session('vdb_scale_edges', 300000)
	for id in [1, 2, 299999, 300000] {
		row := point_row(mut s, id)
		assert row.rows.len == 1
		assert row.rows[0][0].string_value == 'user-${id}'
		assert row.rows[0][1].float_value == f64(id) + 0.5
	}
	missing := point_row(mut s, 300001)
	assert missing.rows.len == 0
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_scale_insert_paths_fast_at_scale() {
	mut s := seed_scale_session('vdb_scale_insert', 300000)
	start := time.now().unix_micro()
	lifecycle.execute_text(mut s, 'DATA.INSERT INTO bench/\n\tid /i64/ = 300001/\n\tname /str/ = "user-300001"/\n\tscore /f64/ = 300001.5/\nDATA/') or {
		panic(err.msg())
	}
	insert_ms := elapsed_ms(start)
	assert insert_ms < 1000, 'single insert at 300k rows took ${insert_ms}ms'
	row := point_row(mut s, 300001)
	assert row.rows.len == 1
	assert row.rows[0][0].string_value == 'user-300001'
	dup_start := time.now().unix_micro()
	mut dup_err := ''
	lifecycle.execute_text(mut s, 'DATA.INSERT INTO bench/\n\tid /i64/ = 150000/\n\tname /str/ = "dup"/\n\tscore /f64/ = 1.5/\nDATA/') or {
		dup_err = err.msg()
	}
	dup_ms := elapsed_ms(dup_start)
	assert dup_err.contains('unique constraint violated')
	assert dup_ms < 1000, 'duplicate insert at 300k rows took ${dup_ms}ms'
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_scale_update_delete_by_pk() {
	mut s := seed_scale_session('vdb_scale_updel', 300000)
	start := time.now().unix_micro()
	lifecycle.execute_text(mut s, 'DATA.UPDATE bench SET name /str/ = "upd" WHERE id /i64/ == 150000/') or {
		panic(err.msg())
	}
	update_ms := elapsed_ms(start)
	assert update_ms < 1000, 'update by pk at 300k rows took ${update_ms}ms'
	row := point_row(mut s, 150000)
	assert row.rows[0][0].string_value == 'upd'
	del_start := time.now().unix_micro()
	lifecycle.execute_text(mut s, 'DATA.DELETE FROM bench WHERE id /i64/ == 150000/') or {
		panic(err.msg())
	}
	delete_ms := elapsed_ms(del_start)
	assert delete_ms < 1000, 'delete by pk at 300k rows took ${delete_ms}ms'
	assert point_row(mut s, 150000).rows.len == 0
	assert point_row(mut s, 149999).rows[0][0].string_value == 'user-149999'
	assert point_row(mut s, 150001).rows[0][0].string_value == 'user-150001'
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_scale_delete_many_compacts_locations() {
	mut s := seed_scale_session('vdb_scale_del_many', 5000)
	lifecycle.execute_text(mut s, 'DATA.DELETE FROM bench WHERE id /i64/ < 4001/') or {
		panic(err.msg())
	}
	assert scale_row_count(s) == 1000
	assert point_row(mut s, 4000).rows.len == 0
	assert point_row(mut s, 4001).rows[0][0].string_value == 'user-4001'
	lifecycle.execute_text(mut s, 'DATA.DELETE FROM bench WHERE id /i64/ < 4501/') or {
		panic(err.msg())
	}
	assert scale_row_count(s) == 500
	lifecycle.execute_text(mut s, 'DATA.INSERT INTO bench/\n\tid /i64/ = 5001/\n\tname /str/ = "user-5001"/\n\tscore /f64/ = 5001.5/\nDATA/') or {
		panic(err.msg())
	}
	assert point_row(mut s, 5001).rows[0][0].string_value == 'user-5001'
	assert scale_row_count(s) == 501
	lifecycle.close(mut s) or { panic(err.msg()) }
}

fn test_scale_snapshot_roundtrip() {
	dir_name := 'vdb_scale_snapshot'
	mut s := seed_scale_session(dir_name, 100000)
	lifecycle.checkpoint(mut s) or { panic(err.msg()) }
	lifecycle.close(mut s) or { panic(err.msg()) }
	dir := os.join_path(os.temp_dir(), dir_name)
	mut reopened := lifecycle.open(dir) or { panic(err.msg()) }
	for id in [1, 50000, 100000] {
		row := point_row(mut reopened, id)
		assert row.rows.len == 1
		assert row.rows[0][0].string_value == 'user-${id}'
		assert row.used_index
	}
	assert scale_row_count(reopened) == 100000
	lifecycle.close(mut reopened) or { panic(err.msg()) }
}
