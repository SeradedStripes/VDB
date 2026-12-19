module vql

// The kind of a single lexical token.
pub enum TokenKind {
	word
	int_lit
	float_lit
	string_lit
	slash
	comma
	dot
	equals
	eqeq
	neq
	lt
	gt
	le
	ge
	lparen
	rparen
	eof
}

// One lexical token with its position in the source program.
pub struct Token {
pub:
	kind         TokenKind
	text         string
	string_value string
	line         int
	indent       int
}

fn is_digit(b u8) bool {
	return b >= `0` && b <= `9`
}

fn is_alpha(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`)
}

fn is_word_char(b u8) bool {
	return is_alpha(b) || is_digit(b) || b == `_`
}

// Tokenizes a complete VQL program.
// Semicolons outside string literals start assembly-style comments running to end of line.
// Indentation at the start of a line must consist of tabs only.
pub fn tokenize(input string) ![]Token {
	mut tokens := []Token{}
	lines := input.split('\n')
	for idx, line in lines {
		line_no := idx + 1
		mut i := 0
		mut indent := 0
		for i < line.len && line[i] == `\t` {
			indent++
			i++
		}
		if i >= line.len {
			continue
		}
		if line[i..].trim_space().len == 0 {
			continue
		}
		if line[i] == `;` {
			continue
		}
		if line[i] == ` ` {
			return error('line ${line_no}: indentation must use tabs, not spaces')
		}
		for i < line.len {
			b := line[i]
			col := i + 1
			if b == ` ` || b == `\t` || b == u8(13) {
				i++
				continue
			}
			if b == `;` {
				break
			}
			if b == `/` {
				tokens << Token{
					kind:   .slash
					text:   '/'
					line:   line_no
					indent: indent
				}
				i++
				continue
			}
			if b == `,` {
				tokens << Token{
					kind:   .comma
					text:   ','
					line:   line_no
					indent: indent
				}
				i++
				continue
			}
			if b == `.` {
				tokens << Token{
					kind:   .dot
					text:   '.'
					line:   line_no
					indent: indent
				}
				i++
				continue
			}
			if b == `(` {
				tokens << Token{
					kind:   .lparen
					text:   '('
					line:   line_no
					indent: indent
				}
				i++
				continue
			}
			if b == `)` {
				tokens << Token{
					kind:   .rparen
					text:   ')'
					line:   line_no
					indent: indent
				}
				i++
				continue
			}
			if b == `=` {
				if i + 1 < line.len && line[i + 1] == `=` {
					tokens << Token{
						kind:   .eqeq
						text:   '=='
						line:   line_no
						indent: indent
					}
					i += 2
				} else {
					tokens << Token{
						kind:   .equals
						text:   '='
						line:   line_no
						indent: indent
					}
					i++
				}
				continue
			}
			if b == `!` {
				if i + 1 < line.len && line[i + 1] == `=` {
					tokens << Token{
						kind:   .neq
						text:   '!='
						line:   line_no
						indent: indent
					}
					i += 2
					continue
				}
				return error('line ${line_no} col ${col}: unexpected !, did you mean !=')
			}
			if b == `<` {
				if i + 1 < line.len && line[i + 1] == `=` {
					tokens << Token{
						kind:   .le
						text:   '<='
						line:   line_no
						indent: indent
					}
					i += 2
				} else {
					tokens << Token{
						kind:   .lt
						text:   '<'
						line:   line_no
						indent: indent
					}
					i++
				}
				continue
			}
			if b == `>` {
				if i + 1 < line.len && line[i + 1] == `=` {
					tokens << Token{
						kind:   .ge
						text:   '>='
						line:   line_no
						indent: indent
					}
					i += 2
				} else {
					tokens << Token{
						kind:   .gt
						text:   '>'
						line:   line_no
						indent: indent
					}
					i++
				}
				continue
			}
			if b == `"` {
				start := i
				i++
				mut decoded := ''
				mut seg_start := i
				mut closed := false
				for i < line.len {
					c := line[i]
					if c == `"` {
						decoded += line[seg_start..i]
						i++
						closed = true
						break
					}
					if c == `\\` {
						decoded += line[seg_start..i]
						if i + 1 >= line.len {
							return error('line ${line_no} col ${col}: unterminated string literal')
						}
						e := line[i + 1]
						if e == `n` {
							decoded += '\n'
						} else if e == `t` {
							decoded += '\t'
						} else if e == `"` {
							decoded += '"'
						} else if e == `\\` {
							decoded += '\\'
						} else {
							return error('line ${line_no} col ${i + 1}: invalid string escape')
						}
						i += 2
						seg_start = i
						continue
					}
					i++
				}
				if !closed {
					return error('line ${line_no} col ${col}: unterminated string literal')
				}
				tokens << Token{
					kind:         .string_lit
					text:         line[start..i]
					string_value: decoded
					line:         line_no
					indent:       indent
				}
				continue
			}
			if is_digit(b) || (b == `-` && i + 1 < line.len && is_digit(line[i + 1])) {
				start := i
				if b == `-` {
					i++
				}
				for i < line.len && is_digit(line[i]) {
					i++
				}
				mut is_float := false
				if i < line.len && line[i] == `.` {
					if i + 1 >= line.len || !is_digit(line[i + 1]) {
						return error('line ${line_no} col ${col}: malformed float literal, digits are required on both sides of the decimal point')
					}
					is_float = true
					i++
					for i < line.len && is_digit(line[i]) {
						i++
					}
				}
				mut kind := TokenKind.int_lit
				if is_float {
					kind = .float_lit
				}
				tokens << Token{
					kind:   kind
					text:   line[start..i]
					line:   line_no
					indent: indent
				}
				continue
			}
			if b == `-` {
				return error('line ${line_no} col ${col}: unexpected -, a negative number needs digits')
			}
			if is_alpha(b) || b == `_` {
				start := i
				for i < line.len && is_word_char(line[i]) {
					i++
				}
				tokens << Token{
					kind:   .word
					text:   line[start..i]
					line:   line_no
					indent: indent
				}
				continue
			}
			return error('line ${line_no} col ${col}: unexpected character with byte value ${b}')
		}
	}
	tokens << Token{
		kind:   .eof
		line:   lines.len
		indent: 0
	}
	return tokens
}
