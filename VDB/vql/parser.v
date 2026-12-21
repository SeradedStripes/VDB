module vql

const max_f64 = 1.7976931348623157e308

struct SourceLine {
	num    int
	indent int
mut:
	tokens []Token
}

fn group_lines(tokens []Token) []SourceLine {
	mut lines := []SourceLine{}
	for tok in tokens {
		if tok.kind == .eof {
			continue
		}
		if lines.len > 0 && lines[lines.len - 1].num == tok.line {
			mut cur := lines[lines.len - 1]
			cur.tokens << tok
			lines[lines.len - 1] = cur
		} else {
			lines << SourceLine{
				num:    tok.line
				indent: tok.indent
				tokens: [tok]
			}
		}
	}
	return lines
}

fn is_valid_ident(s string) bool {
	if s.len == 0 {
		return false
	}
	first := s[0]
	if first < `a` || first > `z` {
		return false
	}
	for i := 1; i < s.len; i++ {
		c := s[i]
		if (c < `a` || c > `z`) && (c < `0` || c > `9`) && c != `_` {
			return false
		}
	}
	return true
}

fn parse_i64_checked(text string) ?i64 {
	mut neg := false
	mut i := 0
	if text.len > 0 && text[0] == `-` {
		neg = true
		i = 1
	}
	mut limit := u64(9223372036854775807)
	if neg {
		limit = u64(9223372036854775808)
	}
	mut acc := u64(0)
	for i < text.len {
		d := u64(text[i] - `0`)
		if acc > (limit - d) / 10 {
			return none
		}
		acc = acc * 10 + d
		i++
	}
	if neg {
		if acc == u64(9223372036854775808) {
			return -9223372036854775807 - 1
		}
		return -i64(acc)
	}
	return i64(acc)
}

fn describe_token(t Token) string {
	if t.kind == .eof {
		return 'end of line'
	}
	return "'${t.text}'"
}

struct Cursor {
mut:
	toks []Token
	pos  int
	num  int
}

fn (mut c Cursor) peek_kind() TokenKind {
	if c.pos >= c.toks.len {
		return .eof
	}
	return c.toks[c.pos].kind
}

fn (mut c Cursor) peek_text() string {
	if c.pos >= c.toks.len {
		return ''
	}
	return c.toks[c.pos].text
}

fn (mut c Cursor) next_tok() !Token {
	if c.pos >= c.toks.len {
		return error('line ${c.num}: unexpected end of line')
	}
	t := c.toks[c.pos]
	c.pos++
	return t
}

fn (mut c Cursor) expect_word(w string) ! {
	t := c.next_tok()!
	if t.kind != .word || t.text != w {
		return error('line ${c.num}: expected ${w} but found ${describe_token(t)}')
	}
}

fn (mut c Cursor) expect_kind(kind TokenKind, what string) !Token {
	t := c.next_tok()!
	if t.kind != kind {
		return error('line ${c.num}: expected ${what} but found ${describe_token(t)}')
	}
	return t
}

fn (mut c Cursor) expect_end() ! {
	if c.pos < c.toks.len {
		return error('line ${c.num}: unexpected ${describe_token(c.toks[c.pos])} after terminator')
	}
}

// Parses an identifier with an optional table qualifier, as in `name` or `users.name`.
fn (mut c Cursor) expect_column_ref() !string {
	first := c.expect_ident()!
	if c.peek_kind() == .dot {
		c.next_tok()!
		second := c.expect_ident()!
		return '${first}.${second}'
	}
	return first
}

fn (mut c Cursor) expect_ident() !string {
	t := c.next_tok()!
	if t.kind != .word || !is_valid_ident(t.text) {
		return error('line ${c.num}: expected a lowercase identifier but found ${describe_token(t)}')
	}
	return t.text
}

fn (mut c Cursor) parse_type_marker() !ValType {
	c.expect_kind(.slash, "'/' before type name")!
	t := c.next_tok()!
	mut typ := ValType.int
	if t.kind != .word {
		return error('line ${c.num}: expected a type name but found ${describe_token(t)}')
	}
	match t.text {
		'i64' { typ = .int }
		'str' { typ = .string }
		'bool' { typ = .bool }
		'f64' { typ = .float }
		else {
			return error('line ${c.num}: unknown type ${describe_token(t)}, expected i64, str, bool, or f64')
		}
	}
	c.expect_kind(.slash, "'/' after type name")!
	return typ
}

