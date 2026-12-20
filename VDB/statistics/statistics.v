module statistics

import types
import vql

// The share of a table above which a scan beats an index lookup.
pub const index_scan_threshold = 0.3

// Summary statistics for one column.
pub struct ColumnStats {
pub:
	distinct   int
	min        types.Value
	max        types.Value
	has_values bool
}

// Summary statistics for one index.
pub struct IndexStats {
pub:
	name     string
	column   string
	distinct int
	entries  int
}

// Summary statistics for one table.
pub struct TableStats {
pub:
	table     string
	row_count int
	columns   map[string]ColumnStats
	indexes   map[string]IndexStats
}

// A declared index used when computing index statistics.
pub struct IndexSpec {
pub:
	name   string
	column string
}

fn column_stats(values []types.Value) ColumnStats {
	if values.len == 0 {
		return ColumnStats{
			distinct:   0
			min:        types.from_int(0)
			max:        types.from_int(0)
			has_values: false
		}
	}
	mut seen := map[string]bool{}
	mut min := values[0]
	mut max := values[0]
	for value in values {
		seen[types.encode(value)] = true
		if cmp_value(value, min) < 0 {
			min = value
		}
		if cmp_value(value, max) > 0 {
			max = value
		}
	}
	return ColumnStats{
		distinct:   seen.len
		min:        min
		max:        max
		has_values: true
	}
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

// Compares two typed values, ordering by kind first and then by value.
pub fn cmp_value(a types.Value, b types.Value) int {
	if a.kind != b.kind {
		ra := kind_rank(a.kind)
		rb := kind_rank(b.kind)
		if ra < rb {
			return -1
		}
		return 1
	}
	match a.kind {
		.int {
			if a.int_value < b.int_value {
				return -1
			}
			if a.int_value > b.int_value {
				return 1
			}
			return 0
		}
		.float {
			if a.float_value < b.float_value {
				return -1
			}
			if a.float_value > b.float_value {
				return 1
			}
			return 0
		}
		.string {
			if a.string_value < b.string_value {
				return -1
			}
			if a.string_value > b.string_value {
				return 1
			}
			return 0
		}
		.bool {
			if a.bool_value == b.bool_value {
				return 0
			}
			if !a.bool_value {
				return -1
			}
			return 1
		}
	}
}

// Computes table statistics from materialized rows and declared indexes.
pub fn compute(table string, columns []vql.ColumnDef, rows [][]types.Value, indexes []IndexSpec) TableStats {
	mut column_map := map[string]ColumnStats{}
	for ci := 0; ci < columns.len; ci++ {
		col := columns[ci]
		mut values := []types.Value{}
		for row in rows {
			if ci < row.len {
				values << row[ci]
			}
		}
		column_map[col.name] = column_stats(values)
	}
	mut index_map := map[string]IndexStats{}
	for spec in indexes {
		col_stats := column_map[spec.column] or {
			ColumnStats{
				distinct:   0
				min:        types.from_int(0)
				max:        types.from_int(0)
				has_values: false
			}
		}
		index_map[spec.name] = IndexStats{
			name:     spec.name
			column:   spec.column
			distinct: col_stats.distinct
			entries:  rows.len
		}
	}
	return TableStats{
		table:     table
		row_count: rows.len
		columns:   column_map
		indexes:   index_map
	}
}

// Estimates how many rows an equality condition on a column matches.
pub fn estimate_equality_matches(stats TableStats, column string) f64 {
	col := stats.columns[column] or { return f64(stats.row_count) / 2.0 }
	if col.distinct <= 0 {
		return f64(stats.row_count) / 2.0
	}
	return f64(stats.row_count) / f64(col.distinct)
}

// Estimates how many rows a range condition on a numeric column matches.
// Conditions on columns without an ordered value span assume half the table.
pub fn estimate_range_matches(stats TableStats, column string, has_lo bool, lo types.Value, has_hi bool, hi types.Value) f64 {
	col := stats.columns[column] or { return f64(stats.row_count) / 2.0 }
	if !col.has_values || (col.min.kind != types.Kind.int && col.min.kind != types.Kind.float) {
		return f64(stats.row_count) / 2.0
	}
	mut min_value := f64(0)
	mut max_value := f64(0)
	mut low := f64(0)
	mut high := f64(0)
	if col.min.kind == types.Kind.int {
		min_value = f64(col.min.int_value)
		max_value = f64(col.max.int_value)
		if has_lo {
			low = f64(lo.int_value)
		}
		if has_hi {
			high = f64(hi.int_value)
		}
	} else {
		min_value = col.min.float_value
		max_value = col.max.float_value
		if has_lo {
			low = lo.float_value
		}
		if has_hi {
			high = hi.float_value
		}
	}
	span := max_value - min_value
	if span <= 0 {
		return f64(stats.row_count)
	}
	effective_lo := if has_lo { low } else { min_value }
	effective_hi := if has_hi { high } else { max_value }
	if effective_hi < effective_lo {
		return 0
	}
	mut fraction := (effective_hi - effective_lo) / span
	if fraction > 1.0 {
		fraction = 1.0
	}
	if fraction < 0 {
		fraction = 0
	}
	return f64(stats.row_count) * fraction
}

// Reports whether an index lookup is estimated to beat a plain scan.
pub fn prefer_index(stats TableStats, estimated_matches f64) bool {
	return estimated_matches < f64(stats.row_count) * index_scan_threshold
}
