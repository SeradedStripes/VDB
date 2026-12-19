module types

fn test_format_float_plain_values() {
	assert format_float(0.0) == '0.0'
	assert format_float(1.0) == '1.0'
	assert format_float(3.5) == '3.5'
	assert format_float(-2.5) == '-2.5'
}

fn test_format_float_exponent_expansion() {
	assert format_float(1e20) == '100000000000000000000.0'
	assert format_float(1e-10) == '0.0000000001'
	assert format_float(-2.5e-5) == '-0.000025'
}

fn test_float_encode_decode_roundtrip() {
	vals := [0.0, 1.0, -2.5, 3.141592653589793, 1e20, 1e-10, 5e-324]
	for v in vals {
		decoded := decode(encode(from_float(v))) or { panic(err.msg()) }
		assert decoded.kind == Kind.float
		assert decoded.float_value == v
	}
}

fn test_int_encode_decode_roundtrip() {
	vals := [i64(0), i64(-5), i64(9223372036854775807), -9223372036854775807 - 1]
	for v in vals {
		decoded := decode(encode(from_int(v))) or { panic(err.msg()) }
		assert decoded.int_value == v
	}
}

fn test_string_encode_decode_roundtrip() {
	vals := ['', 'plain', 'with "quotes"', 'tab\tand newline\n', 'back\\slash', 'héllo 🌍']
	for v in vals {
		decoded := decode(encode(from_string(v))) or { panic(err.msg()) }
		assert decoded.string_value == v
	}
}

fn test_bool_encode_decode_roundtrip() {
	assert (decode(encode(from_bool(true))) or { panic(err.msg()) }).bool_value == true
	assert (decode(encode(from_bool(false))) or { panic(err.msg()) }).bool_value == false
}

fn decode_err(text string) string {
	decode(text) or { return err.msg() }
	return ''
}

fn test_decode_rejects_malformed() {
	assert decode_err('x64:1').len > 0
	assert decode_err('i64:12a').len > 0
	assert decode_err('i64:9999999999999999999999').len > 0
	assert decode_err('f64:1').len > 0
	assert decode_err('bool:yes').len > 0
	assert decode_err('str:noquotes').len > 0
	assert decode_err('str:"bad\\q"').len > 0
	assert decode_err('nocolon').len > 0
}

fn test_decode_rejects_float_overflow() {
	text := 'f64:' + '9'.repeat(400) + '.0'
	assert decode_err(text).contains('out of range')
}
