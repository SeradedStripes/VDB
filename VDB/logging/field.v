module logging

pub enum FieldKind {
	str
	int
	i64
	u64
	bool
	f64
}

pub struct Field {
pub:
	key  string
	kind FieldKind
	s    string
	i    int
	i64_ i64
	u64_ u64
	b    bool
	f    f64
}

pub fn str_field(key string, value string) Field {
	return Field{ key: key, kind: .str, s: value }
}

pub fn int_field(key string, value int) Field {
	return Field{ key: key, kind: .int, i: value }
}

pub fn i64_field(key string, value i64) Field {
	return Field{ key: key, kind: .i64, i64_: value }
}

pub fn u64_field(key string, value u64) Field {
	return Field{ key: key, kind: .u64, u64_: value }
}

pub fn bool_field(key string, value bool) Field {
	return Field{ key: key, kind: .bool, b: value }
}

pub fn f64_field(key string, value f64) Field {
	return Field{ key: key, kind: .f64, f: value }
}

pub fn (f Field) value_string() string {
	return match f.kind {
		.str { f.s }
		.int { f.i.str() }
		.i64 { f.i64_.str() }
		.u64 { f.u64_.str() }
		.bool {
			if f.b { 'true' } else { 'false' }
		}
		.f64 { f.f.str() }
	}
}

pub fn escape_json_string(s string) string {
	mut out := []u8{cap: s.len + 8}
	for c in s.bytes() {
		match c {
			`"` {
				out << `\\`
				out << `"`
			}
			`\\` {
				out << `\\`
				out << `\\`
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\r` {
				out << `\\`
				out << `r`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				if c < 0x20 {
					hex := '0123456789abcdef'
					out << `\\`
					out << `u`
					out << `0`
					out << `0`
					out << hex[(c >> 4) & 0x0f]
					out << hex[c & 0x0f]
				} else {
					out << c
				}
			}
		}
	}
	return out.bytestr()
}

pub fn (f Field) json_fragment() string {
	key := escape_json_string(f.key)
	return match f.kind {
		.str { '"${key}":"${escape_json_string(f.s)}"' }
		.int { '"${key}":${f.i}' }
		.i64 { '"${key}":${f.i64_}' }
		.u64 { '"${key}":${f.u64_}' }
		.bool { '"${key}":${if f.b { 'true' } else { 'false' }}' }
		.f64 { '"${key}":${f.f.str()}' }
	}
}
