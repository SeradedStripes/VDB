module types

// The kind of a runtime database value.
pub enum Kind {
	int
	string
	bool
	float
}

// A runtime database value.
// Only the field matching `kind` carries meaningful data.
pub struct Value {
pub:
	kind         Kind
	int_value    i64
	float_value  f64
	string_value string
	bool_value   bool
}

// Creates an integer runtime value.
pub fn from_int(v i64) Value {
	return Value{
		kind:      Kind.int
		int_value: v
	}
}

// Creates a string runtime value.
pub fn from_string(v string) Value {
	return Value{
		kind:         Kind.string
		string_value: v
	}
}

// Creates a bool runtime value.
pub fn from_bool(v bool) Value {
	return Value{
		kind:       Kind.bool
		bool_value: v
	}
}

// Creates a float runtime value.
pub fn from_float(v f64) Value {
	return Value{
		kind:        Kind.float
		float_value: v
	}
}

const max_f64 = 1.7976931348623157e308

fn parse_i64_checked(text string) ?i64 {
	mut neg := false
	mut i := 0
	if text.len > 0 && text[0] == `-` {
		neg = true
		i = 1
	}
	if i >= text.len {
		return none
	}
	mut limit := u64(9223372036854775807)
	if neg {
		limit = u64(9223372036854775808)
	}
	mut acc := u64(0)
	for i < text.len {
		b := text[i]
		if b < `0` || b > `9` {
			return none
		}
		d := u64(b - `0`)
		if acc > (limit - d) / 10 {
			return none
		}
		acc = acc * 10 + d
		i++
	}
	if neg {
		if acc == u64(9223372036854775808) {
			return -9223372036854775807 - 1
		}
		return -i64(acc)
	}
	return i64(acc)
}

// Formats a float as fixed decimal text with a decimal point.
// The shortest round-trip digits are expanded without exponent notation.
// Infinite and NaN values keep their V names and are invalid in stored data.
pub fn format_float(v f64) string {
	mut s := v.str()
	if s.contains('inf') || s.contains('nan') {
		return s
	}
	mut sign := ''
	if s.starts_with('-') {
		sign = '-'
		s = s[1..]
	}
	if !s.contains('e') {
		if s.contains('.') {
			return '${sign}${s}'
		}
		return '${sign}${s}.0'
	}
	eidx := s.index('e') or { return '${sign}${s}' }
	mantissa := s[..eidx]
	mut exp_text := s[eidx + 1..]
	if exp_text.starts_with('+') {
		exp_text = exp_text[1..]
	}
	exp := exp_text.int()
	digits := mantissa.replace('.', '')
	mut point := mantissa.len
	if mantissa.contains('.') {
		point = mantissa.index('.') or { mantissa.len }
	}
	point += exp
	if point <= 0 {
		return '${sign}0.${'0'.repeat(-point)}${digits}'
	}
	if point >= digits.len {
		return '${sign}${digits}${'0'.repeat(point - digits.len)}.0'
	}
	return '${sign}${digits[..point]}.${digits[point..]}'
}

// Escapes a string for inclusion inside double quotes.
// Only the escapes understood by the VQL lexer are produced.
pub fn escape_string(s string) string {
	mut out := []u8{}
	for b in s.bytes() {
		if b == `\\` {
			out << `\\`
			out << `\\`
		} else if b == `"` {
			out << `\\`
			out << `"`
		} else if b == `\n` {
			out << `\\`
			out << `n`
		} else if b == `\t` {
			out << `\\`
			out << `t`
		} else {
			out << b
		}
	}
	return out.bytestr()
}

// Unescapes string content previously produced by escape_string.
// Raw double quotes and unknown escapes are rejected.
pub fn unescape_string(s string) !string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		b := s[i]
		if b == `\\` {
			if i + 1 >= s.len {
				return error('unterminated escape in string value')
			}
			e := s[i + 1]
			if e == `n` {
				out << `\n`
			} else if e == `t` {
				out << `\t`
			} else if e == `"` {
				out << `"`
			} else if e == `\\` {
				out << `\\`
			} else {
				return error('invalid escape in string value')
			}
			i += 2
			continue
		}
		if b == `"` {
			return error('unescaped quote in string value')
		}
		out << b
		i++
	}
	return out.bytestr()
}

fn is_valid_float_text(text string) bool {
	mut i := 0
	if i < text.len && text[i] == `-` {
		i++
	}
	mut int_digits := 0
	for i < text.len && text[i] >= `0` && text[i] <= `9` {
		int_digits++
		i++
	}
	if int_digits == 0 || i >= text.len || text[i] != `.` {
		return false
	}
	i++
	mut frac_digits := 0
	for i < text.len && text[i] >= `0` && text[i] <= `9` {
		frac_digits++
		i++
	}
	return frac_digits > 0 && i == text.len
}

// Encodes a value as one line of typed text.
// Integers use i64, floats use fixed f64 text, strings use str with a quoted body, and bools use bool.
pub fn encode(v Value) string {
	mut out := ''
	match v.kind {
		.int { out = 'i64:${v.int_value}' }
		.string { out = 'str:"${escape_string(v.string_value)}"' }
		.bool {
			if v.bool_value {
				out = 'bool:true'
			} else {
				out = 'bool:false'
			}
		}
		.float { out = 'f64:${format_float(v.float_value)}' }
	}
	return out
}

// Decodes text produced by encode.
// Malformed prefixes, malformed numbers, and out-of-range numbers are rejected.
pub fn decode(text string) !Value {
	idx := text.index(':') or {
		return error('invalid encoded value ${text}')
	}
	prefix := text[..idx]
	rest := text[idx + 1..]
	if prefix == 'i64' {
		v := parse_i64_checked(rest) or {
			return error('invalid encoded i64 value ${text}')
		}
		return from_int(v)
	}
	if prefix == 'str' {
		if rest.len < 2 || rest[0] != `"` || rest[rest.len - 1] != `"` {
			return error('invalid encoded str value ${text}')
		}
		content := unescape_string(rest[1..rest.len - 1])!
		return from_string(content)
	}
	if prefix == 'bool' {
		if rest == 'true' {
			return from_bool(true)
		}
		if rest == 'false' {
			return from_bool(false)
		}
		return error('invalid encoded bool value ${text}')
	}
	if prefix == 'f64' {
		if !is_valid_float_text(rest) {
			return error('invalid encoded f64 value ${text}')
		}
		fv := rest.f64()
		if fv > max_f64 || fv < -max_f64 {
			return error('encoded f64 value out of range ${text}')
		}
		return from_float(fv)
	}
	return error('invalid encoded value ${text}')
}

// Splits encoded values separated by single spaces.
// Spaces inside double-quoted strings do not split values.
pub fn split_values(text string) []string {
	mut values := []string{}
	mut cur := ''
	mut in_str := false
	mut i := 0
	for i < text.len {
		b := text[i]
		if in_str {
			cur += text[i..i + 1]
			if b == `\\` && i + 1 < text.len {
				cur += text[i + 1..i + 2]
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
		cur += text[i..i + 1]
		i++
	}
	values << cur
	return values
}