fn (mut c Cursor) parse_literal(typ ValType) !Literal {
	t := c.next_tok()!
	match typ {
		.int {
			if t.kind != .int_lit {
				return error('line ${c.num}: expected an i64 integer literal but found ${describe_token(t)}')
			}
			v := parse_i64_checked(t.text) or {
				return error('line ${c.num}: integer literal ${t.text} is out of i64 range')
			}
			return Literal{
				typ:       ValType.int
				int_value: v
			}
		}
		.string {
			if t.kind != .string_lit {
				return error('line ${c.num}: expected a string literal but found ${describe_token(t)}')
			}
			return Literal{
				typ:          ValType.string
				string_value: t.string_value
			}
		}
		.bool {
			if t.kind != .word || (t.text != 'true' && t.text != 'false') {
				return error('line ${c.num}: expected a bool literal (true or false) but found ${describe_token(t)}')
			}
			return Literal{
				typ:        ValType.bool
				bool_value: t.text == 'true'
			}
		}
		.float {
			if t.kind != .float_lit {
				return error('line ${c.num}: expected an f64 float literal with a decimal point but found ${describe_token(t)}')
			}
			fv := t.text.f64()
			if fv > max_f64 || fv < -max_f64 {
				return error('line ${c.num}: float literal ${t.text} is out of f64 range')
			}
			return Literal{
				typ:         ValType.float
				float_value: fv
			}
		}
	}
}

fn (mut c Cursor) parse_typed_assign() !TypedAssign {
	column := c.expect_ident()!
	typ := c.parse_type_marker()!
	c.expect_kind(.equals, "'=' in typed assignment")!
	value := c.parse_literal(typ)!
	return TypedAssign{
		column: column
		typ:    typ
		value:  value
	}
}

fn (mut c Cursor) parse_comparison() !Comparison {
	column := c.expect_column_ref()!
	typ := c.parse_type_marker()!
	op_tok := c.next_tok()!
	if op_tok.kind == .word && op_tok.text == 'LIKE' {
		if typ != ValType.string {
			return error('line ${c.num}: LIKE requires a str operand, found ${typ.str()}')
		}
		pattern := c.parse_literal(typ)!
		return Comparison{
			column: column
			typ:    typ
			op:     .like
			value:  pattern
		}
	}
	mut op := CmpOp.eq
	match op_tok.kind {
		.eqeq { op = .eq }
		.neq { op = .ne }
		.lt { op = .lt }
		.gt { op = .gt }
		.le { op = .le }
		.ge { op = .ge }
		else {
			return error('line ${c.num}: expected a comparison operator (==, !=, <, >, <=, >=) but found ${describe_token(op_tok)}')
		}
	}
	value := c.parse_literal(typ)!
	return Comparison{
		column: column
		typ:    typ
		op:     op
		value:  value
	}
}

fn (mut c Cursor) parse_condition_factor() !CondNode {
	if c.peek_kind() == .lparen {
		c.next_tok()!
		if c.peek_kind() == .rparen {
			return error('line ${c.num}: empty condition group, expected at least one comparison inside brackets')
		}
		inner := c.parse_condition()!
		c.expect_kind(.rparen, "')' to close condition group")!
		return CondNode(GroupCondition{
			cond: inner
		})
	}
	if c.peek_kind() == .word && is_valid_ident(c.peek_text()) {
		// Look ahead for `column /type/ IN (...)` without consuming on mismatch.
		saved := c.pos
		column := c.expect_column_ref()!
		typ := c.parse_type_marker() or {
			c.pos = saved
			cmp := c.parse_comparison()!
			return CondNode(cmp)
		}
		if c.peek_kind() == .word && c.peek_text() == 'IN' {
			c.next_tok()!
			c.expect_kind(.lparen, "'(' after IN")!
			mut values := []Literal{}
			for {
				if c.peek_kind() == .rparen {
					break
				}
				values << c.parse_literal(typ)!
				if c.peek_kind() == .comma {
					c.next_tok()!
					continue
				}
				break
			}
			c.expect_kind(.rparen, "')' after IN list")!
			if values.len == 0 {
				return error('line ${c.num}: IN requires at least one value')
			}
			return CondNode(InCondition{
				column: column
				typ:    typ
				values: values
			})
		}
		c.pos = saved
	}
	cmp := c.parse_comparison()!
	return CondNode(cmp)
}

