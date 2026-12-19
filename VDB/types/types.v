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
