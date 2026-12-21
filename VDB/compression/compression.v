module compression

import compress.deflate

// The magic prefix identifying a compressed block produced by this module.
pub const magic = 'VZC1'

// The byte length of the compressed block header: magic plus original length.
pub const header_len = 8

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

// Reports whether bytes start with the compressed block magic.
pub fn is_compressed(data []u8) bool {
	magic_bytes := magic.bytes()
	if data.len < magic_bytes.len {
		return false
	}
	for i, b in magic_bytes {
		if data[i] != b {
			return false
		}
	}
	return true
}

// Compresses data as a zlib stream behind a magic and original-length header.
pub fn compress(data []u8) ![]u8 {
	compressed := deflate.compress_zlib(data)!
	mut out := []u8{}
	for b in magic.bytes() {
		out << b
	}
	append_u32_le(mut out, u32(data.len))
	out << compressed
	return out
}

// Decompresses a block produced by compress.
// Wrong magic, a truncated block, or a length mismatch is an error.
pub fn decompress(data []u8) ![]u8 {
	if !is_compressed(data) {
		return error('not a compressed block')
	}
	if data.len < header_len {
		return error('compressed block is truncated')
	}
	original_len := int(read_u32_le(data, 4))
	restored := deflate.decompress_zlib(data[header_len..])!
	if restored.len != original_len {
		return error('compressed block length mismatch: expected ${original_len}, got ${restored.len}')
	}
	return restored
}

// Decompresses when the magic is present, otherwise returns a copy of the input.
// This keeps readers compatible with blocks written before compression existed.
pub fn decompress_if_compressed(data []u8) ![]u8 {
	if !is_compressed(data) {
		return data.clone()
	}
	return decompress(data)!
}