fn (mut c Cursor) parse_condition() !Condition {
	mut nodes := []CondNode{}
	mut joins := []LogicOp{}
	nodes << c.parse_condition_factor()!
	for c.peek_kind() == .word && (c.peek_text() == 'AND' || c.peek_text() == 'OR') {
		word := c.next_tok()!
		if word.text == 'AND' {
			joins << LogicOp.and_op
		} else {
			joins << LogicOp.or_op
		}
		nodes << c.parse_condition_factor()!
	}
	mut has_and := false
	mut has_or := false
	for join in joins {
		if join == LogicOp.and_op {
			has_and = true
		} else {
			has_or = true
		}
	}
	if has_and && has_or {
		return error('line ${c.num}: mixed AND and OR conditions require brackets, write (A AND B) OR C or A AND (B OR C)')
	}
	return Condition{
		nodes: nodes
		joins: joins
	}
}

fn is_closer(line SourceLine, ns string) bool {
	return line.tokens.len == 2 && line.tokens[0].kind == .word && line.tokens[0].text == ns
		&& line.tokens[1].kind == .slash
}

fn header_parts(line SourceLine) (string, string) {
	if line.tokens.len >= 3 && line.tokens[0].kind == .word && line.tokens[1].kind == .dot
		&& line.tokens[2].kind == .word {
		return line.tokens[0].text, line.tokens[2].text
	}
	return '', ''
}

fn check_namespace(ns string, line SourceLine) ! {
	if ns == 'TABLE' || ns == 'DATA' || ns == 'INDEX' || ns == 'TX' {
		return
	}
	if ns == 'STORAGE' {
		return error('line ${line.num}: namespace ${ns} is reserved and not available in Milestone 1')
	}
	return error('line ${line.num}: unknown namespace ${ns}, expected TABLE, DATA, INDEX, or TX')
}

struct Parser {
	lines []SourceLine
mut:
	pos int
}

fn (mut p Parser) make_cursor(line SourceLine) Cursor {
	return Cursor{
		toks: line.tokens
		pos:  0
		num:  line.num
	}
}

fn (mut c Cursor) parse_column_constraints(mut col ColumnDef) ! {
	typ := col.typ
	name := col.name
	mut seen_primary := false
	mut seen_unique := false
	mut seen_not_null := false
	mut seen_null := false
	mut seen_default := false
	for c.peek_kind() == .word {
		word := c.peek_text()
		if word == 'PRIMARY' {
			if seen_primary {
				return error('line ${c.num}: duplicate PRIMARY KEY constraint on column ${name}')
			}
			if seen_null {
				return error('line ${c.num}: primary key column ${name} cannot be NULL')
			}
			c.next_tok()!
			c.expect_word('KEY')!
			col.primary_key = true
			col.nullable = false
			seen_primary = true
		} else if word == 'UNIQUE' {
			if seen_unique {
				return error('line ${c.num}: duplicate UNIQUE constraint on column ${name}')
			}
			c.next_tok()!
			col.unique = true
			seen_unique = true
		} else if word == 'NOT' {
			if seen_not_null {
				return error('line ${c.num}: duplicate NOT NULL constraint on column ${name}')
			}
			if seen_null {
				return error('line ${c.num}: column ${name} cannot be both NULL and NOT NULL')
			}
			c.next_tok()!
			c.expect_word('NULL')!
			col.nullable = false
			seen_not_null = true
		} else if word == 'NULL' {
			if seen_not_null {
				return error('line ${c.num}: column ${name} cannot be both NULL and NOT NULL')
			}
			if seen_primary {
				return error('line ${c.num}: primary key column ${name} cannot be NULL')
			}
			c.next_tok()!
			col.nullable = true
			seen_null = true
		} else if word == 'CHECK' {
			c.next_tok()!
			check_cond := c.parse_condition()!
			col.checks << check_cond
		} else if word == 'DEFAULT' {
			if seen_default {
				return error('line ${c.num}: duplicate DEFAULT constraint on column ${name}')
			}
			c.next_tok()!
			col.default_value = c.parse_literal(typ)!
			col.has_default = true
			seen_default = true
		} else {
			break
		}
	}
}

