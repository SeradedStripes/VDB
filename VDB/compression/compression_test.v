module compression

fn test_roundtrip() {
	inputs := ['', 'hello', 'TABLE.CREATE users/\n\tid /i64//\nTABLE/\n', 'x'.repeat(10000)]
	for input in inputs {
		compressed := compress(input.bytes()) or { panic(err.msg()) }
		assert is_compressed(compressed)
		restored := decompress(compressed) or { panic(err.msg()) }
		assert restored.bytestr() == input
	}
}

fn test_repetitive_data_shrinks() {
	raw := 'DATA.INSERT INTO users/\n\tname /str/ = "Ada"/\nDATA/\n'.repeat(200)
	compressed := compress(raw.bytes()) or { panic(err.msg()) }
	assert compressed.len < raw.len / 2
}

fn test_decompress_if_compressed_passes_raw_through() {
	raw := 'plain bytes without magic'.bytes()
	out := decompress_if_compressed(raw) or { panic(err.msg()) }
	assert out.bytestr() == 'plain bytes without magic'
	compressed := compress(raw) or { panic(err.msg()) }
	out2 := decompress_if_compressed(compressed) or { panic(err.msg()) }
	assert out2 == raw
}

fn test_errors() {
	decompress('nope'.bytes()) or {
		assert err.msg().contains('not a compressed block')
	}
	mut bad_len := compress('hello world'.bytes()) or { panic(err.msg()) }
	bad_len[4] = u8(99)
	decompress(bad_len) or {
		assert err.msg().contains('length mismatch')
		return
	}
	assert false
}

fn test_corrupt_stream_rejected() {
	mut corrupted := compress('hello hello hello'.bytes()) or { panic(err.msg()) }
	corrupted[corrupted.len - 1] = corrupted[corrupted.len - 1] ^ u8(0xff)
	decompress(corrupted) or {
		assert err.msg().len > 0
		return
	}
	assert false
}
