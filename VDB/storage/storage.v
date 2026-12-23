module storage

import compression
import indexing
import os
import planner
import strings
import types
import vql
import vdb

// The file name of the snapshot inside a database directory.
pub const snapshot_filename = vdb.snapshot_filename

const snapshot_tmp_filename = vdb.snapshot_tmp_filename
const snapshot_magic = 'VDBS'
const snapshot_version = u32(3)
const snapshot_header_len = 32

// A loaded snapshot plus the WAL record count it already reflects.
pub struct LoadResult {
pub:
	db                  planner.Database
	wal_records_applied int
	page_hits           int
	page_misses         int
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

fn syntax_type_name(t vql.ValType) string {
	mut name := ''
	match t {
		.int { name = 'i64' }
		.string { name = 'str' }
		.bool { name = 'bool' }
		.float { name = 'f64' }
	}
	return name
}

fn valtype_for_syntax(text string) ?vql.ValType {
	match text {
		'i64' { return vql.ValType.int }
		'str' { return vql.ValType.string }
		'bool' { return vql.ValType.bool }
		'f64' { return vql.ValType.float }
		else { return none }
	}
}

fn kind_for(t vql.ValType) types.Kind {
	mut kind := types.Kind.int
	match t {
		.int { kind = .int }
		.string { kind = .string }
		.bool { kind = .bool }
		.float { kind = .float }
	}
	return kind
}

fn encode_literal(lit vql.Literal) string {
	mut out := ''
	match lit.typ {
		.int { out = 'i64:${lit.int_value}' }
		.string { out = 'str:"${types.escape_string(lit.string_value)}"' }
		.bool {
			if lit.bool_value {
				out = 'bool:true'
			} else {
				out = 'bool:false'
			}
		}
		.float { out = 'f64:${types.format_float(lit.float_value)}' }
	}
	return out
}

fn literal_for_value(value types.Value) vql.Literal {
	match value.kind {
		.int {
			return vql.Literal{
				typ:       vql.ValType.int
				int_value: value.int_value
			}
		}
		.string {
			return vql.Literal{
				typ:          vql.ValType.string
				string_value: value.string_value
			}
		}
		.bool {
			return vql.Literal{
				typ:        vql.ValType.bool
				bool_value: value.bool_value
			}
		}
		.float {
			return vql.Literal{
				typ:         vql.ValType.float
				float_value: value.float_value
			}
		}
	}
}

fn serialize(db planner.Database) !string {
	mut names := db.tables.keys()
	names.sort()
	mut out := strings.new_builder(65536)
	out.write_string('VDB3\n')
	for name in names {
		table := db.tables[name] or { continue }
		out.write_string('TABLE ${name} ${table.columns.len}\n')
		for col in table.columns {
			mut cline := 'COL ${col.name} ${syntax_type_name(col.typ)}'
			if col.primary_key {
				cline += ' PRIMARY KEY'
			}
			if col.unique {
				cline += ' UNIQUE'
			}
			if col.nullable {
				cline += ' NULL'
			} else {
				cline += ' NOT NULL'
			}
			if col.has_default {
				default_lit := col.default_value or { vql.Literal{ typ: col.typ } }
				cline += ' DEFAULT ${encode_literal(default_lit)}'
			}
			for check in col.checks {
				cline += ' CHECK ${types.encode(types.from_string(vql.condition_to_vql(check)))}'
			}
			out.write_string('${cline}\n')
		}
		out.write_string('NEXTID ${table.row_store.next_row_id}\n')
		mut store := table.row_store
		mut cursor := store.cursor()
		for {
			has_more, located_row := cursor.next()!
			if !has_more {
				break
			}
			out.write_string('ROW ${located_row.row_id}')
			for value in located_row.values {
				out.write_string(' ${types.encode(value)}')
			}
			out.write_string('\n')
		}
		mut idx_names := table.indexes.keys()
		idx_names.sort()
		for idx_name in idx_names {
			idx := table.indexes[idx_name] or { continue }
			out.write_string('INDEX ${idx.name} ${idx.column} hash\n')
		}
		mut sorted_names := table.sorted_indexes.keys()
		sorted_names.sort()
		for idx_name in sorted_names {
			idx := table.sorted_indexes[idx_name] or { continue }
			out.write_string('INDEX ${idx.name} ${idx.column} btree\n')
		}
		out.write_string('ENDTABLE\n')
	}
	return out.str()
}

fn parse_count(text string) ?int {
	if text.len == 0 {
		return none
	}
	mut acc := 0
	for i := 0; i < text.len; i++ {
		b := text[i]
		if b < `0` || b > `9` {
			return none
		}
		acc = acc * 10 + int(b - `0`)
		if acc > 100000000 {
			return none
		}
	}
	return acc
}

fn parse_payload(payload string, dir string) !planner.Database {
	mut db := planner.new_database()
	lines := payload.split('\n')
	if lines.len == 0 || lines[0] != 'VDB3' {
		return error('corrupt snapshot: bad payload header')
	}
	mut seen_index_names := []string{}
	mut i := 1
	for i < lines.len {
		line := lines[i]
		if line.len == 0 {
			i++
			continue
		}
		if !line.starts_with('TABLE ') {
			return error('corrupt snapshot: expected TABLE at line ${i + 1}')
		}
		parts := line.split(' ')
		if parts.len != 3 {
			return error('corrupt snapshot: malformed TABLE line ${i + 1}')
		}
		table_name := parts[1]
		ncols := parse_count(parts[2]) or {
			return error('corrupt snapshot: malformed column count at line ${i + 1}')
		}
		if ncols == 0 {
			return error('corrupt snapshot: table ${table_name} has no columns')
		}
		if table_name in db.tables {
			return error('corrupt snapshot: duplicate table ${table_name}')
		}
		i++
		mut cols := []vql.ColumnDef{}
		mut primary_count := 0
		for ci := 0; ci < ncols; ci++ {
			if i >= lines.len {
				return error('corrupt snapshot: truncated TABLE ${table_name}')
			}
			cparts := types.split_values(lines[i])
			if cparts.len < 3 || cparts[0] != 'COL' {
				return error('corrupt snapshot: malformed COL line ${i + 1}')
			}
			ctyp := valtype_for_syntax(cparts[2]) or {
				return error('corrupt snapshot: unknown column type at line ${i + 1}')
			}
			for existing in cols {
				if existing.name == cparts[1] {
					return error('corrupt snapshot: duplicate column ${cparts[1]}')
				}
			}
			mut col := vql.ColumnDef{
				name: cparts[1]
				typ:  ctyp
			}
			mut seen_primary := false
			mut seen_unique := false
			mut seen_not_null := false
			mut seen_null := false
			mut seen_default := false
			mut ti := 3
			for ti < cparts.len {
				tok := cparts[ti]
				if tok == 'PRIMARY' {
					if seen_primary || ti + 1 >= cparts.len || cparts[ti + 1] != 'KEY' {
						return error('corrupt snapshot: malformed PRIMARY KEY at line ${i + 1}')
					}
					if seen_null {
						return error('corrupt snapshot: primary key column ${col.name} cannot be NULL')
					}
					col.primary_key = true
					col.nullable = false
					seen_primary = true
					ti += 2
				} else if tok == 'UNIQUE' {
					if seen_unique {
						return error('corrupt snapshot: duplicate UNIQUE at line ${i + 1}')
					}
					col.unique = true
					seen_unique = true
					ti++
				} else if tok == 'NOT' {
					if seen_not_null || seen_null || ti + 1 >= cparts.len || cparts[ti + 1] != 'NULL' {
						return error('corrupt snapshot: malformed NOT NULL at line ${i + 1}')
					}
					col.nullable = false
					seen_not_null = true
					ti += 2
				} else if tok == 'NULL' {
					if seen_not_null || seen_null || seen_primary {
						return error('corrupt snapshot: conflicting NULL constraint at line ${i + 1}')
					}
					col.nullable = true
					seen_null = true
					ti++
				} else if tok == 'CHECK' {
					if ti + 1 >= cparts.len {
						return error('corrupt snapshot: malformed CHECK at line ${i + 1}')
					}
					decoded_check := types.decode(cparts[ti + 1]) or {
						return error('corrupt snapshot: invalid CHECK value at line ${i + 1}')
					}
					if decoded_check.kind != types.Kind.string {
						return error('corrupt snapshot: CHECK value must be a string at line ${i + 1}')
					}
					check_cond := vql.parse_condition_text(decoded_check.string_value) or {
						return error('corrupt snapshot: invalid CHECK condition at line ${i + 1}')
					}
					col.checks << check_cond
					ti += 2
				} else if tok == 'DEFAULT' {
					if seen_default || ti + 1 >= cparts.len {
						return error('corrupt snapshot: malformed DEFAULT at line ${i + 1}')
					}
					default_value := types.decode(cparts[ti + 1]) or {
						return error('corrupt snapshot: invalid DEFAULT value at line ${i + 1}')
					}
					if default_value.kind != kind_for(ctyp) {
						return error('corrupt snapshot: DEFAULT type mismatch at line ${i + 1}')
					}
					col.default_value = literal_for_value(default_value)
					col.has_default = true
					seen_default = true
					ti += 2
				} else {
					return error('corrupt snapshot: unknown COL constraint ${tok} at line ${i + 1}')
				}
			}
			if col.primary_key {
				primary_count++
				if primary_count > 1 {
					return error('corrupt snapshot: multiple primary keys in table ${table_name}')
				}
			}
			cols << col
			i++
		}
		if i >= lines.len {
			return error('corrupt snapshot: truncated TABLE ${table_name}, missing NEXTID')
		}
		nparts := lines[i].split(' ')
		if nparts.len != 2 || nparts[0] != 'NEXTID' {
			return error('corrupt snapshot: expected NEXTID at line ${i + 1}')
		}
		next_id_count := parse_count(nparts[1]) or {
			return error('corrupt snapshot: malformed NEXTID at line ${i + 1}')
		}
		if next_id_count < 1 {
			return error('corrupt snapshot: NEXTID must be at least 1 in table ${table_name}')
		}
		i++
		mut rows := [][]types.Value{}
		mut row_ids := []i64{}
		mut index_specs := []vql.CreateIndex{}
		for {
			if i >= lines.len {
				return error('corrupt snapshot: truncated TABLE ${table_name}, missing ENDTABLE')
			}
			rline := lines[i]
			if rline == 'ENDTABLE' {
				i++
				break
			}
			if rline.starts_with('INDEX ') {
				iparts := rline.split(' ')
				if iparts.len != 4 {
					return error('corrupt snapshot: malformed INDEX line ${i + 1}')
				}
				mut spec_kind := vql.IndexKind.hash
				if iparts[3] == 'btree' {
					spec_kind = .btree
				} else if iparts[3] != 'hash' {
					return error('corrupt snapshot: unknown index kind at line ${i + 1}')
				}
				if iparts[1] in seen_index_names {
					return error('corrupt snapshot: duplicate index ${iparts[1]}')
				}
				seen_index_names << iparts[1]
				mut col_found := false
				for existing_col in cols {
					if existing_col.name == iparts[2] {
						col_found = true
					}
				}
				if !col_found {
					return error('corrupt snapshot: index ${iparts[1]} references unknown column ${iparts[2]}')
				}
				index_specs << vql.CreateIndex{
					name:   iparts[1]
					table:  table_name
					column: iparts[2]
					kind:   spec_kind
				}
				i++
				continue
			}
			if rline != 'ROW' && !rline.starts_with('ROW ') {
				return error('corrupt snapshot: expected ROW, INDEX, or ENDTABLE at line ${i + 1}')
			}
			mut texts := []string{}
			if rline.len > 4 {
				texts = types.split_values(rline[4..])
			}
			if texts.len == 0 {
				return error('corrupt snapshot: missing row id in table ${table_name}')
			}
			row_id_count := parse_count(texts[0]) or {
				return error('corrupt snapshot: malformed row id in table ${table_name}')
			}
			if row_id_count < 1 {
				return error('corrupt snapshot: row id must be at least 1 in table ${table_name}')
			}
			row_id := i64(row_id_count)
			if row_id in row_ids {
				return error('corrupt snapshot: duplicate row id ${row_id} in table ${table_name}')
			}
			value_texts := texts[1..].clone()
			if value_texts.len != cols.len {
				return error('corrupt snapshot: row width mismatch in table ${table_name}')
			}
			mut row := []types.Value{}
			for vi, vtext in value_texts {
				value := types.decode(vtext) or {
					return error('corrupt snapshot: invalid value in table ${table_name}')
				}
				if value.kind != kind_for(cols[vi].typ) {
					return error('corrupt snapshot: value kind mismatch in table ${table_name}')
				}
				row << value
			}
			rows << row
			row_ids << row_id
			i++
		}
		mut max_row_id := i64(0)
		for rid in row_ids {
			if rid > max_row_id {
				max_row_id = rid
			}
		}
		if rows.len > 0 && i64(next_id_count) <= max_row_id {
			return error('corrupt snapshot: NEXTID does not exceed row ids in table ${table_name}')
		}
		mut indexes := map[string]indexing.HashIndex{}
		mut sorted_indexes := map[string]indexing.BTreeIndex{}
		for spec in index_specs {
			mut spec_col_idx := -1
			for ci2, col in cols {
				if col.name == spec.column {
					spec_col_idx = ci2
				}
			}
			if spec.kind == vql.IndexKind.btree {
				sorted_indexes[spec.name] = indexing.build_btree(spec.name, table_name, spec.column, 16, spec_col_idx, rows, row_ids)
			} else {
				indexes[spec.name] = indexing.build(spec.name, table_name, spec.column, spec_col_idx, rows, row_ids)
			}
		}
		table := planner.make_table(dir, table_name, cols, rows, row_ids, i64(next_id_count),
			indexes, sorted_indexes)!
		db.tables[table_name] = table
	}
	return db
}

// Writes a complete snapshot of the database into a directory.
// The payload is written to a temporary file with synchronous writes and then renamed over the snapshot.
// A crash during the write leaves the previous snapshot intact.
pub fn save(db planner.Database, dir string, wal_records_applied int) ! {
	payload := serialize(db)!
	payload_bytes := compression.compress(payload.bytes())!
	mut logical := []u8{}
	for b in snapshot_magic.bytes() {
		logical << b
	}
	append_u32_le(mut logical, snapshot_version)
	append_u64_le(mut logical, u64(wal_records_applied))
	append_u64_le(mut logical, u64(payload_bytes.len))
	append_u64_le(mut logical, fnv1a64(payload_bytes))
	logical << payload_bytes
	os.mkdir_all(dir, mode: 0o700)!
	tmp_path := os.join_path(dir, snapshot_tmp_filename)
	final_path := os.join_path(dir, snapshot_filename)
	mut trunc := os.open_file(tmp_path, 'w', 0o600)!
	trunc.close()
	mut cache := new_page_cache(tmp_path, 16)
	page_count := (logical.len + page_capacity - 1) / page_capacity
	for idx := 0; idx < page_count; idx++ {
		start := idx * page_capacity
		mut end := start + page_capacity
		if end > logical.len {
			end = logical.len
		}
		cache.put(idx, logical[start..end].clone())!
	}
	cache.flush()!
	os.rename(tmp_path, final_path)!
}

// Loads the snapshot in a directory.
// A missing snapshot yields an empty database with zero applied WAL records.
// A snapshot with a bad header, length, or checksum is rejected as corrupt.
pub fn load_with_info(dir string) !LoadResult {
	path := os.join_path(dir, snapshot_filename)
	if !os.exists(path) {
		return LoadResult{
			db:                  planner.new_database()
			wal_records_applied: 0
		}
	}
	file_size := os.file_size(path)
	if file_size % u64(page_size) != 0 {
		return error('corrupt snapshot: truncated page')
	}
	mut cache := new_page_cache(path, 16)
	header_chunk := cache.get(0)!
	if header_chunk.len < snapshot_header_len {
		return error('corrupt snapshot: truncated header')
	}
	for i := 0; i < 4; i++ {
		if header_chunk[i] != snapshot_magic.bytes()[i] {
			return error('corrupt snapshot: bad magic')
		}
	}
	version := read_u32_le(header_chunk, 4)
	if version != snapshot_version {
		return error('corrupt snapshot: unsupported version ${version}')
	}
	applied := read_u64_le(header_chunk, 8)
	if applied > u64(1000000000) {
		return error('corrupt snapshot: invalid WAL record count')
	}
	payload_len := read_u64_le(header_chunk, 16)
	if payload_len > u64(1073741824) {
		return error('corrupt snapshot: payload length mismatch')
	}
	logical_len := snapshot_header_len + int(payload_len)
	expected_pages := (logical_len + page_capacity - 1) / page_capacity
	actual_pages := int(file_size) / page_size
	if actual_pages != expected_pages {
		return error('corrupt snapshot: payload length mismatch')
	}
	stored_checksum := read_u64_le(header_chunk, 24)
	mut logical := header_chunk.clone()
	for idx := 1; idx < expected_pages; idx++ {
		chunk := cache.get(idx)!
		logical << chunk
	}
	payload_bytes := logical[snapshot_header_len..logical_len].clone()
	if fnv1a64(payload_bytes) != stored_checksum {
		return error('corrupt snapshot: checksum mismatch')
	}
	restored := compression.decompress(payload_bytes)!
	mut db := parse_payload(restored.bytestr(), dir)!
	db.dir = dir
	stats := cache.stats()
	return LoadResult{
		db:                  db
		wal_records_applied: int(applied)
		page_hits:           stats.hits
		page_misses:         stats.misses
	}
}

// Loads only the database from the snapshot in a directory.
pub fn load(dir string) !planner.Database {
	info := load_with_info(dir)!
	return info.db
}

// Reads only the WAL record count reflected by the snapshot header.
// A missing snapshot reflects zero records.
// This avoids loading the whole snapshot when only the count is needed.
pub fn applied_records(dir string) !int {
	path := os.join_path(dir, snapshot_filename)
	if !os.exists(path) {
		return 0
	}
	mut cache := new_page_cache(path, 1)
	header := cache.get(0)!
	if header.len < snapshot_header_len {
		return error('corrupt snapshot: truncated header')
	}
	for i := 0; i < 4; i++ {
		if header[i] != snapshot_magic.bytes()[i] {
			return error('corrupt snapshot: bad magic')
		}
	}
	if read_u32_le(header, 4) != snapshot_version {
		return error('corrupt snapshot: unsupported version')
	}
	applied := read_u64_le(header, 8)
	if applied > u64(1000000000) {
		return error('corrupt snapshot: invalid WAL record count')
	}
	return int(applied)
}