fn (mut p Parser) parse_create_block(base int) !Statement {
	header := p.lines[p.pos]
	mut hc := p.make_cursor(header)
	hc.expect_word('TABLE')!
	hc.expect_kind(.dot, "'.'")!
	hc.expect_word('CREATE')!
	table := hc.expect_ident()!
	hc.expect_kind(.slash, "'/' terminator")!
	hc.expect_end()!
	p.pos++
	mut columns := []ColumnDef{}
	mut seen := []string{}
	mut primary_seen := false
	mut closer_num := header.num
	for {
		if p.pos >= p.lines.len {
			return error('line ${header.num}: unterminated TABLE.CREATE block, expected TABLE/')
		}
		line := p.lines[p.pos]
		if line.indent == base {
			if !is_closer(line, 'TABLE') {
				return error('line ${line.num}: expected a column definition or TABLE/ to close TABLE.CREATE')
			}
			closer_num = line.num
			p.pos++
			break
		}
		if line.indent != base + 1 {
			return error('line ${line.num}: TABLE.CREATE column lines must be indented by exactly one tab')
		}
		mut c := p.make_cursor(line)
		name := c.expect_ident()!
		if name in seen {
			return error('line ${line.num}: duplicate column ${name} in TABLE.CREATE')
		}
		seen << name
		typ := c.parse_type_marker()!
		mut col := ColumnDef{
			name: name
			typ:  typ
		}
		c.parse_column_constraints(mut col)!
		c.expect_kind(.slash, 'separate terminator')!
		c.expect_end()!
		if col.primary_key {
			if primary_seen {
				return error('line ${line.num}: multiple primary keys in table ${table}')
			}
			primary_seen = true
		}
		columns << col
		p.pos++
	}
	if columns.len == 0 {
		return error('line ${closer_num}: TABLE.CREATE must define at least one column')
	}
	return Statement(CreateTable{
		table:   table
		columns: columns
	})
}

fn (mut p Parser) parse_insert_block(base int) !Statement {
	header := p.lines[p.pos]
	mut hc := p.make_cursor(header)
	hc.expect_word('DATA')!
	hc.expect_kind(.dot, "'.'")!
	hc.expect_word('INSERT')!
	hc.expect_word('INTO')!
	table := hc.expect_ident()!
	hc.expect_kind(.slash, "'/' terminator")!
	hc.expect_end()!
	p.pos++
	mut assignments := []TypedAssign{}
	mut seen := []string{}
	mut closer_num := header.num
	for {
		if p.pos >= p.lines.len {
			return error('line ${header.num}: unterminated DATA.INSERT block, expected DATA/')
		}
		line := p.lines[p.pos]
		if line.indent == base {
			if !is_closer(line, 'DATA') {
				return error('line ${line.num}: expected an assignment or DATA/ to close DATA.INSERT')
			}
			closer_num = line.num
			p.pos++
			break
		}
		if line.indent != base + 1 {
			return error('line ${line.num}: DATA.INSERT assignment lines must be indented by exactly one tab')
		}
		mut c := p.make_cursor(line)
		assign := c.parse_typed_assign()!
		if assign.column in seen {
			return error('line ${line.num}: duplicate assignment for column ${assign.column} in DATA.INSERT')
		}
		seen << assign.column
		c.expect_kind(.slash, "'/' terminator")!
		c.expect_end()!
		assignments << assign
		p.pos++
	}
	if assignments.len == 0 {
		return error('line ${closer_num}: DATA.INSERT must contain at least one assignment')
	}
	return Statement(Insert{
		table:       table
		assignments: assignments
	})
}

fn agg_func_from_word(word string) ?AggFunc {
	match word {
		'COUNT' { return AggFunc.count }
		'SUM' { return AggFunc.sum }
		'MIN' { return AggFunc.min }
		'MAX' { return AggFunc.max }
		'AVG' { return AggFunc.avg }
		else { return none }
	}
}

