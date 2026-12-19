module protocol

import planner
import types

// The maximum accepted frame payload length in bytes.
pub const max_payload_len = 16777216

// A decoded server response.
pub struct DecodedResponse {
pub:
	ok            bool
	error_message string
	queries       []planner.QueryResult
}

// A streaming decoder for length-prefixed frames.
// Feed arbitrary TCP chunks and collect every complete payload.
pub struct FrameDecoder {
pub mut:
	buf []u8
}

fn append_u32_le(mut buf []u8, v u32) {
	for i := 0; i < 4; i++ {
		buf << u8((v >> u32(i * 8)) & u32(0xff))
	}
}

fn read_u32_le(data []u8, offset int) u32 {
	mut v := u32(0)
	for i := 0; i < 4; i++ {
		v |= u32(data[offset + i]) << u32(i * 8)
	}
	return v
}

// Encodes a payload as one length-prefixed frame.
pub fn encode_frame(payload string) []u8 {
	payload_bytes := payload.bytes()
	mut buf := []u8{}
	append_u32_le(mut buf, u32(payload_bytes.len))
	buf << payload_bytes
	return buf
}

// Feeds one TCP chunk and returns every payload completed by it.
// Incomplete trailing bytes stay buffered for the next chunk.
// A length prefix above max_payload_len is a protocol error.
pub fn (mut d FrameDecoder) feed(chunk []u8) ![]string {
	d.buf << chunk
	mut payloads := []string{}
	for d.buf.len >= 4 {
		payload_len := read_u32_le(d.buf, 0)
		if payload_len > u32(max_payload_len) {
			return error('frame payload length ${payload_len} exceeds maximum ${max_payload_len}')
		}
		total := 4 + int(payload_len)
		if d.buf.len < total {
			break
		}
		payloads << d.buf[4..total].bytestr()
		d.buf = d.buf[total..]
	}
	return payloads
}

// Encodes query outcomes as a success response payload.
pub fn encode_success(outcomes []planner.QueryResult) string {
	mut lines := ['OK ${outcomes.len}']
	for outcome in outcomes {
		lines << 'QUERY ${outcome.columns.len} ${outcome.rows.len}'
		lines << 'COLUMNS ${outcome.columns.join(',')}'
		for row in outcome.rows {
			mut encoded := []string{}
			for value in row {
				encoded << types.encode(value)
			}
			lines << 'ROW ${encoded.join(' ')}'
		}
	}
	return lines.join('\n')
}

// Encodes a failure message as an error response payload.
// Newlines in the message are replaced so the payload stays one line.
pub fn encode_error(message string) string {
	return 'ERR ${message.replace('\n', ' ')}'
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

// Decodes a response payload produced by encode_success or encode_error.
// Trailing lines and malformed counts are rejected.
pub fn decode_response(text string) !DecodedResponse {
	lines := text.split('\n')
	if lines.len == 0 {
		return error('invalid response: empty payload')
	}
	first := lines[0]
	if first.starts_with('ERR') {
		if lines.len != 1 {
			return error('invalid response: trailing lines after ERR')
		}
		mut message := ''
		if first.len > 4 {
			message = first[4..]
		}
		return DecodedResponse{
			ok:            false
			error_message: message
			queries:       []planner.QueryResult{}
		}
	}
	parts := first.split(' ')
	if parts.len != 2 || parts[0] != 'OK' {
		return error('invalid response: bad status line')
	}
	nqueries := parse_count(parts[1]) or {
		return error('invalid response: bad query count')
	}
	mut queries := []planner.QueryResult{}
	mut i := 1
	for qi := 0; qi < nqueries; qi++ {
		if i >= lines.len {
			return error('invalid response: truncated query header')
		}
		hparts := lines[i].split(' ')
		i++
		if hparts.len != 3 || hparts[0] != 'QUERY' {
			return error('invalid response: expected QUERY header')
		}
		ncols := parse_count(hparts[1]) or {
			return error('invalid response: bad column count')
		}
		nrows := parse_count(hparts[2]) or {
			return error('invalid response: bad row count')
		}
		if i >= lines.len || !lines[i].starts_with('COLUMNS ') {
			return error('invalid response: expected COLUMNS line')
		}
		col_text := lines[i][8..]
		i++
		mut cols := []string{}
		if col_text.len > 0 {
			cols = col_text.split(',')
		}
		if cols.len != ncols {
			return error('invalid response: column count mismatch')
		}
		mut rows := [][]types.Value{}
		for ri := 0; ri < nrows; ri++ {
			if i >= lines.len {
				return error('invalid response: truncated rows')
			}
			rline := lines[i]
			i++
			if rline != 'ROW' && !rline.starts_with('ROW ') {
				return error('invalid response: expected ROW line')
			}
			mut texts := []string{}
			if rline.len > 4 {
				texts = types.split_values(rline[4..])
			}
			if texts.len != ncols {
				return error('invalid response: row width mismatch')
			}
			mut row := []types.Value{}
			for vtext in texts {
				value := types.decode(vtext)!
				row << value
			}
			rows << row
		}
		queries << planner.QueryResult{
			columns: cols
			rows:    rows
		}
	}
	if i != lines.len {
		return error('invalid response: trailing lines')
	}
	return DecodedResponse{
		ok:            true
		error_message: ''
		queries:       queries
	}
}
