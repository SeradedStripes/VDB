module statistics

import types
import vql

fn sample_rows() [][]types.Value {
	mut rows := [][]types.Value{}
	for i := 0; i < 10; i++ {
		rows << [types.from_int(i), types.from_bool(i < 8), types.from_string('n${i % 2}')]
	}
	return rows
}

fn sample_stats() TableStats {
	columns := [
		vql.ColumnDef{
			name: 'id'
			typ:  vql.ValType.int
		},
		vql.ColumnDef{
			name: 'active'
			typ:  vql.ValType.bool
		},
		vql.ColumnDef{
			name: 'name'
			typ:  vql.ValType.string
		},
	]
	return compute('t', columns, sample_rows(), [
		IndexSpec{
			name:   't_id'
			column: 'id'
		},
	])
}

fn test_compute_basic_stats() {
	stats := sample_stats()
	assert stats.row_count == 10
	id_stats := stats.columns['id'] or { panic('missing id stats') }
	assert id_stats.distinct == 10
	assert id_stats.min.int_value == 0
	assert id_stats.max.int_value == 9
	active_stats := stats.columns['active'] or { panic('missing active stats') }
	assert active_stats.distinct == 2
	name_stats := stats.columns['name'] or { panic('missing name stats') }
	assert name_stats.distinct == 2
	index_stats := stats.indexes['t_id'] or { panic('missing index stats') }
	assert index_stats.distinct == 10
	assert index_stats.entries == 10
}

fn test_equality_estimates() {
	stats := sample_stats()
	assert estimate_equality_matches(stats, 'id') == 1.0
	assert estimate_equality_matches(stats, 'active') == 5.0
	assert estimate_equality_matches(stats, 'missing') == 5.0
}

fn test_range_estimates() {
	stats := sample_stats()
	all_rows := estimate_range_matches(stats, 'id', false, types.from_int(0), false, types.from_int(0))
	assert all_rows == 10.0
	half := estimate_range_matches(stats, 'id', true, types.from_int(0), true, types.from_int(4))
	assert half > 4.0
	assert half < 6.0
	narrow := estimate_range_matches(stats, 'id', true, types.from_int(8), false, types.from_int(0))
	assert narrow < 2.0
	none_matching := estimate_range_matches(stats, 'id', true, types.from_int(20), false, types.from_int(0))
	assert none_matching == 0.0
	bool_col := estimate_range_matches(stats, 'active', true, types.from_int(0), true, types.from_int(5))
	assert bool_col == 5.0
}

fn test_prefer_index_threshold() {
	stats := sample_stats()
	assert prefer_index(stats, 1.0) == true
	assert prefer_index(stats, 2.9) == true
	assert prefer_index(stats, 3.0) == false
	assert prefer_index(stats, 9.0) == false
}

fn test_empty_table_stats() {
	stats := compute('empty', [
		vql.ColumnDef{
			name: 'id'
			typ:  vql.ValType.int
		},
	], [], [])
	assert stats.row_count == 0
	assert estimate_equality_matches(stats, 'id') == 0.0
	assert prefer_index(stats, 0.0) == false
}