fn (mut p Parser) parse_query_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('DATA')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('QUERY')!
	mut distinct := false
	if c.peek_text() == 'DISTINCT' {
		c.next_tok()!
		distinct = true
	}
	mut all := false
	mut columns := []string{}
	mut aggregates := []Aggregate{}
	if c.peek_text() == 'ALL' {
		c.next_tok()!
		all = true
	} else {
		for {
			if func := agg_func_from_word(c.peek_text()) {
				c.next_tok()!
				mut agg := Aggregate{
					func: func
				}
				if func == AggFunc.count && c.peek_text() == 'ALL' {
					c.next_tok()!
					agg.all = true
				} else {
					agg.column = c.expect_ident()!
				}
				for existing in aggregates {
					if existing.func == agg.func && existing.column == agg.column
						&& existing.all == agg.all {
						return error('line ${line.num}: duplicate aggregate in DATA.QUERY')
					}
				}
				aggregates << agg
			} else {
				name := c.expect_column_ref()!
				if name in columns {
					return error('line ${line.num}: duplicate column ${name} in DATA.QUERY')
				}
				columns << name
			}
			if c.peek_kind() != .comma {
				break
			}
			c.next_tok()!
		}
	}
	c.expect_word('FROM')!
	table := c.expect_ident()!
	mut joins := []JoinClause{}
	mut joined_tables := [table]
	for c.peek_text() in ['JOIN', 'INNER', 'LEFT'] {
		mut kind := JoinKind.inner
		if c.peek_text() == 'LEFT' {
			c.next_tok()!
			kind = .left
		} else if c.peek_text() == 'INNER' {
			c.next_tok()!
		}
		c.expect_word('JOIN')!
		join_table := c.expect_ident()!
		if join_table in joined_tables {
			return error('line ${line.num}: self joins are not supported')
		}
		joined_tables << join_table
		c.expect_word('ON')!
		left_column := c.expect_column_ref()!
		typ := c.parse_type_marker()!
		c.expect_kind(.eqeq, "'==' in JOIN ON condition")!
		right_column := c.expect_column_ref()!
		joins << JoinClause{
			table:        join_table
			kind:         kind
			left_column:  left_column
			typ:          typ
			right_column: right_column
		}
	}
	if joins.len > 0 && aggregates.len > 0 {
		return error('line ${line.num}: aggregates are not supported with JOIN')
	}
	mut cond := ?Condition(none)
	if c.peek_text() == 'WHERE' {
		c.next_tok()!
		cond = c.parse_condition()!
	}
	mut group_by := []string{}
	if c.peek_text() == 'GROUP' {
		c.next_tok()!
		c.expect_word('BY')!
		for {
			name := c.expect_ident()!
			if name in group_by {
				return error('line ${line.num}: duplicate column ${name} in GROUP BY')
			}
			group_by << name
			if c.peek_kind() != .comma {
				break
			}
			c.next_tok()!
		}
		if aggregates.len == 0 {
			return error('line ${line.num}: GROUP BY requires at least one aggregate in DATA.QUERY')
		}
		for name in columns {
			if name !in group_by {
				return error('line ${line.num}: column ${name} must appear in GROUP BY')
			}
		}
		for name in group_by {
			if name !in columns {
				return error('line ${line.num}: column ${name} in GROUP BY must be selected')
			}
		}
	} else if aggregates.len > 0 && columns.len > 0 {
		return error('line ${line.num}: plain columns and aggregates require GROUP BY')
	}
	if distinct && aggregates.len > 0 {
		return error('line ${line.num}: DISTINCT is not allowed with aggregates')
	}
	mut having := ?Having(none)
	if c.peek_text() == 'HAVING' {
		c.next_tok()!
		if aggregates.len == 0 {
			return error('line ${line.num}: HAVING requires an aggregate in DATA.QUERY')
		}
		having_func := agg_func_from_word(c.peek_text()) or {
			return error('line ${line.num}: HAVING requires an aggregate condition')
		}
		c.next_tok()!
		mut having_agg := Aggregate{
			func: having_func
		}
		if having_func == AggFunc.count && c.peek_text() == 'ALL' {
			c.next_tok()!
			having_agg.all = true
		} else {
			having_agg.column = c.expect_ident()!
		}
		mut having_selected := false
		for existing in aggregates {
			if existing.func == having_agg.func && existing.column == having_agg.column
				&& existing.all == having_agg.all {
				having_selected = true
			}
		}
		if !having_selected {
			return error('line ${line.num}: HAVING aggregate must also appear in the select list')
		}
		having_typ := c.parse_type_marker()!
		having_op_tok := c.next_tok()!
		mut having_op := CmpOp.eq
		match having_op_tok.kind {
			.eqeq { having_op = .eq }
			.neq { having_op = .ne }
			.lt { having_op = .lt }
			.gt { having_op = .gt }
			.le { having_op = .le }
			.ge { having_op = .ge }
			else {
				return error('line ${line.num}: expected a comparison operator in HAVING but found ${describe_token(having_op_tok)}')
			}
		}
		having_value := c.parse_literal(having_typ)!
		having = Having{
			func:   having_agg.func
			column: having_agg.column
			all:    having_agg.all
			typ:    having_typ
			op:     having_op
			value:  having_value
		}
	}
	mut order_by := ?OrderBy(none)
	if c.peek_text() == 'ORDER' {
		c.next_tok()!
		c.expect_word('BY')!
		order_column := c.expect_column_ref()!
		mut order := SortOrder.asc
		if c.peek_text() == 'DESC' {
			c.next_tok()!
			order = .desc
		} else if c.peek_text() == 'ASC' {
			c.next_tok()!
			order = .asc
		}
		if aggregates.len > 0 {
			return error('line ${line.num}: ORDER BY is not allowed with aggregates')
		}
		order_by = OrderBy{
			column: order_column
			order:  order
		}
	}
	mut limit := ?int(none)
	if c.peek_text() == 'LIMIT' {
		c.next_tok()!
		limit_tok := c.next_tok()!
		if limit_tok.kind != .int_lit || limit_tok.text.starts_with('-') {
			return error('line ${line.num}: LIMIT requires a non-negative integer literal')
		}
		limit_value := parse_i64_checked(limit_tok.text) or {
			return error('line ${line.num}: LIMIT is out of range')
		}
		if limit_value > i64(2147483647) {
			return error('line ${line.num}: LIMIT is out of range')
		}
		limit = int(limit_value)
	}
	mut offset := ?int(none)
	if c.peek_text() == 'OFFSET' {
		c.next_tok()!
		if limit == none {
			return error('line ${line.num}: OFFSET requires LIMIT')
		}
		offset_tok := c.next_tok()!
		if offset_tok.kind != .int_lit || offset_tok.text.starts_with('-') {
			return error('line ${line.num}: OFFSET requires a non-negative integer literal')
		}
		offset_value := parse_i64_checked(offset_tok.text) or {
			return error('line ${line.num}: OFFSET is out of range')
		}
		if offset_value > i64(2147483647) {
			return error('line ${line.num}: OFFSET is out of range')
		}
		offset = int(offset_value)
	}
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(Query{
		table:      table
		columns:    columns
		all:        all
		distinct:   distinct
		joins:      joins
		aggregates: aggregates
		group_by:   group_by
		having:     having
		order_by:   order_by
		limit:      limit
		offset:     offset
		cond:       cond
	})
}

