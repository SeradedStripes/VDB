module security

fn test_hash_and_verify_roundtrip() {
	hashed := hash_password('correct horse battery', 1000) or { panic(err.msg()) }
	assert is_password_hash(hashed)
	assert hashed.starts_with('pbkdf2-sha256:1000:')
	assert verify_password(hashed, 'correct horse battery')
	assert !verify_password(hashed, 'wrong horse battery')
}

fn test_random_salt_produces_distinct_hashes() {
	a := hash_password('same password', 1000) or { panic(err.msg()) }
	b := hash_password('same password', 1000) or { panic(err.msg()) }
	assert a != b
	assert verify_password(a, 'same password')
	assert verify_password(b, 'same password')
}

fn test_malformed_hashes_rejected() {
	assert !verify_password('', 'x')
	assert !verify_password('plain text', 'x')
	assert !verify_password('pbkdf2-sha256:1000:zz:zz', 'x')
	assert !verify_password('pbkdf2-sha256:0:00:00', 'x')
	assert !verify_password('pbkdf2-sha256:1000:00:00', 'x')
	assert !verify_password('pbkdf2-sha256:1000', 'x')
}

fn test_hash_rejects_bad_inputs() {
	hash_password('abc', 0) or {
		assert err.msg().contains('iterations')
	}
	hash_password('', 1000) or {
		assert err.msg().contains('empty')
	}
}

fn test_constant_time_string_compare() {
	assert constant_time_equal_string('abc', 'abc')
	assert !constant_time_equal_string('abc', 'abd')
	assert !constant_time_equal_string('abc', 'ab')
	assert !constant_time_equal_string('', 'x')
}

fn test_is_valid_password_hash() {
	hashed := hash_password('abc def ghi', 500) or { panic(err.msg()) }
	assert is_valid_password_hash(hashed)
	assert !is_valid_password_hash('pbkdf2-sha256:500:zz:zz')
	assert !is_valid_password_hash('pbkdf2-sha256:x:00:00')
	assert !is_valid_password_hash('plain')
}
