module security

import crypto.pbkdf2
import crypto.rand
import crypto.sha256
import crypto.subtle
import encoding.hex

// The scheme prefix of stored password hashes.
pub const hash_scheme = 'pbkdf2-sha256'

// The default PBKDF2 iteration count for new password hashes.
pub const default_hash_iterations = 300000

// The salt length in bytes for new password hashes.
pub const hash_salt_len = 16

// The derived key length in bytes for password hashes.
pub const hash_key_len = 32

// Reports whether the text is a stored password hash in the supported format.
pub fn is_password_hash(text string) bool {
	return text.starts_with(hash_scheme + ':')
}

// Compares two byte slices in constant time.
pub fn constant_time_equal(a []u8, b []u8) bool {
	return subtle.constant_time_compare(a, b) == 1
}

// Compares two strings in constant time.
// Length mismatch compares the shorter prefix and always returns false.
pub fn constant_time_equal_string(expected string, provided string) bool {
	expected_bytes := expected.bytes()
	provided_bytes := provided.bytes()
	if expected_bytes.len != provided_bytes.len {
		_ = subtle.constant_time_compare(expected_bytes, expected_bytes)
		return false
	}
	return constant_time_equal(expected_bytes, provided_bytes)
}

fn derive_key(password string, salt []u8, iterations int) ![]u8 {
	return pbkdf2.key(password.bytes(), salt, iterations, hash_key_len, sha256.new())!
}

// Hashes a password with a random salt using PBKDF2-HMAC-SHA256.
// The format is pbkdf2-sha256:<iterations>:<salt hex>:<key hex>.
pub fn hash_password(password string, iterations int) !string {
	if iterations < 1 {
		return error('password hash iterations must be at least 1')
	}
	if password.len == 0 {
		return error('password must not be empty')
	}
	salt := rand.bytes(hash_salt_len)!
	key := derive_key(password, salt, iterations)!
	return '${hash_scheme}:${iterations}:${hex.encode(salt)}:${hex.encode(key)}'
}

// Reports whether the text is a well-formed stored password hash.
// The check validates the scheme, iteration count, salt, and key length without deriving a key.
pub fn is_valid_password_hash(text string) bool {
	if !is_password_hash(text) {
		return false
	}
	parts := text.split(':')
	if parts.len != 4 {
		return false
	}
	if parts[1].int() < 1 {
		return false
	}
	for b in parts[1].bytes() {
		if b < `0` || b > `9` {
			return false
		}
	}
	salt := hex.decode(parts[2]) or { return false }
	key := hex.decode(parts[3]) or { return false }
	return salt.len > 0 && key.len == hash_key_len
}

// Verifies a password against a stored hash in the supported format.
// Malformed stored hashes always fail verification.
pub fn verify_password(stored string, provided string) bool {
	if !is_valid_password_hash(stored) {
		return false
	}
	parts := stored.split(':')
	iterations := parts[1].int()
	salt := hex.decode(parts[2]) or { return false }
	expected_key := hex.decode(parts[3]) or { return false }
	actual_key := derive_key(provided, salt, iterations) or { return false }
	return constant_time_equal(expected_key, actual_key)
}
