module protocol

import planner
import strings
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
	mut buf := strings.new_builder(payload.len + 4)
	n := u32(payload.len)
	buf.write_u8(u8(n & 0xff))
	buf.write_u8(u8((n >> 8) & 0xff))
	buf.write_u8(u8((n >> 16) & 0xff))
	buf.write_u8(u8((n >> 24) & 0xff))
	buf.write_string(payload)
	return unsafe { buf.reuse_as_plain_u8_array() }
}

// Feeds one TCP chunk and returns every payload completed by it.
// Incomplete trailing bytes stay buffered for the next chunk.
// A length prefix above max_payload_len is a protocol error.
pub fn (mut d FrameDecoder) feed(chunk []u8) ![]string {
	// Fast path: with nothing buffered, complete frames are parsed straight from the chunk.
	if d.buf.len == 0 {
		mut payloads := []string{}
		mut start := 0
		for chunk.len - start >= 4 {
			payload_len := read_u32_le(chunk, start)
			if payload_len > u32(max_payload_len) {
				return error('frame payload length ${payload_len} exceeds maximum ${max_payload_len}')
			}
			total := 4 + int(payload_len)
			if chunk.len - start < total {
				break
			}
			payloads << chunk[start + 4..start + total].bytestr()
			start += total
		}
		if start < chunk.len {
			d.buf << chunk[start..]
		}
		return payloads
	}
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
	mut out := strings.new_builder(128)
	out.write_string('OK ${outcomes.len}')
	for outcome in outcomes {
		out.write_string('\nQUERY ${outcome.columns.len} ${outcome.rows.len}\nCOLUMNS ')
		for ci, col in outcome.columns {
			if ci > 0 {
				out.write_u8(`,`)
			}
			out.write_string(col)
		}
		for row in outcome.rows {
			out.write_string('\nROW ')
			for vi, value in row {
				if vi > 0 {
					out.write_u8(` `)
				}
				out.write_string(types.encode(value))
			}
		}
	}
	return out.str()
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

// Returns the line starting at pos and the position just after it.
// A returned position past the end of the text means no further line exists.
fn take_line(text string, pos int) (string, int) {
	if pos > text.len {
		return '', pos
	}
	idx := text[pos..].index('\n') or { return text[pos..], text.len + 1 }
	return text[pos..pos + idx], pos + idx + 1
}

// Decodes a response payload produced by encode_success or encode_error.
// Trailing lines and malformed counts are rejected.
pub fn decode_response(text string) !DecodedResponse {
	first, mut pos := take_line(text, 0)
	if first.starts_with('ERR') {
		if pos <= text.len {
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
	sp1 := first.index(' ') or {
		return error('invalid response: bad status line')
	}
	if first[..sp1] != 'OK' {
		return error('invalid response: bad status line')
	}
	count_text := first[sp1 + 1..]
	if count_text.index(' ') != none {
		return error('invalid response: bad status line')
	}
	nqueries := parse_count(count_text) or {
		return error('invalid response: bad query count')
	}
	mut queries := []planner.QueryResult{}
	for qi := 0; qi < nqueries; qi++ {
		if pos > text.len {
			return error('invalid response: truncated query header')
		}
		header, next_pos := take_line(text, pos)
		pos = next_pos
		hsp1 := header.index(' ') or {
			return error('invalid response: expected QUERY header')
		}
		rest := header[hsp1 + 1..]
		hsp2 := rest.index(' ') or {
			return error('invalid response: expected QUERY header')
		}
		if header[..hsp1] != 'QUERY' || rest[hsp2 + 1..].index(' ') != none {
			return error('invalid response: expected QUERY header')
		}
		ncols := parse_count(rest[..hsp2]) or {
			return error('invalid response: bad column count')
		}
		nrows := parse_count(rest[hsp2 + 1..]) or {
			return error('invalid response: bad row count')
		}
		if pos > text.len {
			return error('invalid response: expected COLUMNS line')
		}
		col_line, after_cols := take_line(text, pos)
		if !col_line.starts_with('COLUMNS ') {
			return error('invalid response: expected COLUMNS line')
		}
		pos = after_cols
		col_text := col_line[8..]
		mut cols := []string{}
		if col_text.len > 0 {
			cols = col_text.split(',')
		}
		if cols.len != ncols {
			return error('invalid response: column count mismatch')
		}
		mut rows := [][]types.Value{}
		for ri := 0; ri < nrows; ri++ {
			if pos > text.len {
				return error('invalid response: truncated rows')
			}
			rline, after_row := take_line(text, pos)
			pos = after_row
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
	if pos <= text.len {
		return error('invalid response: trailing lines')
	}
	return DecodedResponse{
		ok:            true
		error_message: ''
		queries:       queries
	}
}