fn (mut p Parser) parse_update_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('DATA')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('UPDATE')!
	table := c.expect_ident()!
	c.expect_word('SET')!
	mut assignments := []TypedAssign{}
	mut seen := []string{}
	for {
		assign := c.parse_typed_assign()!
		if assign.column in seen {
			return error('line ${line.num}: duplicate assignment for column ${assign.column} in DATA.UPDATE')
		}
		seen << assign.column
		assignments << assign
		if c.peek_kind() != .comma {
			break
		}
		c.next_tok()!
	}
	if c.peek_kind() == .slash {
		return error('line ${line.num}: DATA.UPDATE requires a WHERE clause')
	}
	c.expect_word('WHERE')!
	cond := c.parse_condition()!
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(Update{
		table:       table
		assignments: assignments
		cond:        cond
	})
}

fn (mut p Parser) parse_delete_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('DATA')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('DELETE')!
	c.expect_word('FROM')!
	table := c.expect_ident()!
	if c.peek_kind() == .slash {
		return error('line ${line.num}: DATA.DELETE requires a WHERE clause')
	}
	c.expect_word('WHERE')!
	cond := c.parse_condition()!
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(Delete{
		table: table
		cond:  cond
	})
}

fn (mut p Parser) parse_describe_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('TABLE')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('DESCRIBE')!
	table := c.expect_ident()!
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(Describe{
		table: table
	})
}

fn (mut p Parser) parse_drop_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('TABLE')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('DROP')!
	table := c.expect_ident()!
	if c.peek_kind() == .slash {
		return error('line ${line.num}: TABLE.DROP requires the CONFIRM operand')
	}
	c.expect_word('CONFIRM')!
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(DropTable{
		table: table
	})
}

fn (mut p Parser) parse_index_create_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('INDEX')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('CREATE')!
	name := c.expect_ident()!
	c.expect_word('ON')!
	table := c.expect_ident()!
	c.expect_kind(.lparen, "'(' before column name")!
	column := c.expect_ident()!
	c.expect_kind(.rparen, "')' after column name")!
	mut kind := IndexKind.hash
	if c.peek_text() == 'BTREE' {
		c.next_tok()!
		kind = .btree
	}
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(CreateIndex{
		name:   name
		table:  table
		column: column
		kind:   kind
	})
}

