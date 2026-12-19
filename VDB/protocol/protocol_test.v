module protocol

import planner
import types

fn test_frame_roundtrip() {
	mut dec := FrameDecoder{
		buf: []u8{}
	}
	payloads := dec.feed(encode_frame('hello')) or { panic(err.msg()) }
	assert payloads.len == 1
	assert payloads[0] == 'hello'
}

fn test_frame_split_across_chunks() {
	frame := encode_frame('split-payload')
	mut dec := FrameDecoder{
		buf: []u8{}
	}
	mut got := []string{}
	for i := 0; i < frame.len; i++ {
		chunk := frame[i..i + 1]
		part := dec.feed(chunk) or { panic(err.msg()) }
		got << part
	}
	assert got.len == 1
	assert got[0] == 'split-payload'
}

fn test_coalesced_frames() {
	mut wire := encode_frame('one/')
	wire << encode_frame('two/')
	mut dec := FrameDecoder{
		buf: []u8{}
	}
	payloads := dec.feed(wire) or { panic(err.msg()) }
	assert payloads.len == 2
	assert payloads[0] == 'one/'
	assert payloads[1] == 'two/'
}

fn decode_err(text string) string {
	decode_response(text) or { return err.msg() }
	return ''
}

fn test_oversize_frame_rejected() {
	mut buf := []u8{}
	append_u32_le(mut buf, u32(max_payload_len) + u32(1))
	mut dec := FrameDecoder{
		buf: []u8{}
	}
	dec.feed(buf) or {
		assert err.msg().contains('exceeds maximum')
		return
	}
	assert false
}

fn test_success_response_roundtrip() {
	outcomes := [
		planner.QueryResult{
			columns: ['id', 'name', 'score']
			rows:    [
				[types.from_int(1), types.from_string('Ada Lovelace'), types.from_float(1.0)],
				[types.from_int(2), types.from_string(''), types.from_float(3.5)],
			]
		},
		planner.QueryResult{
			columns: ['active']
			rows:    [[types.from_bool(true)]]
		},
	]
	decoded := decode_response(encode_success(outcomes)) or { panic(err.msg()) }
	assert decoded.ok
	assert decoded.queries.len == 2
	assert decoded.queries[0].columns[1] == 'name'
	assert decoded.queries[0].rows.len == 2
	assert decoded.queries[0].rows[0][1].string_value == 'Ada Lovelace'
	assert decoded.queries[0].rows[0][2].float_value == 1.0
	assert decoded.queries[0].rows[1][1].string_value == ''
	assert decoded.queries[1].rows[0][0].bool_value == true
}

fn test_empty_success_roundtrip() {
	decoded := decode_response(encode_success([]planner.QueryResult{})) or { panic(err.msg()) }
	assert decoded.ok
	assert decoded.queries.len == 0
}

fn test_error_response_roundtrip() {
	decoded := decode_response(encode_error('first line\nsecond line')) or { panic(err.msg()) }
	assert decoded.ok == false
	assert decoded.error_message == 'first line second line'
}

fn test_decode_rejects_trailing_lines() {
	assert decode_err('OK 0\nEXTRA').contains('trailing')
	assert decode_err('WHAT 1').contains('bad status')
	assert decode_err('OK nope').contains('bad query count')
	assert decode_err('OK 1\nQUERY 1 1\nCOLUMNS id\nROW i64:1 extra/').len > 0
}
