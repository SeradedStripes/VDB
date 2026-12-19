module storage

import os
import planner
import types
import vql

// The file name of the snapshot inside a database directory.
pub const snapshot_filename = 'data.snapshot'

const snapshot_tmp_filename = 'data.snapshot.tmp'
const snapshot_magic = 'VDBS'
const snapshot_version = u32(1)
const snapshot_header_len = 32

// A loaded snapshot plus the WAL record count it already reflects.
pub struct LoadResult {
pub:
	db                  planner.Database
	wal_records_applied int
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

fn serialize(db planner.Database) string {
	mut names := db.tables.keys()
	names.sort()
	mut out := 'VDB1\n'
	for name in names {
		table := db.tables[name] or { continue }
		out += 'TABLE ${name} ${table.columns.len}\n'
		for col in table.columns {
			out += 'COL ${col.name} ${syntax_type_name(col.typ)}\n'
		}
		for row in table.rows {
			mut line := 'ROW'
			for value in row {
				line += ' ${types.encode(value)}'
			}
			out += '${line}\n'
		}
		out += 'ENDTABLE\n'
	}
	return out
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

fn split_row_values(line string) []string {
	mut values := []string{}
	mut cur := ''
	mut in_str := false
	mut i := 0
	for i < line.len {
		b := line[i]
		if in_str {
			cur += line[i..i + 1]
			if b == `\\` && i + 1 < line.len {
				cur += line[i + 1..i + 2]
				i += 2
				continue
			}
			if b == `"` {
				in_str = false
			}
			i++
			continue
		}
		if b == `"` {
			in_str = true
			cur += '"'
			i++
			continue
		}
		if b == ` ` {
			values << cur
			cur = ''
			i++
			continue
		}
		cur += line[i..i + 1]
		i++
	}
	values << cur
	return values
}

fn parse_payload(payload string) !planner.Database {
	mut db := planner.new_database()
	lines := payload.split('\n')
	if lines.len == 0 || lines[0] != 'VDB1' {
		return error('corrupt snapshot: bad payload header')
	}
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
		for ci := 0; ci < ncols; ci++ {
			if i >= lines.len {
				return error('corrupt snapshot: truncated TABLE ${table_name}')
			}
			cparts := lines[i].split(' ')
			if cparts.len != 3 || cparts[0] != 'COL' {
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
			cols << vql.ColumnDef{
				name: cparts[1]
				typ:  ctyp
			}
			i++
		}
		mut rows := [][]types.Value{}
		for {
			if i >= lines.len {
				return error('corrupt snapshot: truncated TABLE ${table_name}, missing ENDTABLE')
			}
			rline := lines[i]
			if rline == 'ENDTABLE' {
				i++
				break
			}
			if rline != 'ROW' && !rline.starts_with('ROW ') {
				return error('corrupt snapshot: expected ROW or ENDTABLE at line ${i + 1}')
			}
			mut texts := []string{}
			if rline.len > 4 {
				texts = split_row_values(rline[4..])
			}
			if texts.len != cols.len {
				return error('corrupt snapshot: row width mismatch in table ${table_name}')
			}
			mut row := []types.Value{}
			for vi, vtext in texts {
				value := types.decode(vtext) or {
					return error('corrupt snapshot: invalid value in table ${table_name}')
				}
				if value.kind != kind_for(cols[vi].typ) {
					return error('corrupt snapshot: value kind mismatch in table ${table_name}')
				}
				row << value
			}
			rows << row
			i++
		}
		db.tables[table_name] = planner.Table{
			name:    table_name
			columns: cols
			rows:    rows
		}
	}
	return db
}

// Writes a complete snapshot of the database into a directory.
// The payload is written to a temporary file with synchronous writes and then renamed over the snapshot.
// A crash during the write leaves the previous snapshot intact.
pub fn save(db planner.Database, dir string, wal_records_applied int) ! {
	payload := serialize(db)
	payload_bytes := payload.bytes()
	mut buf := []u8{}
	for b in snapshot_magic.bytes() {
		buf << b
	}
	append_u32_le(mut buf, snapshot_version)
	append_u64_le(mut buf, u64(wal_records_applied))
	append_u64_le(mut buf, u64(payload_bytes.len))
	append_u64_le(mut buf, fnv1a64(payload_bytes))
	buf << payload_bytes
	os.mkdir_all(dir, mode: 0o755)!
	tmp_path := os.join_path(dir, snapshot_tmp_filename)
	final_path := os.join_path(dir, snapshot_filename)
	mut f := os.open_file(tmp_path, 'ws')!
	f.write(buf)!
	f.flush()
	f.close()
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
	data := os.read_bytes(path)!
	if data.len < snapshot_header_len {
		return error('corrupt snapshot: truncated header')
	}
	for i := 0; i < 4; i++ {
		if data[i] != snapshot_magic.bytes()[i] {
			return error('corrupt snapshot: bad magic')
		}
	}
	version := read_u32_le(data, 4)
	if version != snapshot_version {
		return error('corrupt snapshot: unsupported version ${version}')
	}
	applied := read_u64_le(data, 8)
	if applied > u64(1000000000) {
		return error('corrupt snapshot: invalid WAL record count')
	}
	payload_len := read_u64_le(data, 16)
	if payload_len != u64(data.len - snapshot_header_len) {
		return error('corrupt snapshot: payload length mismatch')
	}
	stored_checksum := read_u64_le(data, 24)
	payload_bytes := data[snapshot_header_len..]
	if fnv1a64(payload_bytes) != stored_checksum {
		return error('corrupt snapshot: checksum mismatch')
	}
	db := parse_payload(payload_bytes.bytestr())!
	return LoadResult{
		db:                  db
		wal_records_applied: int(applied)
	}
}

// Loads only the database from the snapshot in a directory.
pub fn load(dir string) !planner.Database {
	info := load_with_info(dir)!
	return info.db
}