fn (mut p Parser) parse_index_drop_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('INDEX')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('DROP')!
	name := c.expect_ident()!
	c.expect_kind(.slash, "'/' terminator")!
	c.expect_end()!
	return Statement(DropIndex{
		name: name
	})
}

fn (mut p Parser) parse_data_instruction(base int) !Statement {
	line := p.lines[p.pos]
	if line.indent != base {
		return error('line ${line.num}: instruction must be indented by exactly ${base} tab(s) here')
	}
	ns, op := header_parts(line)
	if ns == '' {
		return error('line ${line.num}: expected a NAMESPACE.OPCODE instruction')
	}
	check_namespace(ns, line)!
	if ns == 'TABLE' {
		return error('line ${line.num}: TABLE instructions are not allowed inside a TX block in Milestone 1')
	}
	if ns == 'INDEX' {
		return error('line ${line.num}: INDEX instructions are not allowed inside a TX block in Milestone 1')
	}
	if ns == 'TX' {
		return error('line ${line.num}: nested TX blocks are not allowed')
	}
	if op == 'INSERT' {
		return p.parse_insert_block(base)
	}
	if op == 'QUERY' {
		stmt := p.parse_query_line(line)!
		p.pos++
		return stmt
	}
	if op == 'UPDATE' {
		stmt := p.parse_update_line(line)!
		p.pos++
		return stmt
	}
	if op == 'DELETE' {
		stmt := p.parse_delete_line(line)!
		p.pos++
		return stmt
	}
	return error('line ${line.num}: unknown DATA opcode ${op}, expected INSERT, QUERY, UPDATE, or DELETE')
}

fn (mut p Parser) parse_tx_block(base int) !Statement {
	header := p.lines[p.pos]
	mut hc := p.make_cursor(header)
	hc.expect_word('TX')!
	hc.expect_kind(.dot, "'.'")!
	hc.expect_word('BEGIN')!
	hc.expect_kind(.slash, "'/' terminator")!
	hc.expect_end()!
	p.pos++
	mut body := []Statement{}
	mut outcome := ?TxOutcome(none)
	mut outcome_seen := false
	mut closer_num := header.num
	for {
		if p.pos >= p.lines.len {
			return error('line ${header.num}: unterminated TX block, expected TX.COMMIT/ or TX.ROLLBACK/ followed by TX/')
		}
		line := p.lines[p.pos]
		if line.indent == base {
			if !is_closer(line, 'TX') {
				return error('line ${line.num}: expected a transaction body line or TX/ to close the TX block')
			}
			if !outcome_seen {
				return error('line ${line.num}: TX block closed by TX/ without TX.COMMIT/ or TX.ROLLBACK/')
			}
			closer_num = line.num
			p.pos++
			break
		}
		if line.indent != base + 1 {
			return error('line ${line.num}: TX body lines must be indented by exactly one tab')
		}
		ns, op := header_parts(line)
		if ns == 'TX' && (op == 'COMMIT' || op == 'ROLLBACK') {
			if outcome_seen {
				return error('line ${line.num}: duplicate transaction outcome, only one of TX.COMMIT/ or TX.ROLLBACK/ is allowed')
			}
			mut c := p.make_cursor(line)
			c.expect_word('TX')!
			c.expect_kind(.dot, "'.'")!
			c.expect_word(op)!
			c.expect_kind(.slash, "'/' terminator")!
			c.expect_end()!
			if op == 'COMMIT' {
				outcome = TxOutcome.commit
			} else {
				outcome = TxOutcome.rollback
			}
			outcome_seen = true
			p.pos++
			continue
		}
		if outcome_seen {
			return error('line ${line.num}: instruction after the transaction outcome line inside a TX block')
		}
		body << p.parse_data_instruction(base + 1)!
	}
	if body.len == 0 {
		return error('line ${closer_num}: TX block must contain at least one DATA instruction')
	}
	final_outcome := outcome or {
		return error('line ${closer_num}: TX block closed without an outcome')
	}
	return Statement(TxBlock{
		outcome:    final_outcome
		statements: body
	})
}

fn (mut p Parser) parse_alter_line(line SourceLine) !Statement {
	mut c := p.make_cursor(line)
	c.expect_word('TABLE')!
	c.expect_kind(.dot, "'.'")!
	c.expect_word('ALTER')!
	table := c.expect_ident()!
	action := c.next_tok()!
	if action.kind != .word {
		return error('line ${line.num}: expected ALTER action but found ${describe_token(action)}')
	}
	if action.text == 'ADD' {
		c.expect_word('COLUMN')!
		name := c.expect_ident()!
		typ := c.parse_type_marker()!
		mut col := ColumnDef{
			name: name
			typ:  typ
		}
		c.parse_column_constraints(mut col)!
		c.expect_kind(.slash, 'separate terminator')!
		c.expect_end()!
		return Statement(AddColumn{
			table:  table
			column: col
		})
	}
	if action.text == 'DROP' {
		c.expect_word('COLUMN')!
		column := c.expect_ident()!
		c.expect_kind(.slash, "'/' terminator")!
		c.expect_end()!
		return Statement(DropColumn{
			table:  table
			column: column
		})
	}
	if action.text == 'RENAME' {
		c.expect_word('COLUMN')!
		old_name := c.expect_ident()!
		c.expect_word('TO')!
		new_name := c.expect_ident()!
		c.expect_kind(.slash, "'/' terminator")!
		c.expect_end()!
		return Statement(RenameColumn{
			table:    table
			old_name: old_name
			new_name: new_name
		})
	}
	return error('line ${line.num}: unknown TABLE ALTER action ${action.text}, expected ADD, DROP, or RENAME')
}

fn (mut p Parser) parse_top_instruction() !Statement {
	line := p.lines[p.pos]
	if line.indent != 0 {
		return error('line ${line.num}: top-level instructions must not be indented')
	}
	ns, op := header_parts(line)
	if ns == '' {
		return error('line ${line.num}: expected a NAMESPACE.OPCODE instruction')
	}
	check_namespace(ns, line)!
	if ns == 'TABLE' {
		if op == 'CREATE' {
			return p.parse_create_block(0)
		}
		if op == 'DESCRIBE' {
			stmt := p.parse_describe_line(line)!
			p.pos++
			return stmt
		}
		if op == 'DROP' {
			stmt := p.parse_drop_line(line)!
			p.pos++
			return stmt
		}
		if op == 'ALTER' {
			stmt := p.parse_alter_line(line)!
			p.pos++
			return stmt
		}
		return error('line ${line.num}: unknown TABLE opcode ${op}, expected CREATE, DESCRIBE, DROP, or ALTER')
	}
	if ns == 'DATA' {
		return p.parse_data_instruction(0)
	}
	if ns == 'INDEX' {
		if op == 'CREATE' {
			stmt := p.parse_index_create_line(line)!
			p.pos++
			return stmt
		}
		if op == 'DROP' {
			stmt := p.parse_index_drop_line(line)!
			p.pos++
			return stmt
		}
		return error('line ${line.num}: unknown INDEX opcode ${op}, expected CREATE or DROP')
	}
	if op == 'BEGIN' {
		return p.parse_tx_block(0)
	}
	if op == 'COMMIT' || op == 'ROLLBACK' {
		return error('line ${line.num}: TX.${op} is only allowed inside a TX block')
	}
	return error('line ${line.num}: unknown TX opcode ${op}, expected BEGIN')
}

// Parses condition text into a Condition AST.
// The text must contain exactly one condition and nothing else.
pub fn parse_condition_text(text string) !Condition {
	tokens := tokenize(text)!
	mut toks := []Token{}
	for tok in tokens {
		if tok.kind != .eof {
			toks << tok
		}
	}
	mut c := Cursor{
		toks: toks
		pos:  0
		num:  1
	}
	cond := c.parse_condition()!
	if c.pos < toks.len {
		return error('line 1: trailing tokens in condition')
	}
	return cond
}

// Parses a complete VQL program into a Program AST.
// The grammar is defined in syntax.md next to this module.
pub fn parse(input string) !Program {
	tokens := tokenize(input)!
	lines := group_lines(tokens)
	if lines.len == 0 {
		return error('line 1: empty program, expected at least one instruction')
	}
	mut p := Parser{
		lines: lines
	}
	mut statements := []Statement{}
	for p.pos < p.lines.len {
		statements << p.parse_top_instruction()!
	}
	return Program{
		statements: statements
	}
}
